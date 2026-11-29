// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";

import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {
    BPS,
    MAX_MAX_RATE_PIPS,
    MAX_THRESHOLD_BPS,
    MIN_HALF_LIFE_BLOCKS,
    MIN_MAX_RATE_PIPS
} from "../../src/types/LowtideTypes.sol";

/// @title RateSymbolic
/// @notice Halmos proofs of properties R-01 and R-02 on `RateCurve.rate` and R-06's bound on `Withheld.decay`.
/// @dev Run by `make halmos` (`--match-contract Symbolic --function check_`). Domains are narrowed so the solver
///      closes each proof within the 60 s assertion budget: at 128-bit amounts `FullMath.mulDiv` and the decay's
///      `mulDiv` exceed it (CI, P2). Priced depth and target are `AMOUNT_BITS`-bit symbolic values; threshold and
///      maximum rate are symbolic over their whole SPEC 2.1 ranges in R-01 and at their corners and defaults in R-02
///      (`_curveCorner`), with `R02_AMOUNT_BITS`-bit amounts there. Decay takes an `AMOUNT_BITS`-bit `W0`, an
///      `ELAPSED_BITS`-bit elapsed span and a half-life of 1, 60 or 255 blocks (`_halfLifeCorner`). The full domains are covered by
///      `testFuzz_R01_zeroAtOrAboveThreshold`, `testFuzz_R02_rateMonotoneBounded` and the R-06 fuzz tests in
///      `test/fuzz/RateWithheld.t.sol`, which draw `uint128` amounts and `uint64` spans.
contract RateSymbolic is SymTest, Test {
    /// @notice Width of symbolic priced depth, target and `W0`, in bits, as `LIQUIDITY_BITS` in `BandSymbolic`.
    uint256 internal constant AMOUNT_BITS = 16;
    /// @notice Width of the symbolic elapsed span, in bits.
    uint256 internal constant ELAPSED_BITS = 8;
    /// @notice Width of symbolic priced depth and target in the R-02 checks, in bits: each carries two symbolic
    ///         divisions, which at `AMOUNT_BITS` exceed the 60 s budget on CI.
    uint256 internal constant R02_AMOUNT_BITS = 12;

    /// @notice A config's threshold and maximum rate, symbolic over their SPEC 2.1 ranges.
    /// @return thresholdBps Threshold, in basis points.
    /// @return maxRatePips Maximum rate, in pips.
    function _curve() internal pure returns (uint16 thresholdBps, uint24 maxRatePips) {
        thresholdBps = uint16(svm.createUint(16, "thresholdBps"));
        maxRatePips = uint24(svm.createUint(24, "maxRatePips"));
        vm.assume(thresholdBps <= MAX_THRESHOLD_BPS);
        vm.assume(maxRatePips >= MIN_MAX_RATE_PIPS && maxRatePips <= MAX_MAX_RATE_PIPS);
    }

    /// @notice A config's threshold and maximum rate at the corners of their SPEC 2.1 ranges and at the defaults:
    ///         threshold 0, 2,500 or 9,000 bps; maximum rate 1, 10,000 or 50,000 pips.
    /// @return thresholdBps Threshold, in basis points.
    /// @return maxRatePips Maximum rate, in pips.
    function _curveCorner() internal pure returns (uint16 thresholdBps, uint24 maxRatePips) {
        thresholdBps = svm.createBool("thrLow") ? 0 : (svm.createBool("thrMid") ? 2500 : MAX_THRESHOLD_BPS);
        maxRatePips = svm.createBool("maxLow")
            ? MIN_MAX_RATE_PIPS
            : (svm.createBool("maxMid") ? 10_000 : MAX_MAX_RATE_PIPS);
    }

    /// @notice A half-life at the low corner, the default, or the top of an 8-bit window, in blocks: 1, 60 or 255.
    /// @return Half-life `H`, in blocks.
    function _halfLifeCorner() internal pure returns (uint256) {
        return svm.createBool("hLow") ? MIN_HALF_LIFE_BLOCKS : (svm.createBool("hMid") ? 60 : 255);
    }

    /// @notice Property R-01: the rate is zero whenever `P * 10_000 >= T * (10_000 - s0)`, that is,
    ///         `P >= T * (1 - s0)`; below that it is nonzero exactly when `maxRatePips * num >= den` (SPEC 5.3, 13).
    function check_R01_zeroAtOrAboveThreshold() public pure {
        (uint16 thresholdBps, uint24 maxRatePips) = _curve();
        uint256 priced = svm.createUint(AMOUNT_BITS, "priced");
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        vm.assume(target > 0);

        uint24 r = RateCurve.rate(priced, target, thresholdBps, maxRatePips);

        uint256 den = target * (BPS - thresholdBps);
        bool atOrAbove = priced * BPS >= den;
        bool underOnePip = !atOrAbove && uint256(maxRatePips) * (den - priced * BPS) < den;
        assertEq(r == 0, atOrAbove || underOnePip);
    }

    /// @notice Property R-02, first half: the rate is non-increasing in `P`.
    /// @dev Split from the bound so each proof carries at most two symbolic divisions within the solver budget.
    function check_R02_rateMonotone() public pure {
        (uint16 thresholdBps, uint24 maxRatePips) = _curveCorner();
        uint256 p1 = svm.createUint(R02_AMOUNT_BITS, "p1");
        uint256 p2 = svm.createUint(R02_AMOUNT_BITS, "p2");
        uint256 target = svm.createUint(R02_AMOUNT_BITS, "target");
        vm.assume(target > 0 && p1 <= p2);

        uint24 r1 = RateCurve.rate(p1, target, thresholdBps, maxRatePips);
        uint24 r2 = RateCurve.rate(p2, target, thresholdBps, maxRatePips);

        assertGe(r1, r2);
    }

    /// @notice Property R-02, second half: the rate never exceeds `maxRatePips` and equals it at `P = 0`.
    function check_R02_rateBounded() public pure {
        (uint16 thresholdBps, uint24 maxRatePips) = _curveCorner();
        uint256 priced = svm.createUint(R02_AMOUNT_BITS, "priced");
        uint256 target = svm.createUint(R02_AMOUNT_BITS, "target");
        vm.assume(target > 0);

        uint24 r = RateCurve.rate(priced, target, thresholdBps, maxRatePips);
        uint24 r0 = RateCurve.rate(0, target, thresholdBps, maxRatePips);

        assertLe(r, maxRatePips);
        assertEq(r0, maxRatePips);
    }

    /// @notice Property R-06: decay never exceeds its input.
    /// @dev The half-life is a SPEC 2.1 corner (`_halfLifeCorner`): `expWad` on a fully symbolic exponent exceeds
    ///      the 60 s assertion budget on CI.
    function check_R06_decayBounded() public pure {
        uint256 w0 = svm.createUint(AMOUNT_BITS, "w0");
        uint256 elapsed = svm.createUint(ELAPSED_BITS, "elapsed");
        uint256 halfLife = _halfLifeCorner();

        uint256 w = Withheld.decay(w0, elapsed, halfLife);

        assertLe(w, w0);
    }
}
