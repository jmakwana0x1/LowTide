// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {
    BPS,
    BlockRecord,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_PROVEN_ASK,
    FLAG_PROVEN_BID,
    NO_ENTRY,
    OpenState
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title OpenTest
/// @notice Properties R-01, R-03, R-07 and M-07 for `_openBlock` on the real PoolManager (SPEC 3, 5).
/// @dev Expected depths come from `BandMeter.walk` to the band edge, which M-01 and M-02 prove equal to the
///      PoolManager's own swap and to the Python reference; expected rates come from `_specRate`, the SPEC 5.3
///      formula written out here, independent of `RateCurve`.
contract OpenTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Size of a probing swap, in the input token: far below either side's band depth.
    int256 internal constant PROBE_IN = -1e18;
    /// @notice Liquidity an LP adds after the open to make the thin ask side healthy, in liquidity units.
    uint128 internal constant REFILL = 4 * DEPTH_UNIT;
    /// @notice A tick inside the 2% bid band, two spacings below price 1: a crossing there lets an early-stop walk
    ///         end before the bid edge, which a book with no in-band crossing never does (its one step reaches the
    ///         edge either way).
    int24 internal constant IN_BAND_TICK = -2 * DEFAULT_TICK_SPACING;

    /// @notice Registers the default 2% pool on the `thinAsk` book and rolls past the setup's young window, so
    ///         the ring is inactive and opens walk `EARLY_STOP`.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS);
    }

    // ------------------------------------------------------------------------------------------------ R-07

    /// @notice Property R-07: the open runs at the first callback of a block whatever its kind (add, remove or
    ///         swap), and measures the book as it stood before that call.
    function test_R07_openRunsOnFirstCallOfAnyKind() public {
        for (uint256 kind; kind < 3; kind++) {
            vm.roll(vm.getBlockNumber() + 1);
            (, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
            uint256 expectedAsk = _walk(eAsk, 0).depth;

            if (kind == 0) _addPosition(0, BOOK_HALF_WIDTH, DEPTH_UNIT / 10);
            else if (kind == 1) _removePosition(positions.length - 1);
            else _swap(bookKey, true, PROBE_IN);

            OpenState memory o = hook.openOf(bookId);
            assertEq(o.blockNumber, vm.getBlockNumber(), "no open this block");
            assertEq(o.depthAsk, expectedAsk, "open did not measure the book before the call");
        }
    }

    /// @notice Property R-07: liquidity added after a block's open changes neither that block's depth nor its
    ///         rate; the next block's open sees it.
    function test_R07_laterAddDoesNotRemeasure() public {
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);
        OpenState memory atOpen = hook.openOf(bookId);

        _addPosition(0, BOOK_HALF_WIDTH, REFILL);

        _assertSameOpen(hook.openOf(bookId), atOpen);
        assertGt(atOpen.rateAsk, 0, "the thin ask must be surcharged at the open");
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);
        assertEq(hook.openOf(bookId).rateAsk, 0, "the next open must see the refill");
    }

    // ------------------------------------------------------------------------------------------------ R-03

    /// @notice Property R-03: a later swap in the block sees the rate stored at the block's open, even after an
    ///         earlier swap moved the price.
    function test_R03_laterSwapSeesStoredRate() public {
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, false, PROBE_IN);
        OpenState memory atOpen = hook.openOf(bookId);
        (uint160 priceAfterFirst,,,) = manager.getSlot0(bookId);

        _swap(bookKey, false, PROBE_IN);

        (uint160 priceAfterSecond,,,) = manager.getSlot0(bookId);
        assertEq(atOpen.blockNumber, vm.getBlockNumber(), "the first swap must open the block");
        assertGt(priceAfterSecond, priceAfterFirst, "the second swap must move the price");
        _assertSameOpen(hook.openOf(bookId), atOpen);
    }

    // ------------------------------------------------------------------------------------------------ R-01

    /// @notice Property R-01: the open prices the short side from its measured depth with the SPEC 5.3 curve and
    ///         the healthy side at zero, from a walk that is exact or proven, never declined.
    function test_R01_shortSidePricedFromMeasuredDepth() public {
        vm.roll(vm.getBlockNumber() + 1);
        (, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint256 askDepth = _walk(eAsk, 0).depth;

        _swap(bookKey, true, PROBE_IN);

        OpenState memory o = hook.openOf(bookId);
        assertEq(o.depthAsk, askDepth, "ask depth");
        assertEq(o.pricedAsk, askDepth, "no withheld depth yet");
        assertEq(o.rateAsk, _specRate(askDepth, DEFAULT_TARGET), "ask rate");
        assertGt(o.rateAsk, 0, "thin ask is short");
        assertEq(o.rateBid, 0, "healthy bid");
        assertEq(o.flags & FLAG_EXACT_ASK, FLAG_EXACT_ASK, "short side walks to the edge");
        assertGt(o.flags & (FLAG_EXACT_BID | FLAG_PROVEN_BID), 0, "healthy side measured, not declined");
    }

    /// @notice Property R-01: `Opened` carries the open price, both depths, both priced depths and both rates.
    function test_R01_openedEventFields() public {
        vm.roll(vm.getBlockNumber() + 1);
        (uint160 p,,,) = manager.getSlot0(bookId);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint256 askDepth = _walk(eAsk, 0).depth;
        uint256 bidDepth = _walk(eBid, _zeroRateDepth(DEFAULT_TARGET)).depth;

        vm.expectEmit(true, true, true, true, address(hook));
        emit ILowtide.Opened(
            bookId,
            vm.getBlockNumber(),
            p,
            bidDepth,
            askDepth,
            bidDepth,
            askDepth,
            0,
            _specRate(askDepth, DEFAULT_TARGET)
        );
        _swap(bookKey, true, PROBE_IN);
    }

    // ------------------------------------------------------------------------------------------------ M-07

    /// @notice Property M-07, with SPEC 3 steps 4 and 6: within `k` blocks of an add the open walks `FULL` and
    ///         writes a ring record; from block `addBlock + k` it walks `EARLY_STOP`, ends at the in-band crossing
    ///         once the bid clears its zero-rate depth, and writes none.
    function test_M07_ringActiveWalksFull() public {
        uint256 addBlock = vm.getBlockNumber() + 1;
        vm.roll(addBlock);
        _addPosition(IN_BAND_TICK, 0, DEPTH_UNIT / 10);
        (uint160 eBid,) = _edges(DEFAULT_BAND_BPS);

        vm.roll(addBlock + 1);
        uint256 bidDepth = _walk(eBid, 0).depth;
        _swap(bookKey, false, PROBE_IN);
        OpenState memory young = hook.openOf(bookId);
        BlockRecord memory rec = hook.blockRecordOf(bookId, addBlock + 1);
        vm.roll(addBlock + DEFAULT_MIN_STAY_BLOCKS);
        _swap(bookKey, false, PROBE_IN);
        OpenState memory aged = hook.openOf(bookId);

        assertEq(young.flags & FLAG_EXACT_BID, FLAG_EXACT_BID, "young window walks the bid to its edge");
        assertEq(young.flags & FLAG_PROVEN_BID, 0, "young window never stops early");
        assertEq(young.depthBid, bidDepth, "full bid depth");
        assertEq(rec.blockNumber, addBlock + 1, "ring record written");
        assertEq(rec.sqrtPriceX96, young.sqrtPriceX96, "record price");
        assertEq(rec.pricedBid, young.pricedBid, "record bid priced depth");
        assertEq(rec.pricedAsk, young.pricedAsk, "record ask priced depth");
        assertEq(rec.flags, young.flags, "record flags");
        assertEq(rec.entryIndex, NO_ENTRY, "no entry yet");
        assertEq(aged.flags & FLAG_PROVEN_BID, FLAG_PROVEN_BID, "aged window stops the healthy bid early");
        assertEq(
            hook.blockRecordOf(bookId, vm.getBlockNumber()).blockNumber,
            0,
            "no ring record once all lots are aged"
        );
    }

    /// @notice Property M-07 through the hook: with withheld depth `W`, the open's early-stop target is the zero-rate
    ///         depth less `W` (at least 1), and the stored ask rate equals the SPEC 5.3 rate of the full-walk depth
    ///         plus `W`, whether the walk reached the edge or stopped at the in-band crossing.
    /// @dev `W` is seeded with `vm.store` because nothing accrues it before Phase 5. The four values cover a short
    ///      side (`W = 0`), a target the walk passes (exact), a target reached at the crossing (proven), and `W`
    ///      above the zero-rate depth (target 1, proven at the first step).
    function test_M07_withheldEarlyStopTarget() public {
        _addPosition(0, -IN_BAND_TICK, DEPTH_UNIT / 10);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS);
        uint256[4] memory withheld = [uint256(0), 3e22, 4e22, 1e23];
        bool[4] memory expectProven = [false, false, true, true];

        for (uint256 i; i < withheld.length; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            (, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
            uint256 fullAsk = _walk(eAsk, 0).depth;
            _seedWithheld(0, withheld[i]);

            _swap(bookKey, true, PROBE_IN);

            OpenState memory o = hook.openOf(bookId);
            assertEq(o.rateAsk, _specRate(fullAsk + withheld[i], DEFAULT_TARGET), "rate of D + W");
            assertEq(o.pricedAsk, o.depthAsk + withheld[i], "priced depth is D + W");
            assertEq(
                o.flags & FLAG_PROVEN_ASK != 0, expectProven[i], "early stop exactly where SPEC 13 puts it"
            );
            if (!expectProven[i]) assertEq(o.depthAsk, fullAsk, "exact ask depth");
        }
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Stores withheld depth `(bid, ask)` written at the current block, so the open reads it undecayed.
    /// @dev `_withheld` is the hook's third storage variable (slot 2, after `_configs` and `_opens`; `BaseHook` keeps
    ///      only an immutable). `WithheldState` packs `bid` low and `ask` high in its first slot and `lastBlock` in
    ///      its second. `withheldOf` confirms the write landed.
    /// @param bid Bid withheld depth, in token0.
    /// @param ask Ask withheld depth, in token1.
    function _seedWithheld(uint256 bid, uint256 ask) internal {
        bytes32 base = keccak256(abi.encode(PoolId.unwrap(bookId), uint256(2)));
        vm.store(address(hook), base, bytes32(bid | (ask << 128)));
        vm.store(address(hook), bytes32(uint256(base) + 1), bytes32(vm.getBlockNumber()));
        (uint256 wBid, uint256 wAsk, uint256 lastBlock) = hook.withheldOf(bookId);
        assertEq(wBid, bid, "premise: bid withheld seeded");
        assertEq(wAsk, ask, "premise: ask withheld seeded");
        assertEq(lastBlock, vm.getBlockNumber(), "premise: withheld written this block");
    }

    /// @notice Asserts two opens agree in every field the open writes: price, depths, priced depths, rates and flags.
    /// @param a The open read now.
    /// @param b The open read at the block's first call.
    function _assertSameOpen(OpenState memory a, OpenState memory b) internal pure {
        // S grows with each surcharged swap in the block (SPEC 6.3); everything the open measured and priced is fixed.
        (a.surchargeBid, a.surchargeAsk, b.surchargeBid, b.surchargeAsk) = (0, 0, 0, 0);
        assertEq(keccak256(abi.encode(a)), keccak256(abi.encode(b)), "open state changed within the block");
    }

    /// @notice SPEC 5.3 written out: `floor(maxRatePips * num / den)` when `num > 0`, with
    ///         `den = T * (10_000 - thresholdBps)` and `num = den - P * 10_000`, at the default config.
    /// @param priced Priced depth `P`, in the side's input currency.
    /// @param target Target `T`, in the same currency.
    /// @return Rate, in pips.
    function _specRate(uint256 priced, uint256 target) internal pure returns (uint24) {
        uint256 den = target * (BPS - DEFAULT_THRESHOLD_BPS);
        if (priced * BPS >= den) return 0;
        return uint24(DEFAULT_MAX_RATE_PIPS * (den - priced * BPS) / den);
    }

    /// @notice The SPEC 13 early-stop target with no withheld depth: `ceil(T * (10_000 - s0) / 10_000)`.
    /// @param target Target `T`, in the side's input currency.
    /// @return Depth at which an early-stop walk ends, in the same currency.
    function _zeroRateDepth(uint256 target) internal pure returns (uint256) {
        return (target * (BPS - DEFAULT_THRESHOLD_BPS) + BPS - 1) / BPS;
    }
}
