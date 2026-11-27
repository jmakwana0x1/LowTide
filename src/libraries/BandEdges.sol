// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {BPS} from "../types/LowtideTypes.sol";

/// @title BandEdges
/// @notice Geometry of the measurement band: how many walk steps a band of half-width `x` can need (SPEC 2.3).
/// @dev Phase 0 holds only `stepBound`, which `createPool` needs. Phase 1 adds `_bandEdges` and the sqrt
///      constants here, so one library supplies the band to the meter, the closed form and every test (M-06).
library BandEdges {
    /// @notice Scale of `sqrt((BPS -/+ x) * SQRT_INPUT_SCALE)`: the result is `sqrt(1 -/+ x)` in 1e18 fixed point.
    /// @dev (1e18)^2 / BPS = 1e32, so sqrt((BPS - x) * 1e32) = sqrt(1 - x/BPS) * 1e18.
    uint256 internal constant SQRT_INPUT_SCALE = 1e32;

    /// @notice One in 1e18 fixed point, the scale of `sqrt(1 -/+ x)`.
    uint256 internal constant WAD = 1e18;

    /// @notice Number of walk steps that a band of half-width `xBps` can need on any book, for this tick spacing.
    /// @dev Ported unchanged from KEEL `MandateLib.stepBound` (commit c9a5533); KEEL took `sqrt` from solmate,
    ///      this uses solady's, and both return floor(sqrt). Every step of a walk stops at a multiple of the tick
    ///      spacing (an initialized tick or a bitmap-word edge) or at the target, and each stop is a distinct
    ///      price. The downward side is the wider one (|ln(1 - x)| > ln(1 + x)) and spans `R` ticks, so a walk
    ///      takes at most `R / tickSpacing + 3` steps: the 3 covers the partial ticks at either end and the
    ///      final step. The book does not enter, so dust liquidity cannot raise it (property M-03, SPEC 2.3).
    ///      Rounds the sqrt down and the tick down (`getTickAtSqrtPrice` floors) per SPEC 13 "Step bound",
    ///      which can only widen `R`, so the bound errs high and a registered pool's walk always completes.
    /// @param xBps Half-width of the band, in basis points. Caller guarantees `0 < xBps < BPS`.
    /// @param tickSpacing Pool tick spacing, in ticks. Caller guarantees it is at least 1.
    /// @return Upper bound on the walk's step count, in steps.
    function stepBound(uint256 xBps, int24 tickSpacing) internal pure returns (uint256) {
        // sqrt(1 - x) in 1e18 fixed point. Rounds down (SPEC 13, "Step bound"): floor sqrt.
        uint256 f = FixedPointMathLib.sqrt((BPS - xBps) * SQRT_INPUT_SCALE);
        // Rounds down (SPEC 13, "Step bound"): division, then getTickAtSqrtPrice; both lower t and widen R.
        // Cast is safe: f <= WAD because xBps > 0, so the argument is at most 2^96 and fits in uint160.
        // forge-lint: disable-next-line(unsafe-typecast)
        int24 t = TickMath.getTickAtSqrtPrice(uint160(f * (1 << 96) / WAD));
        // Cast is safe: sqrt(1 - x) < 1 puts t below zero, so -t is positive and at most |MIN_TICK|.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 r = uint256(int256(-t)) + 1;
        // Cast is safe: the caller guarantees tickSpacing >= 1 (LowtideHook._validateSpacing).
        // forge-lint: disable-next-line(unsafe-typecast)
        return r / uint256(int256(tickSpacing)) + 3;
    }
}
