// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {BPS} from "../types/LowtideTypes.sol";

/// @title BandEdges
/// @notice Geometry of the measurement band: where its edges sit (SPEC 1) and how many walk steps it can need
///         (SPEC 2.3).
/// @dev One library supplies the band to the meter, the closed form, every test and, through the differential
///      suite, the reference (property M-06).
library BandEdges {
    /// @notice Scale of `sqrt((BPS -/+ x) * SQRT_INPUT_SCALE)`: the result is `sqrt(1 -/+ x)` in 1e18 fixed point.
    /// @dev (1e18)^2 / BPS = 1e32, so sqrt((BPS - x) * 1e32) = sqrt(1 - x/BPS) * 1e18.
    uint256 internal constant SQRT_INPUT_SCALE = 1e32;

    /// @notice One in 1e18 fixed point, the scale of `sqrt(1 -/+ x)`.
    uint256 internal constant WAD = 1e18;

    /// @notice Lowest sqrt price a v4 swap accepts as a limit, as sqrtPriceX96 (SPEC 1).
    /// @dev `Pool.swap` requires a zeroForOne limit strictly above `MIN_SQRT_PRICE`.
    uint160 internal constant MIN_EDGE = TickMath.MIN_SQRT_PRICE + 1;

    /// @notice Highest sqrt price a v4 swap accepts as a limit, as sqrtPriceX96 (SPEC 1).
    /// @dev `Pool.swap` requires a oneForZero limit strictly below `MAX_SQRT_PRICE`.
    uint160 internal constant MAX_EDGE = TickMath.MAX_SQRT_PRICE - 1;

    /// @notice The bid and ask edges of the band around an open price.
    /// @dev SPEC 1 "Band" and SPEC 13 "Band edges". `e = floor(p * floor(sqrt(1 -/+ x)))`, clamped into
    ///      `[MIN_EDGE, MAX_EDGE]`, then capped at `p`, so `eBid <= p <= eAsk` always, and both are strict on
    ///      `p` in `[MIN_SQRT_PRICE + 2, MAX_SQRT_PRICE - 2]` (property M-06). The only source of band edges.
    /// @param p Open price `p_b`, as sqrtPriceX96. Any value `initialize` accepts.
    /// @param bandBps Half-width `x` of the band, in basis points. Caller guarantees `0 < bandBps < BPS`.
    /// @return eBid Bid edge `e_bid`, as sqrtPriceX96.
    /// @return eAsk Ask edge `e_ask`, as sqrtPriceX96.
    function _bandEdges(uint160 p, uint16 bandBps) internal pure returns (uint160 eBid, uint160 eAsk) {
        // Rounds down (SPEC 13, "Band edges"): floor sqrt, the same one `stepBound` takes.
        uint256 fBid = FixedPointMathLib.sqrt((BPS - bandBps) * SQRT_INPUT_SCALE);
        uint256 fAsk = FixedPointMathLib.sqrt((BPS + bandBps) * SQRT_INPUT_SCALE);
        // Rounds down (SPEC 13, "Band edges"): floor of the product. p < 2^160 and f < 2^61, so neither product
        // overflows.
        uint256 rawBid = uint256(p) * fBid / WAD;
        uint256 rawAsk = uint256(p) * fAsk / WAD;
        // Clamp into the swap-limit domain, then cap at p (SPEC 1). Both casts are safe: each value is bounded
        // by MAX_EDGE or by p, both below 2^160.
        // forge-lint: disable-next-line(unsafe-typecast)
        eBid = rawBid < MIN_EDGE ? MIN_EDGE : uint160(rawBid);
        if (eBid > p) eBid = p;
        // forge-lint: disable-next-line(unsafe-typecast)
        eAsk = rawAsk > MAX_EDGE ? MAX_EDGE : uint160(rawAsk);
        if (eAsk < p) eAsk = p;
    }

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
