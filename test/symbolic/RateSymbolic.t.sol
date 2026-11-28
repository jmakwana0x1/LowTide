// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";

import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {
    BPS,
    MAX_HALF_LIFE_BLOCKS,
    MAX_MAX_RATE_PIPS,
    MAX_THRESHOLD_BPS,
    MIN_HALF_LIFE_BLOCKS,
    MIN_MAX_RATE_PIPS
} from "../../src/types/LowtideTypes.sol";

/// @title RateSymbolic
/// @notice Halmos proofs of properties R-01 and R-02 on `RateCurve.rate` and R-06's bound on `Withheld.decay`.
/// @dev Run by `make halmos` (`--match-contract Symbolic --function check_`). Domains: priced depth and target
///      are `AMOUNT_BITS`-bit symbolic values, threshold and maximum rate symbolic over their whole SPEC 2.1
///      ranges. Decay takes a `uint128` symbolic `W0`, a `ELAPSED_BITS`-bit symbolic elapsed span and a symbolic
///      half-life over its whole range. Wider domains are covered by `test_R01_appendixB1Rates` and the R-06
///      fuzz tests in `test/fuzz/RateWithheld.t.sol`, which draw the full `uint128` and `uint64` domains.
contract RateSymbolic is SymTest, Test {
    /// @notice Width of symbolic priced depth and target, in bits.
    uint256 internal constant AMOUNT_BITS = 128;
    /// @notice Width of the symbolic elapsed span, in bits.
    uint256 internal constant ELAPSED_BITS = 16;

    /// @notice A config's threshold and maximum rate, symbolic over their SPEC 2.1 ranges.
    /// @return thresholdBps Threshold, in basis points.
    /// @return maxRatePips Maximum rate, in pips.
    function _curve() internal pure returns (uint16 thresholdBps, uint24 maxRatePips) {
        thresholdBps = uint16(svm.createUint(16, "thresholdBps"));
        maxRatePips = uint24(svm.createUint(24, "maxRatePips"));
        vm.assume(thresholdBps <= MAX_THRESHOLD_BPS);
        vm.assume(maxRatePips >= MIN_MAX_RATE_PIPS && maxRatePips <= MAX_MAX_RATE_PIPS);
    }

    /// @notice Property R-01: the rate is zero exactly when `P * 10_000 >= T * (10_000 - s0)`, that is,
    ///         `P >= T * (1 - s0)`.
    function check_R01_zeroAtOrAboveThreshold() public pure {
        (uint16 thresholdBps, uint24 maxRatePips) = _curve();
        uint256 priced = svm.createUint(AMOUNT_BITS, "priced");
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        vm.assume(target > 0);

        uint24 r = RateCurve.rate(priced, target, thresholdBps, maxRatePips);

        bool atOrAbove = priced * BPS >= target * (BPS - thresholdBps);
        assertEq(r == 0, atOrAbove);
    }

    /// @notice Property R-02: the rate is non-increasing in `P`, equals `maxRatePips` at `P = 0`, and never exceeds
    ///         `maxRatePips`.
    function check_R02_rateMonotoneBounded() public pure {
        (uint16 thresholdBps, uint24 maxRatePips) = _curve();
        uint256 p1 = svm.createUint(AMOUNT_BITS, "p1");
        uint256 p2 = svm.createUint(AMOUNT_BITS, "p2");
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        vm.assume(target > 0 && p1 <= p2);

        uint24 r1 = RateCurve.rate(p1, target, thresholdBps, maxRatePips);
        uint24 r2 = RateCurve.rate(p2, target, thresholdBps, maxRatePips);
        uint24 r0 = RateCurve.rate(0, target, thresholdBps, maxRatePips);

        assertGe(r1, r2);
        assertLe(r1, maxRatePips);
        assertEq(r0, maxRatePips);
    }

    /// @notice Property R-06: decay never exceeds its input.
    function check_R06_decayBounded() public pure {
        uint256 w0 = svm.createUint(128, "w0");
        uint256 elapsed = svm.createUint(ELAPSED_BITS, "elapsed");
        uint256 halfLife = svm.createUint(32, "halfLife");
        vm.assume(halfLife >= MIN_HALF_LIFE_BLOCKS && halfLife <= MAX_HALF_LIFE_BLOCKS);

        uint256 w = Withheld.decay(w0, elapsed, halfLife);

        assertLe(w, w0);
    }
}
