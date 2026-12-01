// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {ExitPricing} from "../../src/libraries/ExitPricing.sol";

/// @title RefundTest
/// @notice Property X-01 and X-05 on the refund arithmetic itself: SPEC 8.3's per-block terms reproduce Appendix B.4,
///         B.6 and B.8 exactly, and the currency conversion reproduces B.7 and never reverts.
/// @dev Appendix B's numbers are the output of `python3 -I reference/spec_examples.py` (target 100,000, threshold 25%,
///      maximum rate 1.00%); they are typed here from the appendix, never from running the code under test. The hook
///      level, where the inputs come from real ring records, is covered by `ExitRefundTest` and the invariants.
contract RefundTest is Test {
    /// @notice Appendix B target, in the side's input currency.
    uint128 internal constant TARGET = 100_000;
    /// @notice Appendix B threshold, in basis points.
    uint16 internal constant THRESHOLD_BPS = 2500;
    /// @notice Appendix B maximum rate, 1.00%, in pips.
    uint24 internal constant MAX_RATE_PIPS = 10_000;
    /// @notice Appendix B.8 maximum rate, 0.75%, in pips.
    uint24 internal constant B8_MAX_RATE_PIPS = 7500;
    /// @notice B.4 and B.6 surcharged volume: 40,000 spoofer plus 10,000 others.
    uint256 internal constant VOLUME = 50_000;
    /// @notice B.4 and B.6 honest depth.
    uint256 internal constant DEPTH = 60_000;

    /// @notice Property X-01, Appendix B.4: a lone spoof of 30,000 on 60,000 of depth, with the rate 0 at the open,
    ///         refunds 100: the discount on all 50,000 of volume at the 2,000 pips the spoof suppressed.
    function test_X01_spoofRefundB4() public pure {
        uint256 priced = DEPTH + 30_000;

        uint256 refund = ExitPricing._refundTerm(
            VOLUME, priced, 30_000, 30_000, 30_000, 0, 0, TARGET, _args(MAX_RATE_PIPS)
        );

        assertEq(refund, 100, "B.4: refund 100");
    }

    /// @notice Property X-01 and X-06, Appendix B.6: two lots of 15,000 each have individual terms 0 and shares 50,
    ///         so together they refund `J = 100`; three lots of 10,000 have shares 34 each, 102 in all.
    function test_X01_coalitionSharesB6() public pure {
        uint256 priced = DEPTH + 30_000;

        uint256 half = ExitPricing._refundTerm(
            VOLUME, priced, 30_000, 15_000, 15_000, 0, 0, TARGET, _args(MAX_RATE_PIPS)
        );
        uint256 third = ExitPricing._refundTerm(
            VOLUME, priced, 30_000, 10_000, 10_000, 0, 0, TARGET, _args(MAX_RATE_PIPS)
        );

        assertEq(half, 50, "B.6: share 50 per lot of 15,000");
        assertEq(third, 34, "B.6: share 34 per lot of 10,000");
        assertGe(2 * half, 100, "two shares cover J");
        assertGe(3 * third, 100, "three shares cover J");
    }

    /// @notice Property X-01, Appendix B.8: at a 0.75% maximum rate, `P = 74,991` and `Yhat = 42` give
    ///         `rate_u(P - Yhat) = 5.1` pips against a charged rate of 0, so `J = 51` on 10,000,000 of volume, at least
    ///         the 50 takers actually received.
    function test_X01_refundCoversChargedDiscount() public pure {
        uint256 volume = 10_000_000;

        uint256 refund =
            ExitPricing._refundTerm(volume, 74_991, 42, 0, 42, 0, 0, TARGET, _args(B8_MAX_RATE_PIPS));

        assertEq(refund, 51, "B.8: J 51 with the unfloored counterfactual rate");
        assertGe(refund, 50, "never below the discount at the floored rate");
    }

    /// @notice Property X-01: a side with no surcharged volume refunds nothing, whatever the depths.
    /// @param priced Priced depth.
    /// @param yhat Young depth.
    function testFuzz_X01_noVolumeNoRefund(uint128 priced, uint128 yhat) public pure {
        uint256 refund =
            ExitPricing._refundTerm(0, priced, yhat, yhat, yhat, 0, 0, TARGET, _args(MAX_RATE_PIPS));

        assertEq(refund, 0, "no volume, no refund");
    }

    /// @notice Property X-05, Appendix B.7: a bid refund of 100 token0 against a withdrawal of 0 token0 and 5,000
    ///         token1 at `p = 1.1 * 2^96` converts up to 121 token1.
    function test_X05_refundCurrencyB7() public pure {
        uint160 p = uint160(uint256(11) * (1 << 96) / 10);

        uint256 taken = ExitPricing._convertCapped(100, p, true, 5000);

        assertEq(taken, 121, "B.7: 121 token1");
    }

    /// @notice Property X-05: a conversion never reverts and never takes more than is available, at any amount and
    ///         price, including amounts whose exact conversion exceeds 256 bits.
    /// @dev Domain: amount anywhere in uint256, price anywhere in v4's range, available below 2^128 (a principal).
    /// @param amount The amount owed in the source currency.
    /// @param price The open price, as sqrtPriceX96, bounded to v4's range.
    /// @param available What is left in the target currency.
    /// @param zeroToOne The direction.
    function testFuzz_X05_conversionNeverReverts(
        uint256 amount,
        uint160 price,
        uint128 available,
        bool zeroToOne
    ) public pure {
        price = uint160(
            bound(price, 4_295_128_739, 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342)
        );

        uint256 taken = ExitPricing._convertCapped(amount, price, zeroToOne, available);

        assertLe(taken, available, "never more than available");
    }

    /// @notice Appendix B's pool curve, with a chosen maximum rate.
    /// @param maxRatePips The maximum rate, in pips.
    /// @return a Exit arguments carrying only the curve.
    function _args(uint24 maxRatePips) internal pure returns (ExitPricing.ExitArgs memory a) {
        a.thresholdBps = THRESHOLD_BPS;
        a.maxRatePips = maxRatePips;
        a.targetBid = TARGET;
        a.targetAsk = TARGET;
    }
}
