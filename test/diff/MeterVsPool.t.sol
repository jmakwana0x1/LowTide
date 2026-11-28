// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MAX_BAND_BPS, MIN_BAND_BPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title MeterVsPoolTest
/// @notice Property M-01: the meter against the real PoolManager at zero tolerance.
/// @dev Ported from KEEL `test/differential/MeterVsPool.t.sol` (commit c9a5533), retargeted to `BandMeter` and to
///      the band edges from `BandEdges._bandEdges`. The pools are hookless so that the PoolManager's charge is the
///      pool's alone: `depth + fee` must equal the gross input of an exact-input swap with the limit at the edge,
///      and the pool must end exactly at the edge. Both sides are separate tests, so a defect localizes by side.
contract MeterVsPoolTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Number of fixed seeds the coverage test replays per side. 80 keeps the 160 walks, each with its
    ///         own token pair and pool, under the 2^30 test gas limit.
    uint256 internal constant COVERAGE_SEEDS = 80;

    /// @notice Builds a random registrable book from `seed` and returns the band it is measured on.
    /// @dev Fee tier from `FEE_TIERS`; bandBps 50 to 1,000; a spacing that registers for it, near the smallest
    ///      half the time; an off-grid price from `_drawBookPrice`, near a bitmap-word edge half the time;
    ///      1 to 12 positions within up to 60 spacings of the price, with gaps.
    function _randomRegistrableBook(uint256 seed) internal returns (uint16 bandBps) {
        bandBps = uint16(bound(uint256(keccak256(abi.encode(seed, "x"))), MIN_BAND_BPS, MAX_BAND_BPS));
        int24 sp = _drawSpacing(bandBps, uint256(keccak256(abi.encode(seed, "s"))));
        uint24 fee = FEE_TIERS[seed % FEE_TIERS.length];
        _newHooklessPool(fee, sp, _drawBookPrice(uint256(keccak256(abi.encode(seed, "p"))), sp, bandBps));
        int24 span = sp * int24(int256(1 + uint256(keccak256(abi.encode(seed, "w"))) % 60));
        _randomBook(seed, 1 + uint256(keccak256(abi.encode(seed, "n"))) % 12, span);
    }

    /// @notice Walks to the edge, swaps to it on the PoolManager, and asserts the two agree exactly.
    function _assertMeterEqualsPool(uint160 edge) internal returns (BandMeter.Walk memory m) {
        m = _walk(edge, 0);
        uint256 gross = _poolGrossIn(edge);
        (uint160 after_,,,) = manager.getSlot0(bookId);

        assertFalse(m.capped, "capped on a registrable config");
        assertFalse(m.anchorMismatch, "anchor mismatch on a consistent book");
        assertTrue(m.reachedPrice, "meter did not reach the edge");
        assertEq(after_, edge, "pool did not reach the edge");
        assertEq(m.depth + m.fee, gross, "M-01: meter != PoolManager");
        if (bookKey.fee == 0) assertEq(m.depth, gross, "M-01: pre-fee depth != charge at fee 0");
    }

    /// @notice Property M-01, ask side: `D_ask` plus the LP fee equals the PoolManager's charge to move the price
    ///         to `e_ask`, at zero tolerance.
    /// @dev Domain: `_randomRegistrableBook`.
    /// forge-config: default.fuzz.runs = 1000
    /// forge-config: ci.fuzz.runs = 10000
    function testDiff_M01_meterEqualsPoolSwap_ask(uint256 seed) public {
        uint16 bandBps = _randomRegistrableBook(seed);
        (, uint160 eAsk) = _edges(bandBps);

        _assertMeterEqualsPool(eAsk);
    }

    /// @notice Property M-01, bid side: `D_bid` plus the LP fee equals the PoolManager's charge to move the price
    ///         to `e_bid`, at zero tolerance.
    /// @dev Domain: `_randomRegistrableBook`.
    /// forge-config: default.fuzz.runs = 1000
    /// forge-config: ci.fuzz.runs = 10000
    function testDiff_M01_meterEqualsPoolSwap_bid(uint256 seed) public {
        uint16 bandBps = _randomRegistrableBook(seed);
        (uint160 eBid,) = _edges(bandBps);

        _assertMeterEqualsPool(eBid);
    }

    /// @notice Property M-01 on every fee tier and both sides, with liquidity at the price and more behind a
    ///         void on each side, so the walk crosses zero-liquidity stretches.
    function test_M01_allTiersWithGap() public {
        for (uint256 tier; tier < FEE_TIERS.length; tier++) {
            for (uint256 side; side < 2; side++) {
                int24 sp = _minSpacing(MAX_BAND_BPS);
                _newHooklessPool(FEE_TIERS[tier], sp, SQRT_PRICE_1_1 + 1 + uint160(tier));
                _addPosition(-2 * sp, 2 * sp, 1e18);
                _addPosition(20 * sp, 25 * sp, 5e18);
                _addPosition(-25 * sp, -20 * sp, 5e18);
                (uint160 eBid, uint160 eAsk) = _edges(MAX_BAND_BPS);

                BandMeter.Walk memory m = _assertMeterEqualsPool(side == 0 ? eBid : eAsk);

                assertGt(m.crossings, 2, "vacuous: the void was not crossed");
            }
        }
    }

    /// @notice Property M-01 (SPEC 4.1): at the bottom of the price domain the bid band is empty: its edge is
    ///         `p`, the walk takes no step and measures zero, and no bid swap can execute.
    function test_M01_emptyBandAtDomainEdge() public {
        _newHooklessPool(DEFAULT_LP_FEE, DEFAULT_TICK_SPACING, TickMath.MIN_SQRT_PRICE);
        (uint160 eBid,) = _edges(MIN_BAND_BPS);

        BandMeter.Walk memory m = _walk(eBid, 0);

        assertEq(eBid, TickMath.MIN_SQRT_PRICE, "premise: bid edge is not p");
        assertEq(m.depth, 0, "empty band measured nonzero depth");
        assertEq(m.steps, 0, "empty band took a step");
        assertTrue(m.reachedPrice, "empty band walk not complete");
    }

    /// @notice Property M-01 is not vacuous: over fixed seeds, the zero-tolerance walks include tick crossings,
    ///         bitmap-word steps and zero-liquidity stretches.
    /// @dev Ported from KEEL `test_differentialCoverage`. A walk had a zero-liquidity stretch when the pool's
    ///      active liquidity is zero at the edge.
    function test_M01_differentialCoverage() public {
        uint256 walks;
        uint256 withCrossings;
        uint256 withWordSteps;
        uint256 withGap;
        for (uint256 seed; seed < COVERAGE_SEEDS; seed++) {
            for (uint256 side; side < 2; side++) {
                uint16 bandBps = _randomRegistrableBook(seed * 2 + side);
                (uint160 eBid, uint160 eAsk) = _edges(bandBps);

                BandMeter.Walk memory m = _assertMeterEqualsPool(side == 0 ? eBid : eAsk);

                walks++;
                if (m.crossings > 0) withCrossings++;
                if (m.steps > m.crossings + 1) withWordSteps++;
                if (manager.getLiquidity(bookId) == 0) withGap++;
            }
        }
        emit log_named_uint("walks", walks);
        emit log_named_uint("with tick crossings", withCrossings);
        emit log_named_uint("with word-boundary steps", withWordSteps);
        emit log_named_uint("ending in a zero-liquidity stretch", withGap);
        assertGt(withCrossings, walks / 4, "vacuous: crossings rarely exercised");
        assertGt(withWordSteps, walks / 10, "vacuous: word-boundary steps rarely exercised");
        assertGt(withGap, walks / 20, "vacuous: zero-liquidity stretches never exercised");
    }
}
