// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {
    Entry,
    GhostState,
    LedgerCursor,
    Lot,
    LotBook,
    LotRef,
    Owed,
    RATE_SCALE,
    Receipt,
    Segment,
    WithheldState
} from "../types/LowtideTypes.sol";
import {BandEdges} from "./BandEdges.sol";
import {BandMeter} from "./BandMeter.sol";
import {GhostBook} from "./GhostBook.sol";
import {Withheld} from "./Withheld.sol";

/// @title PositionLedger
/// @notice A position's earnings from the pool's entries, resolved against its liquidity segments, its lots and its
///         receipt (SPEC 7.1 to 7.3, 8.1, 9).
/// @dev Bookkeeping over storage the hook owns; it never touches the PoolManager. Its `external` functions make this
///      a linked library: the hook `delegatecall`s it against its own storage, which keeps the loops out of the hook's
///      runtime code (EIP-170, ADR-016). `earning` stays internal.
library PositionLedger {
    /// @notice One add, as `recordAdd` records it.
    /// @param ledgerId The position's ledger id.
    /// @param added The liquidity added, in liquidity units.
    /// @param rateBid The block's bid rate, in pips.
    /// @param rateAsk The block's ask rate, in pips.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param sqrtPriceX96 The block's open price, as sqrtPriceX96.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @param halfLife The pool's withheld half-life `H`, in blocks.
    struct AddArgs {
        bytes32 ledgerId;
        uint128 added;
        uint24 rateBid;
        uint24 rateAsk;
        int24 tickLower;
        int24 tickUpper;
        uint160 sqrtPriceX96;
        uint16 bandBps;
        uint32 halfLife;
    }

    /// @notice What one settlement pass did.
    /// @param fromIndex First entry processed.
    /// @param toIndex Entry index the cursor advances to, exclusive.
    /// @param firstSegment Index of the first segment still live after the pass.
    /// @param earned0 Earnings credited, in token0.
    /// @param earned1 Earnings credited, in token1.
    /// @param entriesPresent Entries in which the position had a nonzero contribution (SPEC 9).
    /// @param suppliedBid Bid contributions over entries with `w_bid > 0`, in token0 (SPEC 9).
    /// @param suppliedAsk Ask contributions over entries with `w_ask > 0`, in token1 (SPEC 9).
    struct Page {
        uint256 fromIndex;
        uint256 toIndex;
        uint256 firstSegment;
        uint256 earned0;
        uint256 earned1;
        uint256 entriesPresent;
        uint256 suppliedBid;
        uint256 suppliedAsk;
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

    /// @notice Credits a position with its earnings from up to `maxEntries` entries past its cursor: advances the
    ///         cursor, credits `owed` and the receipt, and deletes the segments the cursor has passed.
    /// @dev SPEC 7.2, 7.3 and 9 through `_walk`; the segment still live for later entries is kept. Each entry is
    ///      processed exactly once and in order, so the result never depends on page size (D-06). `owed` and the
    ///      receipt saturate rather than revert (SPEC 7.3).
    /// @param entries The pool's entries.
    /// @param segments The position's segments.
    /// @param cursor The position's cursor.
    /// @param owed The position's owed amounts.
    /// @param receipt The position's receipt.
    /// @param maxEntries Most entries to process.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @return page What was processed and credited.
    function settle(
        Entry[] storage entries,
        Segment[] storage segments,
        LedgerCursor storage cursor,
        Owed storage owed,
        Receipt storage receipt,
        uint256 maxEntries,
        int24 tickLower,
        int24 tickUpper,
        uint16 bandBps
    ) external returns (Page memory page) {
        uint256 first = cursor.firstSegment;
        page = _walk(entries, segments, cursor.nextEntry, first, maxEntries, tickLower, tickUpper, bandBps);
        if (page.toIndex == page.fromIndex) return page;
        // Bounded by the segments the walk passed.
        for (uint256 i = first; i < page.firstSegment; i++) {
            delete segments[i];
        }
        // Both are indices into arrays that grow at most once per block, so both stay below 2^48 < 2^64.
        // forge-lint: disable-next-line(unsafe-typecast)
        (cursor.nextEntry, cursor.firstSegment) = (uint64(page.toIndex), uint64(page.firstSegment));
        owed.owed0 = _saturatingAdd(owed.owed0, page.earned0);
        owed.owed1 = _saturatingAdd(owed.owed1, page.earned1);
        _addPage(receipt, page);
    }

    /// @notice A position's receipt with up to `maxEntries` unsettled entries applied, without changing anything
    ///         (SPEC 9, `pendingReceipt`).
    /// @param entries The pool's entries.
    /// @param segments The position's segments.
    /// @param cursor The position's cursor.
    /// @param receipt The position's settled receipt.
    /// @param maxEntries Most entries to include.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @return r The receipt with those entries applied.
    function previewReceipt(
        Entry[] storage entries,
        Segment[] storage segments,
        LedgerCursor storage cursor,
        Receipt storage receipt,
        uint256 maxEntries,
        int24 tickLower,
        int24 tickUpper,
        uint16 bandBps
    ) external view returns (Receipt memory r) {
        r = receipt;
        if (cursor.nextEntry >= entries.length) return r;
        _applyPage(
            r,
            _walk(
                entries,
                segments,
                cursor.nextEntry,
                cursor.firstSegment,
                maxEntries,
                tickLower,
                tickUpper,
                bandBps
            )
        );
    }

    /// @notice Records an add: a new lot, or more liquidity in this block's lot, its ghost amount, and the receipt
    ///         fields it moves.
    /// @dev SPEC 8.1 and 9. Adds to one position in one block merge into one lot, which keeps a stable index; a new
    ///      lot enters the pool's FIFO expiry queue once. Every add joins the ghost book at the position's range. While a
    ///      side's rate is positive the added liquidity's contribution at the open price counts toward
    ///      `addedInShortfall` on that side. The add consumes the pool's withheld depth by its contribution on both sides,
    ///      floored at zero (SPEC 5.1, R-08), so depth that left aged and comes back is counted once, in `D`; the lot
    ///      keeps what it consumed so that a young exit gives it back (R-05).
    /// @param book The position's lots.
    /// @param r The position's receipt.
    /// @param ghost The pool's ghost book.
    /// @param withheld The pool's withheld depth.
    /// @param a The add.
    // slither-disable-next-line incorrect-equality
    function recordAdd(
        LotBook storage book,
        Receipt storage r,
        GhostState storage ghost,
        WithheldState storage withheld,
        AddArgs memory a
    ) external {
        Lot[] storage lots = book.lots;
        uint256 n = lots.length;
        // block.number < 2^48 on every chain this hook targets, so it fits uint48 and uint64.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint48 blockNumber = uint48(block.number);
        if (n != 0 && lots[n - 1].addBlock == blockNumber) {
            lots[n - 1].liquidity += a.added;
        } else {
            lots.push(Lot({addBlock: blockNumber, liquidity: a.added, consumedBid: 0, consumedAsk: 0}));
            // One lot per block with an add, far below 2^32 for any position.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint32 index = uint32(n);
            uint40 tail = ghost.tail;
            ghost.queue[tail] = LotRef({
                ledgerId: a.ledgerId,
                lotIndex: index,
                tickLower: a.tickLower,
                tickUpper: a.tickUpper,
                addBlock: blockNumber
            });
            // One queue record per add block per position; 2^40 is beyond any pool's lifetime of adds.
            ghost.tail = tail + 1;
        }
        GhostBook.add(ghost, a.tickLower, a.tickUpper, a.added);
        if (r.firstBlock == 0) r.firstBlock = blockNumber;
        r.lastChangeBlock = blockNumber;
        // Stored W0 of zero decays to zero, so an add with no withheld depth has nothing to consume (SPEC 5.1).
        bool withholding = withheld.bid != 0 || withheld.ask != 0;
        if (!withholding && a.rateBid == 0 && a.rateAsk == 0) return;
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(a.sqrtPriceX96, a.bandBps);
        uint160 sl = TickMath.getSqrtPriceAtTick(a.tickLower);
        uint160 su = TickMath.getSqrtPriceAtTick(a.tickUpper);
        // Each contribution rounds down once (SPEC 13, "Contribution"), so the receipt never overstates what was added
        // and an add never consumes more W than the depth it brings.
        uint256 cBid = BandMeter.contributionAt(a.added, sl, su, a.sqrtPriceX96, eBid);
        uint256 cAsk = BandMeter.contributionAt(a.added, sl, su, a.sqrtPriceX96, eAsk);
        if (withholding) {
            (uint256 uBid, uint256 uAsk) = Withheld.consume(withheld, block.number, a.halfLife, cBid, cAsk);
            // The lot keeps what it consumed, so a young exit gives it back (SPEC 5.1, R-05). Each u is at most the W
            // it lowered, and the adds merged into one lot lower W in turn, so their sum stays below 2^128.
            Lot storage lot = lots[lots.length - 1];
            // forge-lint: disable-next-line(unsafe-typecast)
            if (uBid != 0) lot.consumedBid += uint128(uBid);
            // forge-lint: disable-next-line(unsafe-typecast)
            if (uAsk != 0) lot.consumedAsk += uint128(uAsk);
        }
        if (a.rateBid != 0) r.addedInShortfallBid = _saturatingAdd(r.addedInShortfallBid, cBid);
        if (a.rateAsk != 0) r.addedInShortfallAsk = _saturatingAdd(r.addedInShortfallAsk, cAsk);
    }

    /// @notice Records a position's liquidity after a change as a segment (SPEC 7.2).
    /// @dev A change in the block of the last segment overwrites it; an unchanged liquidity (a fee collection) appends
    ///      nothing. Never settles, so liquidity changes never wait for settlement (D-07).
    /// @param segments The position's segments.
    /// @param liquidity The position's liquidity after the change, read from the PoolManager.
    // slither-disable-next-line incorrect-equality
    function recordSegment(Segment[] storage segments, uint128 liquidity) external {
        uint256 n = segments.length;
        if (n != 0) {
            Segment storage last = segments[n - 1];
            if (last.liquidity == liquidity) return;
            if (last.fromBlock == block.number) {
                last.liquidity = liquidity;
                return;
            }
        }
        // block.number < 2^48 on every chain this hook targets (the bound `_storeOpen` states).
        // forge-lint: disable-next-line(unsafe-typecast)
        segments.push(Segment({fromBlock: uint48(block.number), liquidity: liquidity}));
    }

    /// @notice The settlement loop: earnings and receipt counters from up to `maxEntries` entries, without writes.
    /// @dev SPEC 7.1, 7.2, 9. For an entry at block `q`, the position's liquidity at the open of `q` is its last segment
    ///      with `fromBlock < q`, so liquidity that arrived in `q` earns nothing from `q` (D-03). Bounded by
    ///      `maxEntries` and, inside, by the position's segments.
    /// @param entries The pool's entries.
    /// @param segments The position's segments.
    /// @param nextEntry The position's cursor.
    /// @param firstSegment The position's first live segment.
    /// @param maxEntries Most entries to process.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @return page What the entries credit.
    function _walk(
        Entry[] storage entries,
        Segment[] storage segments,
        uint256 nextEntry,
        uint256 firstSegment,
        uint256 maxEntries,
        int24 tickLower,
        int24 tickUpper,
        uint16 bandBps
    ) private view returns (Page memory page) {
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
            // Bounded by the position's segments: each is passed once.
            while (seg + 1 < count && segments[seg + 1].fromBlock < e.blockNumber) {
                seg++;
            }
            if (seg >= count || segments[seg].fromBlock >= e.blockNumber) continue;
            uint128 liquidity = segments[seg].liquidity;
            if (liquidity == 0) continue;
            (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, bandBps);
            bool present = false;
            if (e.wBid != 0) {
                uint256 c = BandMeter.contributionAt(liquidity, sqrtLower, sqrtUpper, e.sqrtPriceX96, eBid);
                page.earned0 += earning(c, e.wBid);
                page.suppliedBid += c;
                present = present || c != 0;
            }
            if (e.wAsk != 0) {
                uint256 c = BandMeter.contributionAt(liquidity, sqrtLower, sqrtUpper, e.sqrtPriceX96, eAsk);
                page.earned1 += earning(c, e.wAsk);
                page.suppliedAsk += c;
                present = present || c != 0;
            }
            if (present) page.entriesPresent++;
        }
        page.toIndex = end;
        page.firstSegment = seg;
    }

    /// @notice Adds a settlement page's earnings and supply to a receipt (SPEC 9), saturating.
    /// @param r The receipt.
    /// @param page The page.
    function _applyPage(Receipt memory r, Page memory page) private pure {
        uint256 present = uint256(r.entriesPresent) + page.entriesPresent;
        // Saturated at 2^32 - 1, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        r.entriesPresent = uint32(present > type(uint32).max ? type(uint32).max : present);
        r.earned0 = _saturatingAdd(r.earned0, page.earned0);
        r.earned1 = _saturatingAdd(r.earned1, page.earned1);
        r.suppliedBid = _saturatingAdd(r.suppliedBid, page.suppliedBid);
        r.suppliedAsk = _saturatingAdd(r.suppliedAsk, page.suppliedAsk);
    }

    /// @notice Adds a settled page to the stored receipt, touching only the three slots it changes.
    /// @dev SPEC 9, the same saturating sums as `_applyPage`, written in place so the receipt's other four slots are
    ///      never loaded (E-01: every sum only grows).
    /// @param receipt The position's receipt.
    /// @param page The settled page.
    function _addPage(Receipt storage receipt, Page memory page) private {
        uint256 present = uint256(receipt.entriesPresent) + page.entriesPresent;
        // Saturated at 2^32 - 1, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        receipt.entriesPresent = uint32(present > type(uint32).max ? type(uint32).max : present);
        (receipt.earned0, receipt.earned1) =
        (_saturatingAdd(receipt.earned0, page.earned0), _saturatingAdd(receipt.earned1, page.earned1));
        (receipt.suppliedBid, receipt.suppliedAsk) =
        (
            _saturatingAdd(receipt.suppliedBid, page.suppliedBid),
            _saturatingAdd(receipt.suppliedAsk, page.suppliedAsk)
        );
    }

    /// @notice `min(a + b, 2^128 - 1)` as a `uint128`.
    /// @param a A stored sum.
    /// @param b An amount.
    /// @return The saturated sum.
    function _saturatingAdd(uint128 a, uint256 b) internal pure returns (uint128) {
        uint256 sum = uint256(a) + b;
        // Capped at 2^128 - 1 first, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(sum > type(uint128).max ? type(uint128).max : sum);
    }
}
