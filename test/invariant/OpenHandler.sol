// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Withheld} from "../../src/libraries/Withheld.sol";
import {
    BPS,
    FLAG_RAISED_ASK,
    FLAG_RAISED_BID,
    OpenState,
    PoolConfig,
    WithheldState
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title OpenHandler
/// @notice Drives one registered pool through adds, removals, swaps and block changes, and records, before the
///         first hook call of each block, what that block's open must find: the full-walk depth of both sides and
///         the SPEC 5.3 rate of each (R-03, R-07, M-07).
/// @dev The book starts as `thinAsk`, so the ask side is short until LPs refill it. The fuzzer also advances
///      blocks between calls (`max_block_delay`), so every action checks whether the hook has opened the current
///      block yet, rather than tracking blocks itself. The rate oracle is SPEC 5.3 written out, independent of
///      `RateCurve`, on priced depth `D + W`: since Phase 5 aged removals accrue `W`, read from the hook's stored
///      `(W0, b0)` and decayed with `Withheld.valueAt` (R-06 checks that function on its own).
contract OpenHandler is Books {
    using StateLibrary for IPoolManager;

    /// @notice Band edge swaps stop at, in basis points: the widest registrable band.
    uint16 internal constant SWAP_LIMIT_BPS = 1000;
    /// @notice Most live positions the handler keeps.
    uint256 internal constant MAX_POSITIONS = 16;
    /// @notice Half-width of the range draw around the price, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 40;
    /// @notice Most blocks one `roll` advances.
    uint256 internal constant MAX_ROLL = 3;

    /// @notice Block of the latest expectation, in blocks.
    uint256 public ghost_expectedBlock;
    /// @notice Full-walk bid depth before the first call of `ghost_expectedBlock`, in token0.
    uint256 public ghost_fullDepthBid;
    /// @notice Full-walk ask depth before the first call of `ghost_expectedBlock`, in token1.
    uint256 public ghost_fullDepthAsk;
    /// @notice SPEC 5.3 bid rate on the full-walk depth plus withheld depth, in pips.
    uint24 public ghost_fullRateBid;
    /// @notice SPEC 5.3 ask rate on the full-walk depth plus withheld depth, in pips.
    uint24 public ghost_fullRateAsk;
    /// @notice Hash of the open state read right after the first call of `ghost_expectedBlock`.
    bytes32 public ghost_firstOpenHash;
    /// @notice Successful adds.
    uint256 public ghost_adds;
    /// @notice Successful removals.
    uint256 public ghost_removes;
    /// @notice Successful swaps.
    uint256 public ghost_swaps;
    /// @notice Block rolls.
    uint256 public ghost_rolls;
    /// @notice Opens observed: first calls of a block.
    uint256 public ghost_opens;
    /// @notice Hook calls after which the hook held no open for the current block; R-07 needs zero.
    uint256 public ghost_missedOpens;

    constructor() {
        setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
    }

    /// @notice Adds a position near the price with liquidity from 1e15 to 1e25.
    function addPosition(uint256 seed) external {
        if (positions.length >= MAX_POSITIONS) return;
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 sp = bookKey.tickSpacing;
        int24 lower = tick + int24(int256(bound(seed, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp
            - RANGE_SPACINGS * sp;
        int24 width = int24(int256(bound(seed >> 32, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
        uint128 liquidity = uint128(bound(seed >> 64, 1e15, 1e25));
        bool first = _beforeHookCall();
        _addPosition(lower, lower + width, liquidity);
        _afterHookCall(first);
        ghost_adds++;
    }

    /// @notice Removes one recorded position.
    function removePosition(uint256 index) external {
        if (positions.length == 0) return;
        bool first = _beforeHookCall();
        _removePosition(bound(index, 0, positions.length - 1));
        _afterHookCall(first);
        ghost_removes++;
    }

    /// @notice An exact-input swap of 1e6 to 1e23 that stops at most 10% from the price.
    function swap(bool zeroForOne, uint256 amount) external {
        (uint160 eBid, uint160 eAsk) = _edges(SWAP_LIMIT_BPS);
        bool first = _beforeHookCall();
        swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(bound(amount, 1e6, 1e23)),
                sqrtPriceLimitX96: zeroForOne ? eBid : eAsk
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        _afterHookCall(first);
        ghost_swaps++;
    }

    /// @notice Advances one to `MAX_ROLL` blocks.
    function roll(uint256 blocks) external {
        vm.roll(block.number + bound(blocks, 1, MAX_ROLL));
        ghost_rolls++;
    }

    /// @notice Hash of everything an open measured and priced: every `OpenState` field except `S`, which grows with
    ///         each surcharged swap and forfeit in the block (SPEC 6.3, 8.2), and the forfeited depth `X` with its raised
    ///         bits, which a young exit in the block sets (SPEC 5.3, 8.2). Every measured and priced field is compared.
    /// @param o An open.
    /// @return The hash.
    function measurementHash(OpenState memory o) public pure returns (bytes32) {
        (o.surchargeBid, o.surchargeAsk) = (0, 0);
        (o.forfeitedBid, o.forfeitedAsk) = (0, 0);
        o.flags &= ~(FLAG_RAISED_BID | FLAG_RAISED_ASK);
        return keccak256(abi.encode(o));
    }

    /// @notice The open the hook stores now.
    /// @return The pool's `OpenState`.
    function currentOpen() external view returns (OpenState memory) {
        return hook.openOf(bookId);
    }

    /// @notice When no open exists for this block yet, records what the coming first call must measure.
    /// @return first True when the coming call is the block's first hook call.
    function _beforeHookCall() internal returns (bool first) {
        first = hook.openOf(bookId).blockNumber != block.number;
        if (!first) return first;
        PoolConfig memory cfg = hook.configOf(bookId);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        ghost_expectedBlock = block.number;
        ghost_fullDepthBid = _walk(eBid, 0).depth;
        ghost_fullDepthAsk = _walk(eAsk, 0).depth;
        (uint256 w0Bid, uint256 w0Ask, uint256 lastBlock) = hook.withheldOf(bookId);
        // Stored values fit their uint128 and uint64 fields, so the casts are exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        WithheldState memory w = WithheldState(uint128(w0Bid), uint128(w0Ask), uint64(lastBlock));
        (uint256 wBid, uint256 wAsk) = Withheld.valueAt(w, block.number, cfg.halfLifeBlocks);
        ghost_fullRateBid = _specRate(ghost_fullDepthBid + wBid, cfg.targetBid, cfg);
        ghost_fullRateAsk = _specRate(ghost_fullDepthAsk + wAsk, cfg.targetAsk, cfg);
    }

    /// @notice After the block's first call, records the open it stored, for R-03.
    /// @param first True when the call just made was the block's first.
    function _afterHookCall(bool first) internal {
        if (hook.openOf(bookId).blockNumber != block.number) ghost_missedOpens++;
        if (!first) return;
        ghost_firstOpenHash = measurementHash(hook.openOf(bookId));
        ghost_opens++;
    }

    /// @notice SPEC 5.3 written out: `floor(maxRatePips * num / den)` when `num > 0`.
    /// @param priced Priced depth `P`, in the side's input currency.
    /// @param target Target `T`, in the same currency.
    /// @param cfg The pool's config.
    /// @return Rate, in pips.
    function _specRate(uint256 priced, uint256 target, PoolConfig memory cfg) internal pure returns (uint24) {
        uint256 den = target * (BPS - cfg.thresholdBps);
        if (priced * BPS >= den) return 0;
        return uint24(cfg.maxRatePips * (den - priced * BPS) / den);
    }
}
