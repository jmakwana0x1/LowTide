// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {WithheldState} from "../../src/types/LowtideTypes.sol";

/// @title AppendixBTest
/// @notice Reproduces SPEC Appendix B.1 (rate), B.2 (collection) and B.5 (withheld depth) exactly, with the
///         numbers printed by `python3 -I reference/spec_examples.py`.
/// @dev Appendix B runs on target 100,000, threshold 25%, maximum rate 1.00% and `H = 60`, in base units.
contract AppendixBTest is Test {
    /// @notice Appendix B target, in base units of the side's input currency.
    uint256 internal constant TARGET = 100_000;
    /// @notice Appendix B threshold, in basis points (25%).
    uint16 internal constant THRESHOLD_BPS = 2500;
    /// @notice Appendix B maximum rate, in pips (1.00%).
    uint24 internal constant MAX_RATE_PIPS = 10_000;
    /// @notice Appendix B half-life, in blocks.
    uint32 internal constant HALF_LIFE = 60;
    /// @notice B.5 depth before the aged withdrawal, in base units.
    uint256 internal constant B5_DEPTH_BEFORE = 90_000;
    /// @notice B.5 aged withdrawal's band contribution, in base units.
    uint256 internal constant B5_WITHDRAWN = 30_000;
    /// @notice B.5 block of the withdrawal, in blocks; any block works, the decay depends only on elapsed blocks.
    uint64 internal constant B5_BLOCK = 1000;

    /// @notice B.2 rate, in pips: the B.1 rate at priced depth 60,000.
    uint24 internal constant B2_RATE = 2000;
    /// @notice B.2 exact-input gross amount, in base units.
    uint256 internal constant B2_GROSS = 10_020;
    /// @notice B.2 net amount, in base units: what reaches the pool on exact input, what the swap takes on exact
    ///         output.
    uint256 internal constant B2_NET = 10_000;
    /// @notice B.2 fee, in base units.
    uint256 internal constant B2_FEE = 20;
    /// @notice B.2 dust gross amount, in base units.
    uint256 internal constant B2_DUST = 1;

    /// @notice Withheld depth driven through `Withheld.accrue`, as the hook stores it.
    WithheldState internal withheld;

    /// @notice Property R-01, Appendix B.1: priced depth 75,000 / 67,500 / 60,000 / 30,000 / 0 prices at
    ///         0 / 1,000 / 2,000 / 6,000 / 10,000 pips.
    function test_R01_appendixB1Rates() public pure {
        uint256[5] memory priced = [uint256(75_000), 67_500, 60_000, 30_000, 0];
        uint24[5] memory expected = [uint24(0), 1000, 2000, 6000, 10_000];

        for (uint256 i; i < priced.length; i++) {
            assertEq(RateCurve.rate(priced[i], TARGET, THRESHOLD_BPS, MAX_RATE_PIPS), expected[i], "B.1 rate");
        }
    }

    /// @notice Property C-02, Appendix B.2 exact input: gross 10,020 at 2,000 pips pays fee 20 and nets 10,000 to the
    ///         pool.
    function test_C02_appendixB2ExactIn() public pure {
        uint256 fee = RateCurve.feeExactIn(B2_GROSS, B2_RATE);

        assertEq(fee, B2_FEE, "B.2 exact-input fee");
        assertEq(B2_GROSS - fee, B2_NET, "B.2 net to pool");
    }

    /// @notice Property C-02, Appendix B.2 exact output: a net input of 10,000 at 2,000 pips pays fee 20, so the
    ///         swapper pays 10,020.
    function test_C02_appendixB2ExactOut() public pure {
        uint256 fee = RateCurve.feeExactOut(B2_NET, B2_RATE);

        assertEq(fee, B2_FEE, "B.2 exact-output fee");
        assertEq(B2_NET + fee, B2_GROSS, "B.2 swapper pays");
    }

    /// @notice Property C-04, Appendix B.2 dust: gross 1 at 10,000 pips has its fee waived.
    function test_C04_appendixB2Dust() public pure {
        assertEq(RateCurve.feeExactIn(B2_DUST, MAX_RATE_PIPS), 0, "B.2 dust waived");
        assertGt(RateCurve.feeExactIn(B2_GROSS, MAX_RATE_PIPS), 0, "premise: the rate charges larger inputs");
    }

    /// @notice Property R-06, Appendix B.5: an aged withdrawal of 30,000 from 90,000 prices at 0 pips at +0, +30
    ///         and +60 blocks, 1,000 pips at +120 and 1,500 pips at +180.
    function test_R06_appendixB5Withheld() public {
        uint256 depthAfter = B5_DEPTH_BEFORE - B5_WITHDRAWN;
        uint64[5] memory elapsed = [uint64(0), 30, 60, 120, 180];
        uint24[5] memory expected = [uint24(0), 0, 0, 1000, 1500];

        Withheld.accrue(withheld, B5_BLOCK, HALF_LIFE, B5_WITHDRAWN, B5_WITHDRAWN);

        for (uint256 i; i < elapsed.length; i++) {
            (uint256 wBid, uint256 wAsk) = Withheld.valueAt(withheld, B5_BLOCK + elapsed[i], HALF_LIFE);
            assertEq(wBid, wAsk, "both sides decay alike");
            uint24 r = RateCurve.rate(depthAfter + wBid, TARGET, THRESHOLD_BPS, MAX_RATE_PIPS);
            assertEq(r, expected[i], "B.5 rate");
        }
    }
}
