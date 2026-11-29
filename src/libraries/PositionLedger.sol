// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {Entry, RATE_SCALE, Segment} from "../types/LowtideTypes.sol";
import {BandEdges} from "./BandEdges.sol";
import {BandMeter} from "./BandMeter.sol";

/// @title PositionLedger
/// @notice A position's earnings from the pool's entries, resolved against its liquidity segments (SPEC 7.1 to 7.3).
/// @dev Pure bookkeeping over storage the hook owns; it never touches the PoolManager. `settle` is `external`, so this is
///      a linked library: the hook `delegatecall`s it against its own storage, which keeps the per-entry loop, band
///      edges and closed forms out of the hook's runtime code (EIP-170, ADR-016). `earning` stays internal.
library PositionLedger {
    /// @notice What one call to `settle` did.
    /// @param fromIndex First entry processed.
    /// @param toIndex Entry index the cursor advances to, exclusive.
    /// @param firstSegment Index of the first segment still live after the call.
    /// @param earned0 Earnings credited, in token0.
    /// @param earned1 Earnings credited, in token1.
    struct Page {
        uint256 fromIndex;
        uint256 toIndex;
        uint256 firstSegment;
        uint256 earned0;
        uint256 earned1;
    }

    /// @notice A position's earning from one side of one entry: `floor(c * w / RATE_SCALE)`.
    /// @dev SPEC 7.1. Rounds down (SPEC 13, "Earnings, forfeits"), the same formula forfeits use, so a forfeit equals
    ///      the earning it reverses. `FullMath.mulDiv` because `c * w` can exceed `2^256` (`w` up to `2^224`).
    /// @param contribution `c(L_q, range, q, s)`, in the side's input currency.
    /// @param w The entry rate, scaled by `RATE_SCALE`.
    /// @return The earning, in the side's input currency.
    function earning(uint256 contribution, uint256 w) internal pure returns (uint256) {
        // Rounds down (SPEC 13, "Earnings, forfeits").
        return FullMath.mulDiv(contribution, w, RATE_SCALE);
    }

    /// @notice Credits a position with its earnings from up to `maxEntries` entries from `nextEntry`.
    /// @dev SPEC 7.2 and 7.3. For an entry at block `q`, the position's liquidity at the open of `q` is its last segment
    ///      with `fromBlock < q`, so liquidity that arrived in `q` earns nothing from `q` (D-03). Segments the cursor has
    ///      passed are deleted; the one still live for later entries is kept. Each entry is processed exactly once and
    ///      in order, so the result never depends on page size (D-06). The loop is bounded by `maxEntries` and the
    ///      inner one by the position's segments.
    /// @param entries The pool's entries.
    /// @param segments The position's segments.
    /// @param nextEntry The position's cursor.
    /// @param firstSegment The position's first live segment.
    /// @param maxEntries Most entries to process.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @return page What was processed and credited.
    function settle(
        Entry[] storage entries,
        Segment[] storage segments,
        uint256 nextEntry,
        uint256 firstSegment,
        uint256 maxEntries,
        int24 tickLower,
        int24 tickUpper,
        uint16 bandBps
    ) external returns (Page memory page) {
        page.fromIndex = nextEntry;
        uint256 end = entries.length;
        if (maxEntries < end - nextEntry) end = nextEntry + maxEntries;
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(tickUpper);
        uint256 seg = firstSegment;
        uint256 count = segments.length;
        for (uint256 i = nextEntry; i < end; i++) {
            // One copy of the entry's three slots, every field of which the iteration reads.
            Entry memory e = entries[i];
            uint48 q = e.blockNumber;
            // Bounded by the position's segments: each is passed once.
            while (seg + 1 < count && segments[seg + 1].fromBlock < q) {
                delete segments[seg];
                seg++;
            }
            if (seg >= count || segments[seg].fromBlock >= q) continue;
            uint128 liquidity = segments[seg].liquidity;
            if (liquidity == 0) continue;
            (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, bandBps);
            if (e.wBid != 0) {
                uint256 c = BandMeter.contributionAt(liquidity, sqrtLower, sqrtUpper, e.sqrtPriceX96, eBid);
                page.earned0 += earning(c, e.wBid);
            }
            if (e.wAsk != 0) {
                uint256 c = BandMeter.contributionAt(liquidity, sqrtLower, sqrtUpper, e.sqrtPriceX96, eAsk);
                page.earned1 += earning(c, e.wAsk);
            }
        }
        page.toIndex = end;
        page.firstSegment = seg;
    }
}
