// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {GhostState as Ghost, LotBook, LotRef, MAX_WALK_STEPS} from "../types/LowtideTypes.sol";
import {BandMeter} from "./BandMeter.sol";

/// @title GhostBook
/// @notice The second tick book of a pool's unexpired lots (SPEC 8.1, 8.3): kept in step with adds, removals and
///         expiry, its pointer moved at each open, and walked across the band to measure `Yhat`.
/// @dev The ghost book holds exactly the unexpired lots' liquidity. That liquidity is in the pool, so every tick with a
///      nonzero `youngNet` is initialized in the pool's own bitmap, which the pointer and the walk read through
///      `BandMeter._nextInitializedTickWithinOneWord`. `expire` is `external` (ADR-016); the rest is `internal` and
///      compiled into the linked libraries that call it.
library GhostBook {
    /// @notice Adds a lot's liquidity to the ghost book at its range.
    /// @dev SPEC 8.1: `+x` at the lower tick and `-x` at the upper tick, and `x` joins `active` when the range holds the
    ///      pointer's tick (`lower <= tick < upper`). `x` is a v4 position's liquidity, below `2^127`, so it fits
    ///      `int128`.
    /// @param g The pool's ghost book.
    /// @param tickLower The lot's lower tick.
    /// @param tickUpper The lot's upper tick.
    /// @param x The liquidity added, in liquidity units.
    function add(Ghost storage g, int24 tickLower, int24 tickUpper, uint128 x) internal {
        // forge-lint: disable-next-line(unsafe-typecast)
        int128 net = int128(x);
        g.youngNet[tickLower] += net;
        g.youngNet[tickUpper] -= net;
        int24 t = g.pointerTick;
        if (tickLower <= t && t < tickUpper) g.active += x;
    }

    /// @notice Reverses a lot's ghost amount: the exact inverse of `add`.
    /// @dev SPEC 8.1. Called for every unexpired lot a removal consumes and for what an expiry finds left. `active`
    ///      saturates at zero rather than reverting, so a removal never reverts on ghost bookkeeping (X-05); the ghost
    ///      book's consistency is checked by X-07.
    /// @param g The pool's ghost book.
    /// @param tickLower The lot's lower tick.
    /// @param tickUpper The lot's upper tick.
    /// @param x The liquidity removed from the ghost book, in liquidity units.
    function remove(Ghost storage g, int24 tickLower, int24 tickUpper, uint128 x) internal {
        // forge-lint: disable-next-line(unsafe-typecast)
        int128 net = int128(x);
        g.youngNet[tickLower] -= net;
        g.youngNet[tickUpper] += net;
        int24 t = g.pointerTick;
        if (tickLower <= t && t < tickUpper) {
            uint128 a = g.active;
            g.active = a > x ? a - x : 0;
        }
    }

    /// @notice Expires every lot of the pool, oldest first, `n` at most, that has matured.
    /// @dev SPEC 8.1, permissionless. See `expireMatured`.
    /// @param g The pool's ghost book.
    /// @param books Every position's lots, by ledger id.
    /// @param n Most lots to expire.
    /// @param minStay `k`, in blocks.
    /// @return count Lots expired.
    function expire(
        Ghost storage g,
        mapping(bytes32 ledgerId => LotBook book) storage books,
        uint256 n,
        uint256 minStay
    ) external returns (uint256 count) {
        count = expireMatured(g, books, n, minStay);
    }

    /// @notice Expires up to `n` matured lots from the head of the queue.
    /// @dev SPEC 8.1. The queue is in add order and maturity `addBlock + k` never decreases along it, so the loop stops
    ///      at the first lot still young. An expired lot's remaining liquidity leaves the ghost book (nothing, if it was
    ///      removed) and the position's `firstLive` moves past it, so removals treat it as aged remainder. Bounded by
    ///      `n`.
    /// @param g The pool's ghost book.
    /// @param books Every position's lots, by ledger id.
    /// @param n Most lots to expire.
    /// @param minStay `k`, in blocks.
    /// @return count Lots expired.
    function expireMatured(
        Ghost storage g,
        mapping(bytes32 ledgerId => LotBook book) storage books,
        uint256 n,
        uint256 minStay
    ) internal returns (uint256 count) {
        uint256 head = g.head;
        uint256 length = g.tail;
        // Bounded by n.
        while (count < n && head < length) {
            LotRef storage ref = g.queue[head];
            if (uint256(ref.addBlock) + minStay > block.number) break;
            LotBook storage book = books[ref.ledgerId];
            uint128 left = book.lots[ref.lotIndex].liquidity;
            if (left != 0) remove(g, ref.tickLower, ref.tickUpper, left);
            book.firstLive = ref.lotIndex + 1;
            delete g.queue[head];
            unchecked {
                // head < length and count < n, so neither overflows.
                ++head;
                ++count;
            }
        }
        if (count == 0) return 0;
        // head <= tail, a uint40.
        // forge-lint: disable-next-line(unsafe-typecast)
        g.head = uint40(head);
    }

    /// @notice Moves the young pointer toward a tick, applying the `youngNet` of every tick crossed, across at most
    ///         `maxWords` bitmap words and `maxCrossings` initialized ticks.
    /// @dev SPEC 8.3 "Young depth". Moving up from `t0` toward `t1` crosses each initialized tick `t` with
    ///      `t0 < t <= t1`, adding `youngNet[t]`; moving down crosses `t1 < t <= t0`, subtracting it: v4's own convention.
    ///      Each bitmap call either finds an initialized tick, which spends one crossing, or reaches its word's end,
    ///      which spends one word, so several initialized ticks in one word cost one word and the loop runs at most
    ///      `maxWords + maxCrossings + 1` times. A step that reaches `tick` spends nothing, so the pointer lags only
    ///      when the move needs more than `maxWords` words or more than `maxCrossings` crossings. When it stops short, the pointer keeps the tick it reached, with `active`
    ///      exact there, and the caller treats the pointer as lagging. While the young book is empty (the queue is
    ///      current), young liquidity is zero everywhere, so the pointer moves to `tick` with `active = 0` at no cost
    ///      and with no crossings.
    /// @param g The pool's ghost book.
    /// @param manager The v4 PoolManager, for the pool's bitmap.
    /// @param poolId The pool.
    /// @param tickSpacing The pool's tick spacing.
    /// @param tick The tick to move toward: the open's `slot0` tick.
    /// @param maxWords Most bitmap words to move past.
    /// @param maxCrossings Most initialized ticks to cross.
    /// @return reached Whether the pointer is now at `tick`.
    function movePointer(
        Ghost storage g,
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        int24 tick,
        uint256 maxWords,
        uint256 maxCrossings
    ) internal returns (bool reached) {
        if (g.head == g.tail) {
            if (g.pointerTick != tick) g.pointerTick = tick;
            if (g.active != 0) g.active = 0;
            return true;
        }
        int24 cur = g.pointerTick;
        if (cur == tick) return true;
        uint128 active = g.active;
        uint256 words = 0;
        uint256 crossings = 0;
        reached = true;
        bool up = tick > cur;
        // Bounded by maxWords + maxCrossings + 1 bitmap calls: each call either reaches `tick` and stops, or spends one
        // word or one crossing. The budget is checked only when the step would spend it, so a move that needs exactly
        // `maxCrossings` crossings or `maxWords` words still reaches `tick` (SPEC 8.3).
        while (true) {
            (int24 next, bool initialized) =
                BandMeter._nextInitializedTickWithinOneWord(manager, poolId, cur, tickSpacing, !up);
            if (up ? next > tick : next <= tick) break;
            if (initialized ? crossings == maxCrossings : words == maxWords) {
                reached = false;
                break;
            }
            if (initialized) {
                active = _applyNet(active, up ? g.youngNet[next] : -g.youngNet[next]);
                ++crossings;
            } else {
                ++words;
            }
            cur = up ? next : next - 1;
        }
        (g.pointerTick, g.active) = (reached ? tick : cur, active);
    }

    /// @notice Continues a lagging pointer's move toward the pool's current `slot0` tick, across at most `words`
    ///         bitmap words.
    /// @dev SPEC 8.3, permissionless. The pointer's `active` is exact at whatever tick it holds, so moving it toward the
    ///      current tick between opens is consistent; the next open moves it the rest of the way to its own tick. The
    ///      caller pays its own gas, so crossings are not budgeted: a word holds at most 256 ticks, which bounds them.
    /// @param g The pool's ghost book.
    /// @param manager The v4 PoolManager.
    /// @param poolId The pool.
    /// @param tickSpacing The pool's tick spacing.
    /// @param words Most bitmap words to read.
    /// @return reached Whether the pointer reached the current tick.
    // slither-disable-next-line unused-return
    function advancePointer(
        Ghost storage g,
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        uint256 words
    ) external returns (bool reached) {
        (, int24 tick,,) = StateLibrary.getSlot0(manager, poolId);
        reached = movePointer(g, manager, poolId, tickSpacing, tick, words, type(uint256).max);
    }

    /// @notice The ghost book's depth from the open price to a band edge: `Yhat_s`.
    /// @dev SPEC 8.3 "Young depth". The same steps as the meter's walk over the pool's bitmap, starting from the
    ///      pointer's `active`; each step's amount uses the young liquidity active over it with v4's amount formulas
    ///      rounded **down** (SPEC 13, "Young depth `Yhat`"), so `Yhat` never exceeds the young lots' exact band depth
    ///      and stays at most `D`. Bounded by `MAX_WALK_STEPS`: an exact side's meter walk took at most that many of the
    ///      same steps, and a side that did not finish is declined, so its `Yhat` is never read. Zero while the queue
    ///      is empty. Called only after `movePointer` in the same open.
    /// @param g The pool's ghost book.
    /// @param manager The v4 PoolManager, for the pool's bitmap.
    /// @param poolId The pool.
    /// @param tickSpacing The pool's tick spacing.
    /// @param sqrtPriceStartX96 The open price, as sqrtPriceX96.
    /// @param tickStart The open's `slot0` tick.
    /// @param sqrtPriceTargetX96 The band edge, as sqrtPriceX96.
    /// @return yhat The ghost book's band depth, in the side's input currency.
    /// @return complete Whether the walk reached the band edge; when it did not, `yhat` is partial and the caller stores
    ///         `D` instead, never a partial value (SPEC 4.3's rule, applied to the ghost walk).
    function walkYoung(
        Ghost storage g,
        IPoolManager manager,
        PoolId poolId,
        int24 tickSpacing,
        uint160 sqrtPriceStartX96,
        int24 tickStart,
        uint160 sqrtPriceTargetX96
    ) internal view returns (uint256 yhat, bool complete) {
        if (g.head == g.tail || sqrtPriceTargetX96 == sqrtPriceStartX96) {
            return (0, true);
        }
        bool zeroForOne = sqrtPriceTargetX96 < sqrtPriceStartX96;
        uint160 sqrtPriceX96 = sqrtPriceStartX96;
        int24 tick = tickStart;
        uint128 young = g.active;
        // Bounded by MAX_WALK_STEPS.
        for (uint256 steps = 0; sqrtPriceX96 != sqrtPriceTargetX96 && steps < MAX_WALK_STEPS; ++steps) {
            (int24 next, bool initialized) =
                BandMeter._nextInitializedTickWithinOneWord(manager, poolId, tick, tickSpacing, zeroForOne);
            if (next < TickMath.MIN_TICK) next = TickMath.MIN_TICK;
            else if (next > TickMath.MAX_TICK) next = TickMath.MAX_TICK;
            uint160 sqrtPriceNextX96 = TickMath.getSqrtPriceAtTick(next);
            uint160 stepTarget = zeroForOne
                ? (sqrtPriceNextX96 < sqrtPriceTargetX96 ? sqrtPriceTargetX96 : sqrtPriceNextX96)
                : (sqrtPriceNextX96 > sqrtPriceTargetX96 ? sqrtPriceTargetX96 : sqrtPriceNextX96);
            if (young != 0) {
                // Rounds down, per step (SPEC 13, "Young depth `Yhat`").
                yhat += zeroForOne
                    ? SqrtPriceMath.getAmount0Delta(stepTarget, sqrtPriceX96, young, false)
                    : SqrtPriceMath.getAmount1Delta(sqrtPriceX96, stepTarget, young, false);
            }
            sqrtPriceX96 = stepTarget;
            if (sqrtPriceX96 == sqrtPriceNextX96) {
                if (initialized) {
                    int128 net = g.youngNet[next];
                    young = _applyNet(young, zeroForOne ? -net : net);
                }
                tick = zeroForOne ? next - 1 : next;
            }
        }
        complete = sqrtPriceX96 == sqrtPriceTargetX96;
    }

    /// @notice `active + net`, saturating at zero.
    /// @dev The ghost book is a subset of the pool's liquidity, so `net` never takes it below zero on a consistent
    ///      book; saturating keeps an open from reverting on ghost bookkeeping (C-05), and X-07 checks consistency.
    /// @param active Young liquidity, in liquidity units.
    /// @param net A signed change, in liquidity units.
    /// @return The new young liquidity.
    function _applyNet(uint128 active, int128 net) private pure returns (uint128) {
        if (net >= 0) {
            // A non-negative int128 fits uint128.
            // forge-lint: disable-next-line(unsafe-typecast)
            return active + uint128(net);
        }
        // -net is positive and |net| <= 2^127, so it fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 down = uint128(uint256(-int256(net)));
        return active > down ? active - down : 0;
    }
}
