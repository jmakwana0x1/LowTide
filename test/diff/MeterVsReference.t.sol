// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MAX_BAND_BPS, MIN_BAND_BPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title MeterVsReferenceTest
/// @notice Properties M-02, M-03 and M-06 against the Python reference in `reference/`, which shares no code with
///         `src/` or v4-core. A rounding defect inside v4-core's own swap math would be invisible to the
///         PoolManager differential (M-01) and visible here.
/// @dev Runs only under `FOUNDRY_PROFILE=diff` (`make diff`), which enables `vm.ffi`.
contract MeterVsReferenceTest is Books {
    /// @notice Property M-02: the meter's depth, fee, step count and crossings equal the reference walk on
    ///         random registrable books, both sides, at zero tolerance.
    /// @dev Domain: as M-01. Ported from KEEL `MeterVsPython.t.sol` (commit c9a5533).
    /// forge-config: diff.fuzz.runs = 300
    function testDiff_M02_meterEqualsReference(uint256 seed) public {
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
        (uint256 depth, uint256 fee, uint256 steps, uint256 crossings) = abi.decode(
            _ffi("reference/ffi_walk.py", "", _bookArg(edge)), (uint256, uint256, uint256, uint256)
        );

        assertTrue(m.reachedPrice, "premise: walk incomplete");
        assertEq(m.depth, depth, "M-02: depth != reference");
        assertEq(m.fee, fee, "M-02: fee != reference");
        assertEq(m.steps, steps, "M-02: step count != reference");
        assertEq(m.crossings, crossings, "M-02: crossings != reference");
    }

    /// @notice Property M-03: `stepBound` equals the reference's over the whole registered domain.
    /// @dev Domain: bandBps 50 to 1,000; spacing 1 to 32,767 (v4-core's range).
    /// forge-config: diff.fuzz.runs = 500
    function testDiff_M03_stepBoundEqualsReference(uint256 bandSeed, uint256 spacingSeed) public {
        uint256 x = bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS);
        int24 sp = int24(int256(bound(spacingSeed, 1, uint256(int256(TickMath.MAX_TICK_SPACING)))));

        uint256 got = BandEdges.stepBound(x, sp);
        uint256 want = abi.decode(
            _ffi("reference/ffi_band.py", "stepbound", string.concat(vm.toString(x), ",", vm.toString(sp))),
            (uint256)
        );

        assertEq(got, want, "M-03: stepBound != reference");
    }

    /// @notice Property M-03 at the domain's corners and the 2% spacing threshold, every band at spacing 1.
    function test_M03_stepBoundEqualsReferenceAtCorners() public {
        int24[5] memory spacings = [int24(1), 6, 7, 60, TickMath.MAX_TICK_SPACING];
        uint256[4] memory bands = [uint256(MIN_BAND_BPS), 199, 200, MAX_BAND_BPS];
        for (uint256 i; i < spacings.length; i++) {
            for (uint256 j; j < bands.length; j++) {
                uint256 want = abi.decode(
                    _ffi(
                        "reference/ffi_band.py",
                        "stepbound",
                        string.concat(vm.toString(bands[j]), ",", vm.toString(spacings[i]))
                    ),
                    (uint256)
                );
                assertEq(BandEdges.stepBound(bands[j], spacings[i]), want, "M-03: stepBound != reference");
            }
        }
    }

    /// @notice Property M-06: `_bandEdges` equals the reference's edges over the whole price domain, so one
    ///         definition supplies the meter, the closed form and the reference.
    /// @dev Domain: p in [MIN_SQRT_PRICE, MAX_SQRT_PRICE - 1], bandBps 50 to 1,000; a quarter of the draws sit
    ///      within 4 of either end of the domain, where the clamp and the cap bind.
    /// forge-config: diff.fuzz.runs = 500
    function testDiff_M06_bandEdgesEqualReference(uint256 pSeed, uint256 bandSeed) public {
        uint160 p = _drawDomainPrice(pSeed);
        uint16 x = uint16(bound(bandSeed, MIN_BAND_BPS, MAX_BAND_BPS));

        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, x);
        (uint256 wantBid, uint256 wantAsk) = abi.decode(
            _ffi(
                "reference/ffi_band.py", "edges", string.concat(vm.toString(uint256(p)), ",", vm.toString(x))
            ),
            (uint256, uint256)
        );

        assertEq(eBid, wantBid, "M-06: bid edge != reference");
        assertEq(eAsk, wantAsk, "M-06: ask edge != reference");
    }

    /// @notice A sqrt price anywhere in the domain, biased toward both ends.
    function _drawDomainPrice(uint256 seed) internal pure returns (uint160) {
        uint256 lo = TickMath.MIN_SQRT_PRICE;
        uint256 hi = TickMath.MAX_SQRT_PRICE - 1;
        uint256 mode = seed % 8;
        if (mode == 0) return uint160(bound(seed >> 3, lo, lo + 4));
        if (mode == 1) return uint160(bound(seed >> 3, hi - 4, hi));
        return uint160(bound(seed >> 3, lo, hi));
    }
}
