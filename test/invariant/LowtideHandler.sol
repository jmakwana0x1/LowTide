// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Vm} from "forge-std/Vm.sol";

import {BlockRecord, OpenState, PIPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title LowtideHandler
/// @notice First version of the LOWTIDE handler (P3): traders swapping exact input and exact output on both sides,
///         a clock, and LPs that add and remove without young-exit pricing. It records every fee from the hook's
///         ERC-6909 balance, checks it against SPEC 6 written out, and classifies every swap revert (C-01, C-03,
///         C-05).
/// @dev The book starts as `thinAsk`, so the ask side is short until LPs refill it. Swaps stop at a 10% band edge
///      so the price stays where positions can be funded, and `MAX_SWAP` keeps exact inputs near what fills, so the
///      swap-to-price exception of C-05 is never drawn. The revert classifier is an allowlist: only the pool's own
///      price-limit and zero-amount errors are tolerated; every other swap revert, wrapped or not, counts as a hook
///      revert and fails `invariant_C05_noHookReverts`.
contract LowtideHandler is Books {
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    /// @notice Band edge swaps stop at, in basis points: the widest registrable band.
    uint16 internal constant SWAP_LIMIT_BPS = 1000;
    /// @notice Largest swap drawn, in the specified token.
    uint256 internal constant MAX_SWAP = 1e23;
    /// @notice Most live positions the handler keeps.
    uint256 internal constant MAX_POSITIONS = 16;
    /// @notice Half-width of the range draw around the price, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 40;
    /// @notice Most blocks one `roll` advances.
    uint256 internal constant MAX_ROLL = 3;
    /// @notice Size of the constructor's seed swap on the thin ask, in token1: surcharged, inside the young window.
    int256 internal constant SEED_SWAP = 1e21;

    /// @notice Fees observed in token0 (bid side), from the hook's ERC-6909 balance.
    uint256 public ghost_fees0;
    /// @notice Fees observed in token1 (ask side), from the hook's ERC-6909 balance.
    uint256 public ghost_fees1;
    /// @notice `S_bid` of every block before the current open, as last observed.
    uint256 public ghost_closedS0;
    /// @notice `S_ask` of every block before the current open, as last observed.
    uint256 public ghost_closedS1;
    /// @notice Block of the open last observed.
    uint256 public ghost_trackedBlock;
    /// @notice `S_bid` of the open last observed.
    uint256 public ghost_lastS0;
    /// @notice `S_ask` of the open last observed.
    uint256 public ghost_lastS1;
    /// @notice Swaps charged on a side whose rate is zero; C-01 needs zero.
    uint256 public ghost_wrongCharges;
    /// @notice Swaps on a positive-rate side, not waived, that paid nothing; C-01 needs zero.
    uint256 public ghost_missedCharges;
    /// @notice Swaps whose fee differs from SPEC 6.1 or 6.2; C-03 needs zero.
    uint256 public ghost_feeMismatches;
    /// @notice Swaps in a ring-active block whose ring `V` did not rise by exactly the pool's net input; C-03 needs
    ///         zero.
    uint256 public ghost_volumeMismatches;
    /// @notice Swaps checked against the ring record's `V`, so the `V` check is not vacuous.
    uint256 public ghost_volumeChecks;
    /// @notice Swap reverts other than the pool's own price-limit and zero-amount errors; C-05 needs zero.
    uint256 public ghost_hookReverts;
    /// @notice Revert data of the last swap revert counted in `ghost_hookReverts`, for the C-05 failure message.
    bytes public ghost_lastHookRevert;
    /// @notice Swap reverts the pool raises itself: price limits and zero amounts.
    uint256 public ghost_poolReverts;
    /// @notice Successful surcharged swaps.
    uint256 public ghost_charged;
    /// @notice Successful swaps.
    uint256 public ghost_swaps;
    /// @notice Successful adds.
    uint256 public ghost_adds;
    /// @notice Successful removals.
    uint256 public ghost_removes;
    /// @notice Block rolls.
    uint256 public ghost_rolls;

    constructor() {
        setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        _observeOpen();
        // Seed one surcharged swap in a ring-active block, through the same checks as any trade, so every run starts
        // with nonzero custody, S and V: a run whose LPs refill the ask before any swap would otherwise check C-03
        // only against zeros.
        vm.roll(vm.getBlockNumber() + 1);
        _trade(false, -SEED_SWAP);
    }

    // ------------------------------------------------------------------------------------------------ traders

    /// @notice An exact-input swap of 1 to 1e23 on either side: bid when `side` is odd.
    /// @dev The side is a `uint256` seed rather than a `bool`, so no fuzzed calldata fails ABI decoding before the
    ///      handler runs.
    function swapExactIn(uint256 side, uint256 amount) external {
        _trade(side & 1 == 1, -int256(bound(amount, 1, MAX_SWAP)));
    }

    /// @notice An exact-output swap of 1 to 1e23 on either side: bid when `side` is odd.
    function swapExactOut(uint256 side, uint256 amount) external {
        _trade(side & 1 == 1, int256(bound(amount, 1, MAX_SWAP)));
    }

    // ------------------------------------------------------------------------------------------------ LPs

    /// @notice Adds a position near the price with liquidity from 1e15 to 1e25.
    function addPosition(uint256 seed) external {
        if (positions.length >= MAX_POSITIONS) return;
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 sp = bookKey.tickSpacing;
        int24 lower = tick + int24(int256(bound(seed, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp
            - RANGE_SPACINGS * sp;
        int24 width = int24(int256(bound(seed >> 32, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
        _addPosition(lower, lower + width, uint128(bound(seed >> 64, 1e15, 1e25)));
        _observeOpen();
        ghost_adds++;
    }

    /// @notice Removes one recorded position.
    function removePosition(uint256 index) external {
        if (positions.length == 0) return;
        _removePosition(bound(index, 0, positions.length - 1));
        _observeOpen();
        ghost_removes++;
    }

    // ------------------------------------------------------------------------------------------------ clock

    /// @notice Advances one to `MAX_ROLL` blocks.
    function roll(uint256 blocks) external {
        vm.roll(block.number + bound(blocks, 1, MAX_ROLL));
        ghost_rolls++;
    }

    // ------------------------------------------------------------------------------------------------ views

    /// @notice The PoolManager the handler's pool lives on.
    /// @return The PoolManager.
    function poolManager() external view returns (IPoolManager) {
        return manager;
    }

    /// @notice The hook under test.
    /// @return The hook's address.
    function hookAddress() external view returns (address) {
        return address(hook);
    }

    /// @notice The pool's currencies.
    /// @return c0 currency0, the bid side's input.
    /// @return c1 currency1, the ask side's input.
    function currencies() external view returns (Currency c0, Currency c1) {
        (c0, c1) = (bookKey.currency0, bookKey.currency1);
    }

    // ------------------------------------------------------------------------------------------------ internals

    /// @notice Swaps, measures the fee from the hook's claims, checks it against SPEC 6, and classifies reverts.
    /// @param zeroForOne True for a bid-side swap (token0 in).
    /// @param amountSpecified Negative for exact input, positive for exact output.
    function _trade(bool zeroForOne, int256 amountSpecified) internal {
        (uint160 eBid, uint160 eAsk) = _edges(SWAP_LIMIT_BPS);
        Currency cin = zeroForOne ? bookKey.currency0 : bookKey.currency1;
        uint256 claimsBefore = manager.balanceOf(address(hook), cin.toId());
        uint256 volumeBefore = _ringVolume(zeroForOne);
        vm.recordLogs();
        try swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? eBid : eAsk
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {
            uint256 fee = manager.balanceOf(address(hook), cin.toId()) - claimsBefore;
            uint256 poolIn = _poolInput(vm.getRecordedLogs(), zeroForOne);
            _checkFee(zeroForOne, amountSpecified, fee, poolIn);
            _checkVolume(zeroForOne, volumeBefore, poolIn);
            if (zeroForOne) ghost_fees0 += fee;
            else ghost_fees1 += fee;
            ghost_swaps++;
        } catch (bytes memory err) {
            if (_isHookRevert(err)) {
                ghost_hookReverts++;
                ghost_lastHookRevert = err;
            } else {
                ghost_poolReverts++;
            }
        }
        _observeOpen();
    }

    /// @notice Checks one swap's fee against SPEC 6.1 or 6.2 at its side's stored rate (C-01, C-03).
    /// @param zeroForOne The swap's direction.
    /// @param amountSpecified The swap's specified amount.
    /// @param fee The fee observed, in the input currency.
    /// @param poolIn The pool's input, in the input currency.
    function _checkFee(bool zeroForOne, int256 amountSpecified, uint256 fee, uint256 poolIn) internal {
        OpenState memory o = hook.openOf(bookId);
        uint256 r = zeroForOne ? o.rateBid : o.rateAsk;
        uint256 expected =
            amountSpecified < 0 ? _specFeeIn(uint256(-amountSpecified), r) : _specFeeOut(poolIn, r);
        if (r == 0 && fee > 0) ghost_wrongCharges++;
        if (r > 0 && expected > 0 && fee == 0) ghost_missedCharges++;
        if (fee != expected) ghost_feeMismatches++;
        if (fee > 0) ghost_charged++;
    }

    /// @notice Checks the ring record's `V` on the swap's side rose by exactly its net input, when the ring is active
    ///         for this block (C-03, SPEC 6.3).
    /// @dev A swap that opened the block starts from a fresh record, so `volumeBefore` read before it is from an older
    ///      block; a record written this block starts at zero, which `_ringVolume` reports for a stale slot.
    /// @param zeroForOne The swap's direction.
    /// @param volumeBefore `V` on that side before the swap, zero when the slot held no record for this block.
    /// @param poolIn The pool's input, in the input currency.
    function _checkVolume(bool zeroForOne, uint256 volumeBefore, uint256 poolIn) internal {
        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        if (rec.blockNumber != vm.getBlockNumber()) return;
        ghost_volumeChecks++;
        if (_ringVolume(zeroForOne) != volumeBefore + poolIn) ghost_volumeMismatches++;
    }

    /// @notice The ring record's `V` on one side for the current block; zero when the slot holds no such record.
    /// @param zeroForOne True for the bid side.
    /// @return `V`, in the side's input currency.
    function _ringVolume(bool zeroForOne) internal view returns (uint256) {
        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        return zeroForOne ? rec.volumeBid : rec.volumeAsk;
    }

    /// @notice Tracks `S` across opens: when a new block's open appears, the previous block's last `S` is closed.
    function _observeOpen() internal {
        OpenState memory o = hook.openOf(bookId);
        if (o.blockNumber != ghost_trackedBlock) {
            ghost_closedS0 += ghost_lastS0;
            ghost_closedS1 += ghost_lastS1;
            ghost_trackedBlock = o.blockNumber;
        }
        ghost_lastS0 = o.surchargeBid;
        ghost_lastS1 = o.surchargeAsk;
    }

    /// @notice Whether a swap revert counts against C-05: anything but the pool's own price-limit and zero-amount
    ///         errors, which the bare pool raises the same way.
    /// @dev An allowlist, so hook failures the PoolManager raises without wrapping (an unsettled hook delta, a cast
    ///      overflow in the delta sum) are caught as well as reverts wrapped with the hook as target.
    /// @param err The revert data.
    /// @return True when the revert is not one of the pool's own.
    function _isHookRevert(bytes memory err) internal pure returns (bool) {
        if (err.length < 4) return true;
        bytes4 selector = bytes4(err);
        return selector != Pool.PriceLimitAlreadyExceeded.selector
            && selector != Pool.PriceLimitOutOfBounds.selector
            && selector != IPoolManager.SwapAmountCannotBeZero.selector;
    }

    /// @notice The input the pool's own swap took, from the PoolManager's `Swap` event.
    /// @param logs The recorded logs of one swap.
    /// @param zeroForOne The swap's direction.
    /// @return The pool's input, in the input currency; zero when no `Swap` event was found.
    function _poolInput(Vm.Log[] memory logs, bool zeroForOne) internal view returns (uint256) {
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(manager) || logs[i].topics[0] != IPoolManager.Swap.selector) {
                continue;
            }
            (int128 amount0, int128 amount1,,,,) =
                abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            int128 input = zeroForOne ? amount0 : amount1;
            return input < 0 ? uint256(uint128(-input)) : 0;
        }
        return 0;
    }

    /// @notice SPEC 6.1 written out: `ceil(A * r / (PIPS + r))`, waived to zero when it would consume all of `A`.
    /// @param a Gross input `A`, in the input currency.
    /// @param r Rate, in pips.
    /// @return Fee, in the input currency.
    function _specFeeIn(uint256 a, uint256 r) internal pure returns (uint256) {
        if (r == 0) return 0;
        uint256 fee = (a * r + PIPS + r - 1) / (PIPS + r);
        return fee >= a ? 0 : fee;
    }

    /// @notice SPEC 6.2 written out: `ceil(N * r / PIPS)`.
    /// @param n Net input `N`, in the input currency.
    /// @param r Rate, in pips.
    /// @return Fee, in the input currency.
    function _specFeeOut(uint256 n, uint256 r) internal pure returns (uint256) {
        return (n * r + PIPS - 1) / PIPS;
    }
}
