// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";

import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {BPS, MAX_MAX_RATE_PIPS, MAX_THRESHOLD_BPS, MIN_MAX_RATE_PIPS} from "../../src/types/LowtideTypes.sol";

/// @title RateSymbolic
/// @notice Halmos proof of property R-01 on `RateCurve.rate`.
/// @dev Run by `make halmos` (`--match-contract Symbolic --function check_`). Priced depth and target are
///      `AMOUNT_BITS`-bit symbolic values and threshold and maximum rate are symbolic over their whole SPEC 2.1
///      ranges, which closes within the 60 s assertion budget on CI. The full domain is covered by
///      `testFuzz_R01_zeroAtOrAboveThreshold`. The Halmos engines of R-02 and R-06 are open until P6: on CI they
///      exceeded the budget even on narrowed domains and config corners (P2), so the fuzz tests in
///      `test/fuzz/RateWithheld.t.sol` carry those properties meanwhile.
contract RateSymbolic is SymTest, Test {
    /// @notice Width of symbolic priced depth and target, in bits, as `LIQUIDITY_BITS` in `BandSymbolic`.
    uint256 internal constant AMOUNT_BITS = 16;

    /// @notice A config's threshold and maximum rate, symbolic over their SPEC 2.1 ranges.
    /// @return thresholdBps Threshold, in basis points.
    /// @return maxRatePips Maximum rate, in pips.
    function _curve() internal pure returns (uint16 thresholdBps, uint24 maxRatePips) {
        thresholdBps = uint16(svm.createUint(16, "thresholdBps"));
        maxRatePips = uint24(svm.createUint(24, "maxRatePips"));
        vm.assume(thresholdBps <= MAX_THRESHOLD_BPS);
        vm.assume(maxRatePips >= MIN_MAX_RATE_PIPS && maxRatePips <= MAX_MAX_RATE_PIPS);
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
}
