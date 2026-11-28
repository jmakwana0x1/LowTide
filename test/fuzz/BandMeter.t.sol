// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {
    BPS,
    DeclineReason,
    MAX_BAND_BPS,
    MAX_WALK_STEPS,
    MIN_BAND_BPS,
    Side
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title BandMeterTest
/// @notice Properties M-03, M-04, M-05, M-06 and S-04 (meter and band-edge sites) on real PoolManager books, and
///         the full-domain fuzz twins of the narrowed Halmos checks in `test/symbolic/BandSymbolic.t.sol`.
contract BandMeterTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Band of the card's spacing-7 case, in basis points (P1 card, P0 security review).
    uint16 internal constant TWO_PCT_BPS = 200;
    /// @notice Smallest tick spacing that registers at 2% (SPEC 2.3).
    int24 internal constant SPACING_7 = 7;

    // ------------------------------------------------------------------------------------------------ M-03

    /// @notice Property M-03: on every config `createPool` accepts, a walk through a band with every spacing
    ///         multiple initialized completes within `stepBound <= MAX_WALK_STEPS`; `capped` never fires.
    /// @dev Domain: bandBps 50 to 1,000; spacing from the smallest that registers to 32,767, drawn near the
    ///      smallest half the time, where the bound is tightest; the open price anywhere in the usable tick range,
    ///      off the tick grid, within `DUST_PRICE_TICK_RANGE` ticks of zero. Each run mints up to 35 positions
    ///      through the PositionManager, so the default profile runs 256 cases and `ci` the full 10,000.
    /// forge-config: default.fuzz.runs = 256
    /// forge-config: ci.fuzz.runs = 10000
    function testFuzz_M03_floodedBandNeverCaps(uint256 bandSeed, uint256 spacingSeed, uint256 priceSeed)
        public
    {
        uint16 bandBps = uint16(bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS));
        int24 sp = _drawSpacing(bandBps, spacingSeed);
        _newRegisteredPool(bandBps, sp, _drawPrice(priceSeed, DUST_PRICE_TICK_RANGE));
        _floodedBand(bandBps);
        (uint160 eBid, uint160 eAsk) = _edges(bandBps);
        uint256 bound_ = BandEdges.stepBound(bandBps, sp);

        BandMeter.Walk memory bid = _walk(eBid, 0);
        BandMeter.Walk memory ask = _walk(eAsk, 0);

        _assertCompleteWithin(bid, bound_);
        _assertCompleteWithin(ask, bound_);
    }

    /// @notice Property M-03: the card's case, spacing 7 at 2% with a tick initialized at every multiple of the
    ///         spacing, walks both sides within the bound, at a price on the grid and off it.
    function test_M03_spacing7FloodedAt2Pct() public {
        uint160 offGrid = TickMath.getSqrtPriceAtTick(3) + 12_345_678_901;
        _newRegisteredPool(TWO_PCT_BPS, SPACING_7, offGrid);
        _floodedBand(TWO_PCT_BPS);
        (uint160 eBid, uint160 eAsk) = _edges(TWO_PCT_BPS);

        BandMeter.Walk memory bid = _walk(eBid, 0);
        BandMeter.Walk memory ask = _walk(eAsk, 0);

        uint256 bound_ = BandEdges.stepBound(TWO_PCT_BPS, SPACING_7);
        assertLe(bound_, MAX_WALK_STEPS, "spacing 7 at 2% must register");
        _assertCompleteWithin(bid, bound_);
        _assertCompleteWithin(ask, bound_);
        assertGt(bid.crossings, 20, "vacuous: the flooded band was not crossed");
    }

    /// @notice Property M-03, defense in depth (SPEC 4.3): off the registered domain the capped branch still
    ///         fires, is declined with reason CAPPED, and its depth is a lower bound on the PoolManager's charge.
    /// @dev Spacing 1 at 0.5% can need 55 steps (`stepBound`); this pool is hookless because `createPool` rejects it.
    function test_M03_cappedOffDomainIsDeclined() public {
        _newHooklessPool(DEFAULT_LP_FEE, 1, SQRT_PRICE_1_1);
        _floodedBand(MIN_BAND_BPS);
        (uint160 eBid,) = _edges(MIN_BAND_BPS);

        BandMeter.Walk memory m = _walk(eBid, 0);
        (bool declined, DeclineReason reason) = BandMeter.declineReason(m);
        uint256 gross = _poolGrossIn(eBid);

        assertTrue(m.capped, "off-domain walk did not cap");
        assertFalse(m.reachedPrice, "capped walk claims to reach the edge");
        assertEq(m.steps, MAX_WALK_STEPS, "capped walk did not stop at MAX_WALK_STEPS");
        assertTrue(declined, "capped walk not declined");
        assertEq(uint8(reason), uint8(DeclineReason.CAPPED), "wrong decline reason");
        assertLt(m.depth + m.fee, gross, "capped walk is not a lower bound");
    }

    /// @notice Property M-03 (SPEC 4.3): a complete walk on a consistent book is never declined.
    function test_M03_completeWalkNotDeclined() public {
        _newRegisteredPool(TWO_PCT_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        (uint160 eBid, uint160 eAsk) = _edges(TWO_PCT_BPS);

        (bool bidDeclined,) = BandMeter.declineReason(_walk(eBid, 0));
        (bool askDeclined,) = BandMeter.declineReason(_walk(eAsk, 0));

        assertFalse(bidDeclined, "bid declined on a consistent book");
        assertFalse(askDeclined, "ask declined on a consistent book");
    }

    /// @notice Property M-03, the lemma under the step bound, over the whole domain (fuzz twin of
    ///         `check_M03_stepBoundCoversBand`): both band edges lie within `R = stepBound(x, 1) - 3` ticks of the
    ///         price's tick.
    /// @dev Domain: p in [MIN_SQRT_PRICE, MAX_SQRT_PRICE - 1], bandBps 50 to 1,000.
    function testFuzz_M03_edgesWithinStepBound(uint256 pSeed, uint256 bandSeed) public pure {
        uint160 p = uint160(bound(pSeed, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        uint16 x = uint16(bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS));

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);

        int256 r = int256(BandEdges.stepBound(x, 1) - 3);
        int256 tp = TickMath.getTickAtSqrtPrice(p);
        assertLe(tp - TickMath.getTickAtSqrtPrice(eBid), r, "M-03: bid edge beyond R ticks");
        assertLe(TickMath.getTickAtSqrtPrice(eAsk) - tp, r, "M-03: ask edge beyond R ticks");
    }

    // ------------------------------------------------------------------------------------------------ M-05

    /// @notice Property M-05 over the whole domain (fuzz twin of `check_M05_contributionMonotone`): the closed
    ///         form is monotone in liquidity and in range, and zero for a range outside the walked interval.
    /// @dev Domain: full uint128 liquidity; every sqrt price in [MIN_SQRT_PRICE, MAX_SQRT_PRICE) for the
    ///      range, the widened range, the anchor and the target.
    function testFuzz_M05_contributionMonotone(
        uint128 l1,
        uint128 l2,
        uint160 a,
        uint160 b,
        uint160 widen,
        uint160 anchor,
        uint160 target
    ) public pure {
        (l1, l2) = l1 <= l2 ? (l1, l2) : (l2, l1);
        (uint160 lo, uint160 hi) = _sortedRange(a, b);
        anchor = _inDomain(anchor);
        target = _inDomain(target);
        uint160 lo2 = uint160(bound(widen, TickMath.MIN_SQRT_PRICE, lo));
        uint160 hi2 = uint160(bound(uint256(widen) >> 1, hi, TickMath.MAX_SQRT_PRICE - 1));

        uint256 base = BandMeter.contributionAt(l1, lo, hi, anchor, target);

        assertLe(
            base, BandMeter.contributionAt(l2, lo, hi, anchor, target), "M-05: not monotone in liquidity"
        );
        assertLe(base, BandMeter.contributionAt(l1, lo2, hi2, anchor, target), "M-05: not monotone in range");
        (uint160 wLo, uint160 wHi) = anchor < target ? (anchor, target) : (target, anchor);
        if (hi <= wLo || lo >= wHi) assertEq(base, 0, "M-05: nonzero outside the walked interval");
    }

    /// @notice Property M-05 over the whole domain (fuzz twin of `check_M05_contributionSplit`): splitting a
    ///         range never raises the total and lowers it by at most one unit.
    /// @dev Domain: full uint128 liquidity; every sqrt price for the range ends, the cut, the anchor and target.
    function testFuzz_M05_contributionSplit(
        uint128 l,
        uint160 a,
        uint160 b,
        uint160 cut,
        uint160 anchor,
        uint160 target
    ) public pure {
        (uint160 lo, uint160 hi) = _sortedRange(a, b);
        uint160 mid = uint160(bound(cut, lo, hi));
        anchor = _inDomain(anchor);
        target = _inDomain(target);

        uint256 whole = BandMeter.contributionAt(l, lo, hi, anchor, target);
        uint256 parts = BandMeter.contributionAt(l, lo, mid, anchor, target)
            + BandMeter.contributionAt(l, mid, hi, anchor, target);

        assertLe(parts, whole, "M-05: split raised the total");
        assertLe(whole - parts, 1, "M-05: split lost more than one unit");
    }

    // ------------------------------------------------------------------------------------------------ M-04

    /// @notice Property M-04: the sum of every position's closed-form contribution never exceeds the walk's
    ///         depth, and for a walk of at least one step the gap is below `steps + n` (SPEC 4.4).
    /// @dev Domain: registered pools, bandBps 50 to 1,000, spacing near the smallest that registers, 1 to 12
    ///      random positions within up to 60 spacings of an off-grid price within `BOOK_PRICE_TICK_RANGE` ticks of
    ///      zero, both sides.
    /// forge-config: default.fuzz.runs = 256
    /// forge-config: ci.fuzz.runs = 10000
    function testFuzz_M04_contributionsNeverExceedDepth(uint256 seed) public {
        uint16 bandBps = uint16(bound(seed, MIN_BAND_BPS, MAX_BAND_BPS));
        int24 sp = _drawSpacing(bandBps, seed >> 16);
        _newRegisteredPool(bandBps, sp, _drawPrice(seed >> 32, BOOK_PRICE_TICK_RANGE));
        int24 span = sp * int24(int256(1 + (seed >> 64) % 60));
        _randomBook(seed, 1 + (seed >> 96) % 12, span);
        (uint160 eBid, uint160 eAsk) = _edges(bandBps);

        _assertGapBound(eBid);
        _assertGapBound(eAsk);
    }

    /// @notice Property M-04 on the named books, both sides.
    function test_M04_namedBooksGapBound() public {
        _newRegisteredPool(TWO_PCT_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        _thinBid();
        _balanced();
        (uint160 eBid, uint160 eAsk) = _edges(TWO_PCT_BPS);

        _assertGapBound(eBid);
        _assertGapBound(eAsk);
    }

    // ------------------------------------------------------------------------------------------------ M-06

    /// @notice Property M-06: at the ends of the price domain the edges are valid v4 limits, strict inside
    ///         `[MIN_SQRT_PRICE + 2, MAX_SQRT_PRICE - 2]` and equal to `p` (an empty side) outside it.
    function test_M06_edgeDomainBoundaries() public pure {
        uint160 min_ = TickMath.MIN_SQRT_PRICE;
        uint160 max_ = TickMath.MAX_SQRT_PRICE;
        for (uint16 x = MIN_BAND_BPS; x <= MAX_BAND_BPS; x += MAX_BAND_BPS - MIN_BAND_BPS) {
            (uint160 b0,) = BandEdges._bandEdges(min_, x);
            (uint160 b1,) = BandEdges._bandEdges(min_ + 1, x);
            (uint160 b2, uint160 a2) = BandEdges._bandEdges(min_ + 2, x);
            (uint160 b3, uint160 a3) = BandEdges._bandEdges(max_ - 2, x);
            (, uint160 a4) = BandEdges._bandEdges(max_ - 1, x);

            assertEq(b0, min_, "bid edge at MIN_SQRT_PRICE must equal p");
            assertEq(b1, min_ + 1, "bid edge at MIN + 1 must equal p");
            assertEq(b2, min_ + 1, "bid edge at MIN + 2 must clamp to MIN + 1");
            assertGt(a2, min_ + 2, "ask edge at MIN + 2 must exceed p");
            assertLt(b3, max_ - 2, "bid edge at MAX - 2 must be below p");
            assertEq(a3, max_ - 1, "ask edge at MAX - 2 must clamp to MAX - 1");
            assertEq(a4, max_ - 1, "ask edge at MAX - 1 must equal p");
        }
    }

    /// @notice Property M-06: `e_bid < p < e_ask` on the strict domain, both edges valid v4 limits, over the
    ///         whole price domain and every registrable band.
    /// @dev Domain: p in [MIN_SQRT_PRICE, MAX_SQRT_PRICE - 1], bandBps 50 to 1,000.
    function testFuzz_M06_edgesBracketPrice(uint256 pSeed, uint256 bandSeed) public pure {
        uint160 p = uint160(bound(pSeed, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        uint16 x = uint16(bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS));

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);

        assertLe(eBid, p, "bid edge above p");
        assertGe(eAsk, p, "ask edge below p");
        assertGe(eAsk, TickMath.MIN_SQRT_PRICE + 1, "ask edge not a valid limit");
        assertLe(eAsk, TickMath.MAX_SQRT_PRICE - 1, "ask edge not a valid limit");
        if (p >= TickMath.MIN_SQRT_PRICE + 2) {
            assertLt(eBid, p, "bid edge not strictly below p");
            assertGe(eBid, TickMath.MIN_SQRT_PRICE + 1, "bid edge not a valid limit");
        } else {
            assertEq(eBid, p, "bid side not empty at the bottom of the domain");
        }
        if (p <= TickMath.MAX_SQRT_PRICE - 2) assertGt(eAsk, p, "ask edge not strictly above p");
        else assertEq(eAsk, p, "ask side not empty at the top of the domain");
    }

    // ------------------------------------------------------------------------------------------------ S-04

    /// @notice Property S-04, SPEC 13 "Band edges": the edge is the floor of `p * floor(sqrt(1 -/+ x))` wherever
    ///         the clamp does not bind.
    /// @dev Domain: p in [2^80, 2^150], well inside the clamp; bandBps 50 to 1,000. The floor sqrt is checked by
    ///      its defining inequality, the product floor by its own.
    function testFuzz_S04_bandEdgesRoundDown(uint256 pSeed, uint256 bandSeed) public pure {
        uint160 p = uint160(bound(pSeed, 1 << 80, 1 << 150));
        uint256 x = bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS);
        uint256 fBid = FixedPointMathLib.sqrt((BPS - x) * BandEdges.SQRT_INPUT_SCALE);
        uint256 fAsk = FixedPointMathLib.sqrt((BPS + x) * BandEdges.SQRT_INPUT_SCALE);

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, uint16(x));

        assertLe(fBid * fBid, (BPS - x) * BandEdges.SQRT_INPUT_SCALE, "bid sqrt not floored");
        assertGt((fBid + 1) * (fBid + 1), (BPS - x) * BandEdges.SQRT_INPUT_SCALE, "bid sqrt too low");
        assertLe(uint256(eBid) * BandEdges.WAD, uint256(p) * fBid, "bid edge rounded up");
        assertGt((uint256(eBid) + 1) * BandEdges.WAD, uint256(p) * fBid, "bid edge more than one unit low");
        assertLe(uint256(eAsk) * BandEdges.WAD, uint256(p) * fAsk, "ask edge rounded up");
        assertGt((uint256(eAsk) + 1) * BandEdges.WAD, uint256(p) * fAsk, "ask edge more than one unit low");
    }

    /// @notice Property S-04, SPEC 13 "Depth": the meter rounds each step's input up, as the pool does. On a
    ///         band one range covers with no tick or word edge inside it, the walk is one step and its depth is
    ///         v4-core's amount delta rounded up.
    /// @dev Domain: liquidity 1 to 2^100, the default pool at an off-grid price inside the first word above tick
    ///      0, so both sides are one step at spacing 60 and 2%.
    function testFuzz_S04_meterRoundsUpPerStep(uint256 liqSeed) public {
        uint128 liq = uint128(bound(liqSeed, 1, 1 << 100));
        uint160 p = TickMath.getSqrtPriceAtTick(int24(DEFAULT_TICK_SPACING) * 100) + 1;
        _newRegisteredPool(TWO_PCT_BPS, DEFAULT_TICK_SPACING, p);
        _addPosition(0, int24(DEFAULT_TICK_SPACING) * 200, liq);
        (uint160 eBid, uint160 eAsk) = _edges(TWO_PCT_BPS);

        BandMeter.Walk memory bid = _walk(eBid, 0);
        BandMeter.Walk memory ask = _walk(eAsk, 0);

        assertEq(bid.steps, 1, "premise: bid walk is not one step");
        assertEq(ask.steps, 1, "premise: ask walk is not one step");
        assertEq(bid.depth, SqrtPriceMath.getAmount0Delta(eBid, p, liq, true), "bid step not rounded up");
        assertEq(ask.depth, SqrtPriceMath.getAmount1Delta(p, eAsk, liq, true), "ask step not rounded up");
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Clamps a value into the sqrt-price domain.
    function _inDomain(uint160 s) internal pure returns (uint160) {
        return uint160(bound(s, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
    }

    /// @notice Two values clamped into the sqrt-price domain and sorted.
    function _sortedRange(uint160 a, uint160 b) internal pure returns (uint160 lo, uint160 hi) {
        a = _inDomain(a);
        b = _inDomain(b);
        (lo, hi) = a < b ? (a, b) : (b, a);
    }

    /// @notice Asserts a walk completed, reached its edge and stayed within `bound_` steps.
    function _assertCompleteWithin(BandMeter.Walk memory m, uint256 bound_) internal pure {
        assertFalse(m.capped, "M-03: capped fired on a registered pool");
        assertFalse(m.exhausted, "walk exhausted");
        assertFalse(m.anchorMismatch, "anchor mismatch on a consistent book");
        assertTrue(m.reachedPrice, "walk did not reach the edge");
        assertLe(m.steps, bound_, "M-03: walk took more steps than stepBound");
    }

    /// @notice Asserts both M-04 inequalities for the walk to `target` over every recorded position.
    function _assertGapBound(uint160 target) internal view {
        BandMeter.Walk memory m = _walk(target, 0);
        (uint256 sum, uint256 n) = _sumContributions(target);
        assertTrue(m.reachedPrice, "premise: walk incomplete");
        assertLe(sum, m.depth, "M-04: contributions exceed depth");
        if (m.steps > 0) assertLt(m.depth - sum, m.steps + n, "M-04: gap not below steps + n");
        else assertEq(m.depth, 0, "empty band with nonzero depth");
    }
}
