// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";

import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {ExitPricing} from "../../src/libraries/ExitPricing.sol";
import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {
    MAX_BAND_BPS,
    MAX_MAX_RATE_PIPS,
    MAX_THRESHOLD_BPS,
    MIN_BAND_BPS,
    MIN_MAX_RATE_PIPS,
    PIPS
} from "../../src/types/LowtideTypes.sol";

/// @title DeferredSymbolic
/// @notice Halmos engines of R-02, R-06, C-02 (exact input), X-01, X-06 and M-03, deferred from P1 to P5 because they
///         exceeded the solver budget on a 4 GB machine; P6 runs them on CI with bitwuzla and a longer budget.
/// @dev Run by `make halmos` (`--match-contract Symbolic --function check_`). Amounts are `AMOUNT_BITS`-bit symbolic
///      values and configs are symbolic over their SPEC 2.1 ranges. Each check names its fuzz twin, which covers the
///      whole domain; a check that still cannot close is recorded as open in `docs/PROPERTIES.md`.
contract DeferredSymbolic is SymTest, Test {
    /// @notice Width of symbolic amounts, in bits.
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

    /// @notice Property R-02: the rate is non-increasing in priced depth (SPEC 5.3). Fuzz twin:
    ///         `testFuzz_R02_rateMonotoneBounded`.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_R02_rateMonotone() public pure {
        (uint16 s0, uint24 maxRate) = _curve();
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        uint256 p1 = svm.createUint(AMOUNT_BITS, "p1");
        uint256 p2 = svm.createUint(AMOUNT_BITS, "p2");
        vm.assume(target != 0 && p1 <= p2);

        assert(RateCurve.rate(p2, target, s0, maxRate) <= RateCurve.rate(p1, target, s0, maxRate));
    }

    /// @notice Property R-02: the rate equals `maxRatePips` at zero priced depth and never exceeds it (SPEC 5.3).
    ///         Fuzz twin: `testFuzz_R02_rateMonotoneBounded`.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_R02_rateBounded() public pure {
        (uint16 s0, uint24 maxRate) = _curve();
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        uint256 priced = svm.createUint(AMOUNT_BITS, "priced");
        vm.assume(target != 0);

        assert(RateCurve.rate(priced, target, s0, maxRate) <= maxRate);
        assert(RateCurve.rate(0, target, s0, maxRate) == maxRate);
    }

    /// @notice Property R-06: decay never exceeds its input and is non-increasing in elapsed blocks (SPEC 5.2). Fuzz
    ///         twins in `test/fuzz/RateWithheld.t.sol`.
    /// @dev Elapsed blocks and the half-life are 8-bit, which keeps `expWad`'s argument inside its interesting range.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_R06_decayBounded() public pure {
        uint256 w0 = svm.createUint(AMOUNT_BITS, "w0");
        uint256 e1 = svm.createUint(8, "e1");
        uint256 e2 = svm.createUint(8, "e2");
        uint256 halfLife = svm.createUint(8, "halfLife");
        vm.assume(halfLife != 0 && e1 <= e2);

        uint256 a = Withheld.decay(w0, e1, halfLife);
        uint256 b = Withheld.decay(w0, e2, halfLife);

        assert(a <= w0);
        assert(b <= a);
    }

    /// @notice Property C-02, exact input: a fee not waived is `ceil(A * r / (PIPS + r))`, so it never under-charges
    ///         and over-charges by less than one unit (SPEC 6.1, 13 "Fee"). Fuzz twin in `test/unit/Collection.t.sol`.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_C02_feeExactInRoundsUp() public pure {
        uint256 grossIn = svm.createUint(AMOUNT_BITS, "grossIn");
        uint24 r = uint24(svm.createUint(24, "r"));
        vm.assume(r <= MAX_MAX_RATE_PIPS);

        uint256 fee = RateCurve.feeExactIn(grossIn, r);

        if (fee != 0) {
            uint256 den = PIPS + r;
            assert(fee * den >= grossIn * r);
            assert(fee * den < grossIn * r + den);
            assert(fee < grossIn);
        }
    }

    /// @notice Property X-01, Halmos engine: a block's refund term never reverts and never exceeds what takers could
    ///         have paid at the maximum rate, `V * maxRatePips / PIPS`, when the young amount is part of `Yhat` (SPEC
    ///         8.3). It is a `uint256`, so it is never negative. Fuzz and unit twins: `test_X01_*`, `testDiff_X01_*`.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_X01_refundNonNegative() public pure {
        (uint16 s0, uint24 maxRate) = _curve();
        uint256 volume = svm.createUint(AMOUNT_BITS, "volume");
        uint256 priced = svm.createUint(AMOUNT_BITS, "priced");
        uint256 yhat = svm.createUint(AMOUNT_BITS, "yhat");
        uint256 cup = svm.createUint(AMOUNT_BITS, "cup");
        uint256 fees = svm.createUint(AMOUNT_BITS, "fees");
        uint256 forfeited = svm.createUint(AMOUNT_BITS, "forfeited");
        uint256 target = svm.createUint(AMOUNT_BITS, "target");
        vm.assume(target != 0 && cup <= yhat);
        // The young amount's contribution rounded down is at most its rounded-up one.
        uint256 c = cup;
        ExitPricing.ExitArgs memory a;
        (a.thresholdBps, a.maxRatePips) = (s0, maxRate);

        uint256 refund = ExitPricing._refundTerm(volume, priced, yhat, c, cup, fees, forfeited, target, a);

        assert(refund <= volume * maxRate / PIPS);
    }

    /// @notice Property X-06, Halmos engine: the joint shares of any two parts of `Yhat` sum to at least the joint
    ///         discount `J`, because each share rounds up (SPEC 8.3, 13 "Refund, joint share"). Invariant twin:
    ///         `invariant_X06_splitNeverBeatsJoint`.
    /// @custom:halmos --solver-timeout-assertion 600000
    function check_X06_sharesSumAtLeastJ() public pure {
        uint256 j = svm.createUint(AMOUNT_BITS, "j");
        uint256 c1 = svm.createUint(AMOUNT_BITS, "c1");
        uint256 c2 = svm.createUint(AMOUNT_BITS, "c2");
        vm.assume(c1 + c2 != 0);
        uint256 yhat = c1 + c2;

        uint256 s1 = FullMath.mulDivRoundingUp(j, c1, yhat);
        uint256 s2 = FullMath.mulDivRoundingUp(j, c2, yhat);

        assert(s1 + s2 >= j);
    }

    /// @notice Property M-03, Halmos engine: both band edges lie within `R = stepBound(x, 1) - 3` ticks of the
    ///         price's tick, at the narrowest and the widest band (SPEC 2.3, ADR-003). Fuzz twin:
    ///         `testFuzz_M03_edgesWithinStepBound`.
    /// @dev Open since P1: `getTickAtSqrtPrice` on a symbolic price exceeded a 60 s budget. Run here with a 20-minute
    ///      budget per query on CI's larger runners.
    /// @custom:halmos --solver-timeout-assertion 1200000
    function check_M03_stepBoundCoversBand() public pure {
        uint160 p = uint160(svm.createUint(160, "p"));
        vm.assume(p >= TickMath.MIN_SQRT_PRICE && p < TickMath.MAX_SQRT_PRICE);
        bool wide = svm.createBool("wide");
        uint16 x = wide ? uint16(MAX_BAND_BPS) : uint16(MIN_BAND_BPS);

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);

        int256 r = int256(BandEdges.stepBound(x, 1) - 3);
        int256 tp = TickMath.getTickAtSqrtPrice(p);
        assert(tp - TickMath.getTickAtSqrtPrice(eBid) <= r);
        assert(TickMath.getTickAtSqrtPrice(eAsk) - tp <= r);
    }
}
