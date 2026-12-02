// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {BitMath} from "@uniswap/v4-core/src/libraries/BitMath.sol";
import {LiquidityMath} from "@uniswap/v4-core/src/libraries/LiquidityMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickBitmap} from "@uniswap/v4-core/src/libraries/TickBitmap.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {DeclineReason, MAX_WALK_STEPS} from "../types/LowtideTypes.sol";

/// @title BandMeter
/// @notice Measures the exact pre-fee input that moves a pool's price from the open price to a band edge, and
///         each position's share of it in closed form (SPEC 4).
/// @dev Ported from KEEL `DepthLib` (commit c9a5533). The external `ITickSource` reads become internal
///      `StateLibrary` reads (`extsload`); `walkSegments` is dropped because registration bounds every walk
///      within `MAX_WALK_STEPS` (SPEC 2.3, M-03).
///      `walk` is `external`, so the hook `delegatecall`s this linked library for its walk, which keeps the loop out of
///      the hook's runtime code (EIP-170, ADR-016); the closed form and helpers stay internal.
library BandMeter {
    using StateLibrary for IPoolManager;

    /// @notice Exact-input amount of the replayed swap: large enough that no real walk exhausts it, small enough
    ///         that `computeSwapStep`'s fee arithmetic cannot overflow.
    int256 internal constant UNBOUNDED_IN = -int256(uint256(type(uint128).max));

    /// @notice Where a walk starts, where it goes and when it may stop early.
    /// @param sqrtPriceStartX96 Open price `p_b`, as sqrtPriceX96.
    /// @param tickStart The pool's tick at `p_b`, from `slot0`.
    /// @param liquidityStart Active liquidity at `p_b`.
    /// @param sqrtPriceTargetX96 Band edge `e_s(b)` from `BandEdges._bandEdges`, as sqrtPriceX96.
    /// @param depthTarget Depth at which an early-stop walk ends, in the side's input currency; 0 walks the band.
    /// @param feePips The pool's static LP fee, in pips; only feeds the `fee` field, never `depth`.
    /// @param tickSpacing The pool's tick spacing, in ticks.
    struct WalkParams {
        uint160 sqrtPriceStartX96;
        int24 tickStart;
        uint128 liquidityStart;
        uint160 sqrtPriceTargetX96;
        uint256 depthTarget;
        uint24 feePips;
        int24 tickSpacing;
    }

    /// @notice The record of one walk.
    /// @param depth Pre-fee input accumulated, `D_s(b)`, in the side's input currency. Rounded up per step.
    /// @param fee LP fee on top of `depth`, in the same currency; `depth + fee` is what the PoolManager charges.
    /// @param steps Swap steps taken: tick crossings, bitmap-word edges and the final step, in steps.
    /// @param crossings Initialized ticks crossed.
    /// @param reachedPrice The walk arrived at the target price on a consistent book.
    /// @param proven `depthTarget > 0` and `depth >= depthTarget`: an early stop that proves the rate is zero.
    /// @param capped Stopped at `MAX_WALK_STEPS` short of the target. Unreachable on a registered pool (M-03).
    /// @param exhausted The unbounded input ran out short of the target.
    /// @param anchorMismatch A crossing would drive liquidity below zero: no measurement exists.
    struct Walk {
        uint256 depth;
        uint256 fee;
        uint256 steps;
        uint256 crossings;
        bool reachedPrice;
        bool proven;
        bool capped;
        bool exhausted;
        bool anchorMismatch;
    }

    /// @notice Reads the pool's current price, tick and active liquidity into walk parameters.
    /// @dev The open reads `p_b` once (SPEC 3 step 2) and walks both sides from it.
    /// @param manager The v4 PoolManager.
    /// @param poolId The pool to read.
    /// @param tickSpacing The pool's tick spacing, in ticks.
    /// @param feePips The pool's static LP fee, in pips.
    /// @param target Band edge to walk to, as sqrtPriceX96.
    /// @param depthTarget Early-stop depth in the side's input currency; 0 walks the band.
    /// @return p The parameters for `walk`.
    // slither-disable-next-line unused-return
    function spotParams(
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        uint24 feePips,
        uint160 target,
        uint256 depthTarget
    ) internal view returns (WalkParams memory p) {
        (uint160 sqrtPriceX96, int24 tick,,) = manager.getSlot0(poolId);
        p = WalkParams({
            sqrtPriceStartX96: sqrtPriceX96,
            tickStart: tick,
            liquidityStart: manager.getLiquidity(poolId),
            sqrtPriceTargetX96: target,
            depthTarget: depthTarget,
            feePips: feePips,
            tickSpacing: tickSpacing
        });
    }

    /// @notice Replays the exact-input swap the pool would run from the start price to the target, through the
    ///         live tick book, and sums each step's pre-fee input.
    /// @dev SPEC 4.1 and 4.2. Ported from KEEL `DepthLib.walk` (commit c9a5533). Every step is v4-core's
    ///      `SwapMath.computeSwapStep`, so `depth + fee` equals the PoolManager's charge (M-01). Rounds up per
    ///      step (SPEC 13, "Depth"), which makes the sum of closed-form contributions at most `depth` (M-04).
    /// @param manager The v4 PoolManager whose tick book is read through `extsload`.
    /// @param poolId The pool to walk.
    /// @param p Start state, target and early-stop depth.
    /// @return m The walk record.
    // slither-disable-next-line unused-return
    function walk(IPoolManager manager, PoolId poolId, WalkParams memory p)
        external
        view
        returns (Walk memory m)
    {
        // Empty band (SPEC 4.1): the edge is the price, so the walk takes no step and measures zero.
        if (p.sqrtPriceTargetX96 == p.sqrtPriceStartX96) {
            m.reachedPrice = true;
            return m;
        }
        bool zeroForOne = p.sqrtPriceTargetX96 < p.sqrtPriceStartX96;
        uint160 sqrtPriceX96 = p.sqrtPriceStartX96;
        int24 tick = p.tickStart;
        uint128 liquidity = p.liquidityStart;
        int256 remaining = UNBOUNDED_IN;

        // Bounded by MAX_WALK_STEPS: each iteration takes one step or breaks.
        while (sqrtPriceX96 != p.sqrtPriceTargetX96) {
            if (p.depthTarget != 0 && m.depth >= p.depthTarget) break;
            if (m.steps == MAX_WALK_STEPS) {
                m.capped = true;
                break;
            }
            if (remaining == 0) {
                m.exhausted = true;
                break;
            }
            (int24 tickNext, bool initialized) =
                _nextInitializedTickWithinOneWord(manager, poolId, tick, p.tickSpacing, zeroForOne);
            if (tickNext < TickMath.MIN_TICK) tickNext = TickMath.MIN_TICK;
            else if (tickNext > TickMath.MAX_TICK) tickNext = TickMath.MAX_TICK;
            uint160 sqrtPriceNextX96 = TickMath.getSqrtPriceAtTick(tickNext);
            uint160 stepTarget = zeroForOne
                ? (sqrtPriceNextX96 < p.sqrtPriceTargetX96 ? p.sqrtPriceTargetX96 : sqrtPriceNextX96)
                : (sqrtPriceNextX96 > p.sqrtPriceTargetX96 ? p.sqrtPriceTargetX96 : sqrtPriceNextX96);

            // Rounds up, per step (SPEC 13, "Depth"): v4-core's own step, so the pool's rounding.
            (uint160 sqrtPriceAfterX96, uint256 stepIn,, uint256 stepFee) =
                SwapMath.computeSwapStep(sqrtPriceX96, stepTarget, liquidity, remaining, p.feePips);
            unchecked {
                // stepIn + stepFee <= -remaining <= 2^128 - 1, so `remaining` stays in [-(2^128 - 1), 0]; depth
                // and fee are sums of at most MAX_WALK_STEPS such terms, far below 2^256; steps <= 32. The cast is
                // safe because stepIn + stepFee <= 2^128 - 1 < 2^255.
                // forge-lint: disable-next-line(unsafe-typecast)
                remaining += int256(stepIn + stepFee);
                m.depth += stepIn;
                m.fee += stepFee;
                m.steps++;
            }

            if (sqrtPriceAfterX96 == sqrtPriceNextX96) {
                if (initialized) {
                    (, int128 net) = manager.getTickLiquidity(poolId, tickNext);
                    if (zeroForOne) net = -net;
                    // Decline, never guess (SPEC 4.3): liquidity cannot go negative on a consistent book. The cast
                    // is safe because net < 0 makes -net positive, and |net| <= maxLiquidityPerTick < 2^127.
                    // forge-lint: disable-next-line(unsafe-typecast)
                    if (net < 0 && uint128(-net) > liquidity) {
                        m.anchorMismatch = true;
                        sqrtPriceX96 = sqrtPriceAfterX96;
                        break;
                    }
                    liquidity = LiquidityMath.addDelta(liquidity, net);
                    unchecked {
                        // At most one crossing per step, and steps <= MAX_WALK_STEPS.
                        m.crossings++;
                    }
                }
                tick = zeroForOne ? tickNext - 1 : tickNext;
            } else if (sqrtPriceAfterX96 != stepTarget) {
                // Stopped inside the step: only the unbounded input running out can do this.
                sqrtPriceX96 = sqrtPriceAfterX96;
                m.exhausted = true;
                break;
            }
            sqrtPriceX96 = sqrtPriceAfterX96;
        }
        m.reachedPrice = sqrtPriceX96 == p.sqrtPriceTargetX96 && !m.anchorMismatch;
        m.proven = p.depthTarget != 0 && m.depth >= p.depthTarget;
        // A lower bound that clears the depth target is a proof, not a partial walk.
        if (m.proven) m.capped = false;
    }

    /// @notice Whether a walk must be declined, and why.
    /// @dev SPEC 4.3: a walk with `anchorMismatch`, `exhausted` or `capped` prices its side at zero. Checked in
    ///      that order, so the reason names the most fundamental failure.
    /// @param m The walk record.
    /// @return declined True when no price may be computed from this walk.
    /// @return reason The reason; meaningful only when `declined`.
    function declineReason(Walk memory m) internal pure returns (bool declined, DeclineReason reason) {
        declined = m.anchorMismatch || m.exhausted || m.capped;
        if (m.anchorMismatch) reason = DeclineReason.ANCHOR_MISMATCH;
        else if (m.exhausted) reason = DeclineReason.EXHAUSTED;
        else if (m.capped) reason = DeclineReason.CAPPED;
    }

    /// @notice The share of a walk's depth supplied by liquidity on one range, in closed form.
    /// @dev SPEC 4.4. Ported from KEEL `DepthLib.contributionAt` (commit c9a5533).
    ///      `L * (sqrt(min(e, upper)) - sqrt(max(p, lower)))` in token1 upward,
    ///      `L * (1/sqrt(max(e, lower)) - 1/sqrt(min(p, upper)))` in token0 downward, zero when the range misses
    ///      the band. One rounding, down (SPEC 13, "Contribution"), so it never over-credits.
    /// @param liquidity The range's liquidity.
    /// @param sqrtLower Lower bound of the range, as sqrtPriceX96.
    /// @param sqrtUpper Upper bound of the range, as sqrtPriceX96.
    /// @param sqrtAnchor Open price `p_b`, as sqrtPriceX96.
    /// @param sqrtTarget Band edge `e_s(b)`, as sqrtPriceX96.
    /// @return Contribution, in token1 when `sqrtTarget > sqrtAnchor`, else in token0.
    function contributionAt(
        uint128 liquidity,
        uint160 sqrtLower,
        uint160 sqrtUpper,
        uint160 sqrtAnchor,
        uint160 sqrtTarget
    ) internal pure returns (uint256) {
        if (sqrtTarget > sqrtAnchor) {
            uint160 lo = sqrtAnchor > sqrtLower ? sqrtAnchor : sqrtLower;
            uint160 hi = sqrtTarget < sqrtUpper ? sqrtTarget : sqrtUpper;
            if (hi <= lo) return 0;
            // Rounds down, once (SPEC 13, "Contribution"): never over-credits.
            return SqrtPriceMath.getAmount1Delta(lo, hi, liquidity, false);
        } else if (sqrtTarget < sqrtAnchor) {
            uint160 lo = sqrtTarget > sqrtLower ? sqrtTarget : sqrtLower;
            uint160 hi = sqrtAnchor < sqrtUpper ? sqrtAnchor : sqrtUpper;
            if (hi <= lo) return 0;
            // Rounds down, once (SPEC 13, "Contribution"): never over-credits.
            return SqrtPriceMath.getAmount0Delta(lo, hi, liquidity, false);
        }
        return 0;
    }

    /// @notice The same closed form as `contributionAt`, rounded up: `cup` (SPEC 8.3).
    /// @dev SPEC 8.3 "Per block" and SPEC 13, "Contribution for the joint share, `cup`": amount formulas rounding up, so
    ///      the result is never below the exact real-valued contribution. With the ghost walk rounding down, any split
    ///      of the young liquidity has `cup` values summing to at least `Yhat` (X-06).
    /// @param liquidity The range's liquidity.
    /// @param sqrtLower Lower bound of the range, as sqrtPriceX96.
    /// @param sqrtUpper Upper bound of the range, as sqrtPriceX96.
    /// @param sqrtAnchor Open price `p_b`, as sqrtPriceX96.
    /// @param sqrtTarget Band edge `e_s(b)`, as sqrtPriceX96.
    /// @return Contribution rounded up, in token1 when `sqrtTarget > sqrtAnchor`, else in token0.
    function contributionAtUp(
        uint128 liquidity,
        uint160 sqrtLower,
        uint160 sqrtUpper,
        uint160 sqrtAnchor,
        uint160 sqrtTarget
    ) internal pure returns (uint256) {
        if (sqrtTarget > sqrtAnchor) {
            uint160 lo = sqrtAnchor > sqrtLower ? sqrtAnchor : sqrtLower;
            uint160 hi = sqrtTarget < sqrtUpper ? sqrtTarget : sqrtUpper;
            if (hi <= lo) return 0;
            // Rounds up (SPEC 13, "Contribution for the joint share, `cup`"): never below the exact contribution.
            return SqrtPriceMath.getAmount1Delta(lo, hi, liquidity, true);
        } else if (sqrtTarget < sqrtAnchor) {
            uint160 lo = sqrtTarget > sqrtLower ? sqrtTarget : sqrtLower;
            uint160 hi = sqrtAnchor < sqrtUpper ? sqrtAnchor : sqrtUpper;
            if (hi <= lo) return 0;
            // Rounds up (SPEC 13, "Contribution for the joint share, `cup`"): never below the exact contribution.
            return SqrtPriceMath.getAmount0Delta(lo, hi, liquidity, true);
        }
        return 0;
    }

    /// @notice The next initialized tick within one bitmap word in the walk's direction, else the word's edge.
    /// @dev v4-core `TickBitmap.nextInitializedTickWithinOneWord`, reading the word through `StateLibrary`
    ///      instead of from the pool's own storage. Ported from KEEL `V4TickSource` (commit c9a5533).
    /// @param manager The v4 PoolManager.
    /// @param poolId The pool.
    /// @param tick The walk's current tick.
    /// @param tickSpacing The pool's tick spacing, in ticks.
    /// @param lte True when the price falls (bid side).
    /// @return next The next initialized tick, or the word edge.
    /// @return initialized Whether `next` is initialized.
    function _nextInitializedTickWithinOneWord(
        IPoolManager manager,
        PoolId poolId,
        int24 tick,
        int24 tickSpacing,
        bool lte
    ) internal view returns (int24 next, bool initialized) {
        unchecked {
            // v4-core TickBitmap's own arithmetic. `next` is an edge of the word holding `compressed`. When
            // tickSpacing >= 3,466, |compressed| <= MAX_TICK / tickSpacing < 256, so the word is 0 or -1 and
            // |next| <= 256 * 32,767 = 8,388,352; otherwise |next| <= 887,272 + 256 * 3,466. Both are below 2^23,
            // so no int24 wraps; bitPos < 256, so the uint8 differences cannot underflow.
            int24 compressed = TickBitmap.compress(tick, tickSpacing);
            if (lte) {
                (int16 wordPos, uint8 bitPos) = TickBitmap.position(compressed);
                uint256 mask = type(uint256).max >> (uint256(type(uint8).max) - bitPos);
                uint256 masked = manager.getTickBitmap(poolId, wordPos) & mask;
                initialized = masked != 0;
                next = initialized
                    ? (compressed - int24(uint24(bitPos - BitMath.mostSignificantBit(masked)))) * tickSpacing
                    : (compressed - int24(uint24(bitPos))) * tickSpacing;
            } else {
                (int16 wordPos, uint8 bitPos) = TickBitmap.position(++compressed);
                uint256 mask = ~((1 << bitPos) - 1);
                uint256 masked = manager.getTickBitmap(poolId, wordPos) & mask;
                initialized = masked != 0;
                next = initialized
                    ? (compressed + int24(uint24(BitMath.leastSignificantBit(masked) - bitPos))) * tickSpacing
                    : (compressed + int24(uint24(type(uint8).max - bitPos))) * tickSpacing;
            }
        }
    }
}
