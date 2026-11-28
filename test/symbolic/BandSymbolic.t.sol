// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {BPS, MAX_BAND_BPS, MIN_BAND_BPS} from "../../src/types/LowtideTypes.sol";

/// @title BandSymbolic
/// @notice Halmos proofs of properties M-05, M-06 and S-04 on the pure band geometry and the closed form.
/// @dev Run by `make halmos` (`--match-contract Symbolic --function check_`). Domains are narrowed so the solver
///      closes each proof within the 60 s assertion budget on a 4 GB machine (P1): prices are a concrete base
///      plus a `PRICE_OFFSET_BITS`-bit symbolic offset (`LOW_OFFSET_BITS` at the bottom), at the bottom, the
///      middle and the top of the domain, and the band is each end of its registered range; contributions take
///      `LIQUIDITY_BITS`-bit symbolic liquidity over concrete price layouts in both directions. Wider domains
///      are covered by other engines: `testFuzz_M06_edgesBracketPrice` and `testFuzz_M05_*` over the whole
///      domain, `testFuzz_S04_bandEdgesRoundDown` for p in [2^80, 2^150] (away from the clamp), and
///      `testDiff_M06_bandEdgesEqualReference` and `testDiff_S04_contributionAtIsFloorOfTruth` against the
///      reference over the whole domain.
contract BandSymbolic is SymTest, Test {
    /// @notice Width of the symbolic price offset, in bits.
    uint256 internal constant PRICE_OFFSET_BITS = 32;
    /// @notice Width of the symbolic price offset at the bottom of the domain, in bits. The clamp cases it covers
    ///         (`MIN`, `MIN + 1`, `MIN + 2`) need only a small window, and 32 bits exceeds the solver budget there.
    uint256 internal constant LOW_OFFSET_BITS = 16;
    /// @notice Width of symbolic liquidity, in bits. Wider values send `FullMath.mulDiv` past the solver budget.
    uint256 internal constant LIQUIDITY_BITS = 16;
    /// @notice Middle of the domain: price 1, as sqrtPriceX96.
    uint160 internal constant MID = uint160(1 << 96);
    /// @notice A concrete off-grid anchor above `MID`, as sqrtPriceX96.
    uint160 internal constant ANCHOR = MID + 12_345;
    /// @notice A concrete point inside the walked interval, below `ANCHOR`, as sqrtPriceX96.
    uint160 internal constant INNER = MID - 4567;
    /// @notice A concrete edge about 1.2e-8 relative below `ANCHOR`, as sqrtPriceX96.
    uint160 internal constant BELOW = MID - 987_654_321;
    /// @notice A concrete edge above `ANCHOR`, as sqrtPriceX96.
    uint160 internal constant ABOVE = MID + 987_654_321;

    // ------------------------------------------------------------------------------------------------ inputs

    /// @notice Either end of the registered band range, symbolically chosen, in basis points.
    function _bandCorner() internal pure returns (uint16) {
        return svm.createBool("wide") ? MAX_BAND_BPS : MIN_BAND_BPS;
    }

    /// @notice A price `base + d` with `d` a `PRICE_OFFSET_BITS`-bit symbolic offset.
    function _priceFrom(uint160 base) internal pure returns (uint160) {
        return _priceFrom(base, PRICE_OFFSET_BITS);
    }

    /// @notice A price `base + d` with `d` a `bits`-bit symbolic offset.
    function _priceFrom(uint160 base, uint256 bits) internal pure returns (uint160) {
        return base + uint160(svm.createUint(bits, "d"));
    }

    /// @notice A price `top - d` with `d` a `PRICE_OFFSET_BITS`-bit symbolic offset.
    function _priceBelow(uint160 top) internal pure returns (uint160) {
        return top - uint160(svm.createUint(PRICE_OFFSET_BITS, "d"));
    }

    /// @notice A `LIQUIDITY_BITS`-bit symbolic liquidity.
    function _liquidity(string memory name) internal pure returns (uint128) {
        return uint128(svm.createUint(LIQUIDITY_BITS, name));
    }

    // ------------------------------------------------------------------------------------------------ M-06

    /// @notice Property M-06 at the bottom of the domain: `p = MIN_SQRT_PRICE + d`, `d` of `LOW_OFFSET_BITS`,
    ///         covers the empty bid side
    ///         (`p <= MIN + 1`, edge equals `p`), the clamp (`p = MIN + 2`) and the strict bracket above it.
    function check_M06_edgesBracketPrice_low() public pure {
        _assertBracket(_priceFrom(TickMath.MIN_SQRT_PRICE, LOW_OFFSET_BITS), _bandCorner());
    }

    /// @notice Property M-06 in the middle of the domain, around price 1.
    function check_M06_edgesBracketPrice_mid() public pure {
        _assertBracket(_priceFrom(MID), _bandCorner());
    }

    /// @notice Property M-06 at the top of the domain: `p = MAX_SQRT_PRICE - 1 - d` covers the empty ask side
    ///         (`p = MAX - 1`), the clamp (`p = MAX - 2`) and the strict bracket below it.
    function check_M06_edgesBracketPrice_high() public pure {
        _assertBracket(_priceBelow(TickMath.MAX_SQRT_PRICE - 1), _bandCorner());
    }

    /// @notice The M-06 assertions for one price and band.
    function _assertBracket(uint160 p, uint16 x) internal pure {
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);
        assert(eBid <= p && p <= eAsk);
        assert(eAsk >= TickMath.MIN_SQRT_PRICE + 1 && eAsk <= TickMath.MAX_SQRT_PRICE - 1);
        if (p >= TickMath.MIN_SQRT_PRICE + 2) assert(eBid < p && eBid >= TickMath.MIN_SQRT_PRICE + 1);
        else assert(eBid == p);
        if (p <= TickMath.MAX_SQRT_PRICE - 2) assert(p < eAsk);
        else assert(eAsk == p);
    }

    // ------------------------------------------------------------------------------------------------ S-04

    /// @notice Property S-04, SPEC 13 "Band edges": the sqrt is the floor sqrt (by its defining inequality, at
    ///         both band corners), and away from the clamp each edge equals `floor(p * f / WAD)`, so the clamp
    ///         and the cap never move it.
    /// @dev Stated as an equality with the floor division: the defining inequalities
    ///      `e * WAD <= p * f < (e + 1) * WAD` exceed the solver budget even at 16 bits. They are checked over the
    ///      whole domain by `testFuzz_S04_bandEdgesRoundDown`, and exact equality with the reference's edges by
    ///      `testDiff_M06_bandEdgesEqualReference`.
    function check_S04_bandEdgesRoundDown() public pure {
        uint16 x = _bandCorner();
        uint160 p = _priceFrom(MID);
        uint256 fBid = FixedPointMathLib.sqrt((BPS - x) * BandEdges.SQRT_INPUT_SCALE);
        uint256 fAsk = FixedPointMathLib.sqrt((BPS + x) * BandEdges.SQRT_INPUT_SCALE);

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);

        assert(fBid * fBid <= (BPS - x) * BandEdges.SQRT_INPUT_SCALE);
        assert((fBid + 1) * (fBid + 1) > (BPS - x) * BandEdges.SQRT_INPUT_SCALE);
        assert(fAsk * fAsk <= (BPS + x) * BandEdges.SQRT_INPUT_SCALE);
        assert((fAsk + 1) * (fAsk + 1) > (BPS + x) * BandEdges.SQRT_INPUT_SCALE);
        assert(eBid == uint256(p) * fBid / BandEdges.WAD);
        assert(eAsk == uint256(p) * fAsk / BandEdges.WAD);
    }

    /// @notice Property S-04, SPEC 13 "Contribution": the closed form rounds down once: never above the pool's
    ///         rounded-up amount over the same interval and at most one unit below it, in both directions.
    function check_S04_contributionRoundsDown() public pure {
        uint128 l = _liquidity("l");
        bool up = svm.createBool("up");
        uint160 target = up ? ABOVE : BELOW;

        uint256 c =
            BandMeter.contributionAt(l, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE, ANCHOR, target);
        uint256 roundedUp = up
            ? SqrtPriceMath.getAmount1Delta(ANCHOR, target, l, true)
            : SqrtPriceMath.getAmount0Delta(target, ANCHOR, l, true);

        assert(c <= roundedUp);
        assert(roundedUp - c <= 1);
    }

    // ------------------------------------------------------------------------------------------------ M-05

    /// @notice Property M-05: monotone in liquidity, monotone in range (a range that contains another
    ///         contributes at least as much), and zero for a range outside the walked interval.
    function check_M05_contributionMonotone() public pure {
        uint128 l1 = _liquidity("l1");
        uint128 l2 = _liquidity("l2");
        vm.assume(l1 <= l2);
        bool up = svm.createBool("up");
        uint160 target = up ? ABOVE : BELOW;
        (uint160 lo, uint160 hi) = up ? (ANCHOR, ABOVE) : (BELOW, ANCHOR);

        uint256 narrow = BandMeter.contributionAt(l1, INNER, ANCHOR + 1, ANCHOR, target);

        assert(narrow <= BandMeter.contributionAt(l2, INNER, ANCHOR + 1, ANCHOR, target));
        assert(
            narrow
                <= BandMeter.contributionAt(
                    l1, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE, ANCHOR, target
                )
        );
        assert(BandMeter.contributionAt(l2, hi, hi + 1, ANCHOR, target) == 0);
        assert(BandMeter.contributionAt(l2, lo - 1, lo, ANCHOR, target) == 0);
    }

    /// @notice Property M-05: splitting a range at an interior price never raises the total and lowers it by at
    ///         most one unit, in both directions.
    function check_M05_contributionSplit() public pure {
        uint128 l = _liquidity("l");
        bool up = svm.createBool("up");
        uint160 target = up ? ABOVE : BELOW;
        uint160 cut = up ? ANCHOR + 4567 : INNER;

        uint256 whole =
            BandMeter.contributionAt(l, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE, ANCHOR, target);
        uint256 parts = BandMeter.contributionAt(l, TickMath.MIN_SQRT_PRICE, cut, ANCHOR, target)
            + BandMeter.contributionAt(l, cut, TickMath.MAX_SQRT_PRICE, ANCHOR, target);

        assert(parts <= whole);
        assert(whole - parts <= 1);
    }

    // M-03's Halmos check, `check_M03_stepBoundCoversBand`, is open: `TickMath.getTickAtSqrtPrice` on a symbolic
    // price exceeds the solver budget on this machine even with a 16-bit offset (P1). Its lemma is fuzzed over the
    // whole domain by `testFuzz_M03_edgesWithinStepBound`; P6 reruns it with an unlimited solver timeout.
}
