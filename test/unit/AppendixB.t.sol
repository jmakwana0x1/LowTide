// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {WithheldState} from "../../src/types/LowtideTypes.sol";

/// @title AppendixBTest
/// @notice Reproduces SPEC Appendix B.1 (rate) and B.5 (withheld depth) exactly, with the numbers printed by
///         `python3 -I reference/spec_examples.py`.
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
