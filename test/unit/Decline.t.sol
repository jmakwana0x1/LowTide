// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Vm} from "forge-std/Vm.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {
    DeclineReason,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_PROVEN_ASK,
    FLAG_PROVEN_BID,
    OpenState,
    Side
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title DeclineTest
/// @notice Property M-08: a walk that reports `anchorMismatch`, `exhausted` or `capped` prices its side at zero
///         and emits `MeasurementDeclined` with that reason (SPEC 4.3).
/// @dev `exhausted` is reached from real PoolManager state: near `MIN_SQRT_PRICE`, liquidity just below the price
///      needs more than `2^128 - 1` token0 to cross the bid band. `anchorMismatch` cannot arise from state the
///      PoolManager builds itself, so the crafted book is a real pool whose stored active liquidity the test
///      overwrites with `vm.store`, below the net liquidity a crossing inside the band removes. `capped` is
///      unreachable on registered pools (M-03); its decline is covered at library level by
///      `test_M03_cappedOffDomainIsDeclined`.
contract DeclineTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Open tick of the exhausted book, in ticks: near `MIN_TICK`, where token0 per unit of price is huge.
    int24 internal constant LOW_TICK = -880_000;
    /// @notice Spacing multiples between the price and a crossing placed inside a 2% band (60-tick spacing, about
    ///         200 ticks of band on each side).
    int24 internal constant IN_BAND_SPACINGS = 3;
    /// @notice Largest liquidity of the in-band crossing in the fuzz, in liquidity units: below it, the depth an
    ///         early-stop walk gathers before the crossing stays under the default zero-rate depth, so the walk
    ///         always reaches the crossing.
    uint128 internal constant MAX_CROSSING_LIQUIDITY = DEPTH_UNIT / 2;

    /// @notice Property M-08: an `exhausted` bid walk on a registered pool near the bottom of the price domain
    ///         prices the bid at zero, marks it inexact, and emits `MeasurementDeclined(EXHAUSTED)`.
    function test_M08_exhaustedDeclines() public {
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, TickMath.getSqrtPriceAtTick(LOW_TICK));
        (uint160 eBid,) = _edges(DEFAULT_BAND_BPS);
        int24 sp = DEFAULT_TICK_SPACING;
        _addPosition(_align(TickMath.getTickAtSqrtPrice(eBid), sp) - sp, _align(LOW_TICK, sp), DEPTH_UNIT);
        vm.roll(vm.getBlockNumber() + 1);
        assertTrue(_walk(eBid, 0).exhausted, "premise: the bid band needs more than 2^128 - 1 token0");

        vm.expectEmit(true, true, true, true, address(hook));
        emit ILowtide.MeasurementDeclined(bookId, Side.BID, DeclineReason.EXHAUSTED);
        _triggerOpen();

        _assertDeclined(hook.openOf(bookId), Side.BID);
    }

    /// @notice Property M-08: an `anchorMismatch` bid walk prices the bid at zero, marks it inexact, and emits
    ///         `MeasurementDeclined(ANCHOR_MISMATCH)`.
    function test_M08_anchorMismatchDeclines() public {
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _balanced();
        _addPosition(-IN_BAND_SPACINGS * DEFAULT_TICK_SPACING, BOOK_HALF_WIDTH, DEPTH_UNIT);
        _overwriteActiveLiquidity(DEPTH_UNIT - 1);
        vm.roll(vm.getBlockNumber() + 1);

        vm.expectEmit(true, true, true, true, address(hook));
        emit ILowtide.MeasurementDeclined(bookId, Side.BID, DeclineReason.ANCHOR_MISMATCH);
        _triggerOpen();

        _assertDeclined(hook.openOf(bookId), Side.BID);
    }

    /// @notice Property M-08: whatever the side, the in-band crossing and the shortfall of stored liquidity below
    ///         it, a mismatched walk is declined: rate zero, neither exact nor proven, and exactly one
    ///         `MeasurementDeclined` naming that side and `ANCHOR_MISMATCH`.
    /// @dev Domain: side bid or ask; the crossing one to three spacings inside the band; its liquidity 1e15 to
    ///      5e24; stored active liquidity anywhere in [0, that liquidity - 1]; ring active or not.
    function testFuzz_M08_declinedSideNeverCharges(uint256 seed) public {
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _balanced();
        Side side = seed % 2 == 0 ? Side.BID : Side.ASK;
        int24 offset =
            int24(int256(bound(seed >> 8, 1, uint256(int256(IN_BAND_SPACINGS))))) * DEFAULT_TICK_SPACING;
        uint128 liquidity = uint128(bound(seed >> 16, 1e15, MAX_CROSSING_LIQUIDITY));
        if (side == Side.BID) _addPosition(-offset, BOOK_HALF_WIDTH, liquidity);
        else _addPosition(-BOOK_HALF_WIDTH, offset, liquidity);
        _overwriteActiveLiquidity(uint128(bound(seed >> 144, 0, liquidity - 1)));
        vm.roll(vm.getBlockNumber() + (seed >> 200 & 1 == 0 ? 1 : DEFAULT_MIN_STAY_BLOCKS));
        vm.recordLogs();

        _triggerOpen();

        _assertDeclined(hook.openOf(bookId), side);
        assertEq(
            _declinedCount(side, DeclineReason.ANCHOR_MISMATCH), 1, "one MeasurementDeclined for the side"
        );
    }

    /// @notice Runs the open with a callback that cannot touch the corrupted state: a dust add out of range.
    /// @dev A swap would cross ticks on the overwritten active liquidity and revert inside the PoolManager, which
    ///      would also unwind the open under test.
    function _triggerOpen() internal {
        _addPosition(BOOK_HALF_WIDTH, BOOK_HALF_WIDTH + DEFAULT_TICK_SPACING, DUST);
    }

    /// @notice Asserts a side was declined: rate, depth and priced depth zero, neither exact nor proven.
    /// @param o The open.
    /// @param side The declined side.
    function _assertDeclined(OpenState memory o, Side side) internal view {
        assertEq(o.blockNumber, vm.getBlockNumber(), "no open this block");
        if (side == Side.BID) {
            assertEq(o.rateBid, 0, "declined bid must price at zero");
            assertEq(o.flags & (FLAG_EXACT_BID | FLAG_PROVEN_BID), 0, "declined bid must be inexact");
            assertEq(o.depthBid, 0, "declined bid stores no partial depth");
            assertEq(o.pricedBid, 0, "declined bid stores no partial priced depth");
        } else {
            assertEq(o.rateAsk, 0, "declined ask must price at zero");
            assertEq(o.flags & (FLAG_EXACT_ASK | FLAG_PROVEN_ASK), 0, "declined ask must be inexact");
            assertEq(o.depthAsk, 0, "declined ask stores no partial depth");
            assertEq(o.pricedAsk, 0, "declined ask stores no partial priced depth");
        }
    }

    /// @notice Counts the recorded `MeasurementDeclined` logs for `side` and `reason` from the hook.
    /// @param side The side.
    /// @param reason The reason.
    /// @return n Matching logs.
    function _declinedCount(Side side, DeclineReason reason) internal view returns (uint256 n) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic = ILowtide.MeasurementDeclined.selector;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics[0] != topic) continue;
            if (logs[i].topics[1] != PoolId.unwrap(bookId)) continue;
            (Side s, DeclineReason r) = abi.decode(logs[i].data, (Side, DeclineReason));
            if (s == side && r == reason) n++;
        }
    }

    /// @notice Overwrites the pool's stored active liquidity, the crafted book of SPEC 4.3.
    /// @dev Pool state lives at `keccak256(poolId, POOLS_SLOT)`; active liquidity is the `uint128` alone in the slot
    ///      at `LIQUIDITY_OFFSET` (v4-core `StateLibrary`).
    /// @param liquidity The value to store, in liquidity units.
    function _overwriteActiveLiquidity(uint128 liquidity) internal {
        bytes32 state = keccak256(abi.encodePacked(PoolId.unwrap(bookId), StateLibrary.POOLS_SLOT));
        bytes32 slot = bytes32(uint256(state) + StateLibrary.LIQUIDITY_OFFSET);
        vm.store(address(manager), slot, bytes32(uint256(liquidity)));
        assertEq(manager.getLiquidity(bookId), liquidity, "premise: overwrite landed");
    }
}
