// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MAX_BAND_BPS, MIN_BAND_BPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title ContributionTest
/// @notice Properties S-04 (contribution site) and M-04 against the exact rational reference in
///         `reference/ffi_contribution.py`.
/// @dev Ported from KEEL `test/differential/Contribution.t.sol` (commit c9a5533), retargeted to `BandMeter`. Runs
///      only under `FOUNDRY_PROFILE=diff`.
contract ContributionTest is Books {
    /// @notice Property S-04, SPEC 13 "Contribution": `contributionAt` equals the floor of the real-valued
    ///         contribution, so it never over-credits and is exact to one rounding.
    /// @dev Domain: full uint128 liquidity, every sqrt price in [MIN_SQRT_PRICE, MAX_SQRT_PRICE) for the range,
    ///      the anchor and the target, in any order (empty and reversed ranges included).
    /// forge-config: diff.fuzz.runs = 500
    function testDiff_S04_contributionAtIsFloorOfTruth(
        uint128 liquidity,
        uint160 a,
        uint160 b,
        uint160 anchor,
        uint160 target
    ) public {
        a = _sqrtInDomain(a);
        b = _sqrtInDomain(b);
        anchor = _sqrtInDomain(anchor);
        target = _sqrtInDomain(target);
        (uint160 lower, uint160 upper) = a < b ? (a, b) : (b, a);

        uint256 got = BandMeter.contributionAt(liquidity, lower, upper, anchor, target);
        (uint256 floorTruth,) = abi.decode(
            _ffi(
                "reference/ffi_contribution.py",
                "s",
                string.concat(
                    vm.toString(uint256(liquidity)),
                    ",",
                    vm.toString(uint256(lower)),
                    ",",
                    vm.toString(uint256(upper)),
                    ",",
                    vm.toString(uint256(anchor)),
                    ",",
                    vm.toString(uint256(target))
                )
            ),
            (uint256, bool)
        );

        assertEq(got, floorTruth, "S-04: contributionAt != floor(truth)");
    }

    /// @notice Property M-04 against the reference: on random registrable books, the meter's depth and the sum
    ///         of closed-form contributions equal the reference's, the sum never exceeds the depth, and the gap
    ///         is below `steps + n`, with `n` counted by the reference from real-valued contributions.
    /// @dev Domain: as M-01, both sides.
    /// forge-config: diff.fuzz.runs = 300
    function test_M04_gapBelowStepsPlusPositions(uint256 seed) public {
        uint16 bandBps = uint16(bound(uint256(keccak256(abi.encode(seed, "x"))), MIN_BAND_BPS, MAX_BAND_BPS));
        int24 sp = _drawSpacing(bandBps, uint256(keccak256(abi.encode(seed, "s"))));
        _newHooklessPool(
            FEE_TIERS[seed % FEE_TIERS.length],
            sp,
            _drawBookPrice(uint256(keccak256(abi.encode(seed, "p"))), sp, bandBps)
        );
        int24 span = sp * int24(int256(1 + uint256(keccak256(abi.encode(seed, "w"))) % 60));
        _randomBook(seed, 1 + uint256(keccak256(abi.encode(seed, "n"))) % 12, span);
        (uint160 eBid, uint160 eAsk) = _edges(bandBps);
        uint160 edge = seed % 2 == 0 ? eBid : eAsk;

        BandMeter.Walk memory m = _walk(edge, 0);
        (uint256 sum,) = _sumContributions(edge);
        (uint256 refDepth, uint256 refSum, uint256 refSteps, uint256 refN) = abi.decode(
            _ffi("reference/ffi_contribution.py", "g", string.concat(_bookArg(edge), "|", _positionsArg())),
            (uint256, uint256, uint256, uint256)
        );

        assertTrue(m.reachedPrice, "premise: walk incomplete");
        assertEq(m.depth, refDepth, "depth != reference");
        assertEq(sum, refSum, "sum of contributions != reference");
        assertEq(m.steps, refSteps, "steps != reference");
        assertLe(sum, m.depth, "M-04: contributions exceed depth");
        if (m.steps > 0) assertLt(m.depth - sum, m.steps + refN, "M-04: gap not below steps + n");
    }

    /// @notice Clamps a fuzzed value into the protocol's sqrt-price domain.
    function _sqrtInDomain(uint160 s) internal pure returns (uint160) {
        return uint160(bound(s, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
    }
}
