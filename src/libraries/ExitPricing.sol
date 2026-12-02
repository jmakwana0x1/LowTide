// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../interfaces/ILowtide.sol";
import {
    BPS,
    BlockRecord,
    Entry,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_RAISED_ASK,
    FLAG_RAISED_BID,
    GhostState,
    LedgerCursor,
    Lot,
    LotBook,
    NO_ENTRY,
    OpenState,
    Owed,
    PIPS,
    RING_SIZE,
    Receipt,
    Segment,
    WithheldState,
    YoungPart
} from "../types/LowtideTypes.sol";
import {BandEdges} from "./BandEdges.sol";
import {BandMeter} from "./BandMeter.sol";
import {GhostBook} from "./GhostBook.sol";
import {PositionLedger} from "./PositionLedger.sol";
import {RateCurve} from "./RateCurve.sol";
import {Withheld} from "./Withheld.sol";

/// @title ExitPricing
/// @notice What a removal costs: young liquidity forfeits what it earned (SPEC 8.2) and refunds the discount it
///         created, alone or jointly (SPEC 8.3); aged liquidity credits its band contribution back to `W` (SPEC 8.5).
/// @dev A linked library (ADR-016): `priceExit` runs by `delegatecall` against the hook's own storage, so the whole
///      removal pricing stays out of the hook's runtime code. Events are emitted through `ILowtide`'s qualified names,
///      so they come from the hook's address, and the PoolManager calls are made as the hook. A removal's young parts
///      present at a block's open are priced there as one amount `Y_q` (SPEC 1.1.13), so the ring is scanned once.
library ExitPricing {
    using CurrencyLibrary for Currency;

    /// @notice The fixed inputs of one removal.
    /// @param manager The v4 PoolManager.
    /// @param poolId The pool.
    /// @param positionKey The v4 position key.
    /// @param currency0 The pool's currency0.
    /// @param currency1 The pool's currency1.
    /// @param tickLower The position's lower tick.
    /// @param tickUpper The position's upper tick.
    /// @param removed The liquidity removed.
    /// @param withdrawn0 What the removal withdraws in token0, its principal: the caller's delta less LP fees.
    /// @param withdrawn1 What the removal withdraws in token1, its principal.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @param minStay `k`, in blocks.
    /// @param halfLife `H`, in blocks.
    /// @param thresholdBps The pool's threshold `s0`, in basis points.
    /// @param maxRatePips The pool's `maxRatePips`, in pips.
    /// @param targetBid The bid target `T_bid`, in token0.
    /// @param targetAsk The ask target `T_ask`, in token1.
    struct ExitArgs {
        IPoolManager manager;
        PoolId poolId;
        bytes32 positionKey;
        Currency currency0;
        Currency currency1;
        int24 tickLower;
        int24 tickUpper;
        uint128 removed;
        int128 withdrawn0;
        int128 withdrawn1;
        uint16 bandBps;
        uint16 minStay;
        uint32 halfLife;
        uint16 thresholdBps;
        uint24 maxRatePips;
        uint128 targetBid;
        uint128 targetAsk;
    }

    /// @notice A removal's forfeit, split by whether the entries are already settled.
    /// @param settled0 Forfeit from settled entries, in token0: comes out of `owed`.
    /// @param settled1 Forfeit from settled entries, in token1.
    /// @param unsettled0 Forfeit from unsettled entries, in token0: never credited, once the segments are reduced.
    /// @param unsettled1 Forfeit from unsettled entries, in token1.
    struct Forfeit {
        uint256 settled0;
        uint256 settled1;
        uint256 unsettled0;
        uint256 unsettled1;
    }

    /// @notice The per-block refund owed, in ascending block order, before any currency is chosen.
    /// @param bid Each block's bid refund, in token0.
    /// @param ask Each block's ask refund, in token1.
    /// @param price Each block's open price, as sqrtPriceX96, for conversion.
    /// @param count Blocks recorded.
    struct Owing {
        uint256[] bid;
        uint256[] ask;
        uint160[] price;
        uint256 count;
    }

    /// @notice What the ring pass found for one removal.
    /// @param forfeit The forfeit per side, settled and unsettled.
    /// @param owing The refund owed per block and side.
    /// @param xBid Forfeited bid depth `c(Y_b)` at this block's open, in token0.
    /// @param xAsk Forfeited ask depth, in token1.
    /// @param sqrtLower The position's lower tick as sqrtPriceX96, computed once per removal.
    /// @param sqrtUpper The position's upper tick as sqrtPriceX96.
    struct Pass {
        Forfeit forfeit;
        Owing owing;
        uint256 xBid;
        uint256 xAsk;
        uint160 sqrtLower;
        uint160 sqrtUpper;
    }

    /// @notice What the removal takes from its principal and where it goes.
    /// @param refund0 Refund taken in token0.
    /// @param refund1 Refund taken in token1.
    /// @param left0 Principal left in token0 after the refund.
    /// @param left1 Principal left in token1 after the refund.
    struct Taken {
        uint256 refund0;
        uint256 refund1;
        uint256 left0;
        uint256 left1;
    }

    /// @notice Prices a removal: draws the lots youngest first; the young draw refunds its discount and forfeits what
    ///         it earned, the aged rest credits its contribution back to `W`.
    /// @dev SPEC 8.1 to 8.5. Returns what is taken from the withdrawal's principal (the refund, then any claimed
    ///      forfeit), minted to the hook as claims, which the hook returns as its `afterRemoveLiquidityReturnDelta`.
    ///      Never reverts on account of its own accounting (X-05).
    /// @param a The removal's fixed inputs.
    /// @param book The position's lots.
    /// @param receipt The position's receipt.
    /// @param owed The position's owed amounts.
    /// @param cursor The position's cursor.
    /// @param segments The position's segments.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param open The pool's open state for this block.
    /// @param withheld The pool's withheld depth.
    /// @param ghost The pool's ghost book.
    /// @return take0 Taken from the withdrawal in token0.
    /// @return take1 Taken from the withdrawal in token1.
    function priceExit(
        ExitArgs memory a,
        LotBook storage book,
        Receipt storage receipt,
        Owed storage owed,
        LedgerCursor storage cursor,
        Segment[] storage segments,
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        OpenState storage open,
        WithheldState storage withheld,
        GhostState storage ghost
    ) external returns (uint256 take0, uint256 take1) {
        (YoungPart[] memory parts, uint128 aged, uint256 giveBid, uint256 giveAsk) =
            _consumeLots(book, ghost, a);
        // A young exit gives back the withheld depth its lots' adds consumed, so adds and removals never erase W
        // (SPEC 5.1, R-05).
        if (giveBid != 0 || giveAsk != 0) {
            Withheld.accrue(withheld, block.number, a.halfLife, giveBid, giveAsk);
        }
        // block.number < 2^48 on every chain this hook targets, below 2^64.
        // forge-lint: disable-next-line(unsafe-typecast)
        receipt.lastChangeBlock = uint64(block.number);
        if (parts.length != 0) {
            // Counted even when the forfeit and refund floor to zero, so a consumer sees every young exit (SPEC 9, 10).
            // Saturates rather than reverting, so the counter can never block a removal.
            if (receipt.youngExits != type(uint32).max) receipt.youngExits++;
            (take0, take1) = _priceYoung(a, parts, receipt, owed, cursor, segments, entries, ring, open);
        }
        // After the young part, so the aged part is judged against the rate its own young exit raised (SPEC 8.5).
        if (aged != 0) _withholdAged(a, aged, receipt, open, withheld);
    }

    /// @notice Prices a removal's young parts: segments, the ring pass, the forfeited depth and raised rate, and the
    ///         refund and forfeit collected from the principal.
    /// @dev SPEC 8.2, 8.3 and 5.3.
    /// @param a The removal's fixed inputs.
    /// @param parts The young parts, youngest first.
    /// @param receipt The position's receipt.
    /// @param owed The position's owed amounts.
    /// @param cursor The position's cursor.
    /// @param segments The position's segments.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param open The pool's open state for this block.
    /// @return take0 Taken from the withdrawal in token0.
    /// @return take1 Taken from the withdrawal in token1.
    function _priceYoung(
        ExitArgs memory a,
        YoungPart[] memory parts,
        Receipt storage receipt,
        Owed storage owed,
        LedgerCursor storage cursor,
        Segment[] storage segments,
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        OpenState storage open
    ) private returns (uint256 take0, uint256 take1) {
        uint128 young = _reduceSegments(segments, cursor.firstSegment, parts);
        Pass memory pass = _ringPass(entries, ring, parts, cursor.nextEntry, a);
        if (pass.xBid != 0 || pass.xAsk != 0) {
            open.forfeitedBid = PositionLedger._saturatingAdd(open.forfeitedBid, pass.xBid);
            open.forfeitedAsk = PositionLedger._saturatingAdd(open.forfeitedAsk, pass.xAsk);
            // Later swaps in this block pay rate(P - X) on each side that lost depth (SPEC 5.3, R-03); the bits live
            // in the slot a swap already reads, and the next open clears them.
            uint8 raised = (pass.xBid != 0 ? FLAG_RAISED_BID : 0) | (pass.xAsk != 0 ? FLAG_RAISED_ASK : 0);
            open.flags |= raised;
            // The ring record keeps X too, so a later exit's individual term nets this exit's raise (SPEC 8.3). Young
            // parts exist, so the ring is active and this block's record is in its slot.
            // The ring index of block b is b % RING_SIZE (SPEC 3 step 6); nothing here is randomness.
            // forge-lint: disable-next-line(weak-prng)
            BlockRecord storage rec = ring[block.number % RING_SIZE];
            rec.forfeitedBid = PositionLedger._saturatingAdd(rec.forfeitedBid, pass.xBid);
            rec.forfeitedAsk = PositionLedger._saturatingAdd(rec.forfeitedAsk, pass.xAsk);
        }
        Taken memory t = _takeRefunds(pass.owing, a);
        (take0, take1) = _collect(a, pass.forfeit, t, young, owed, receipt, open);
    }

    /// @notice One pass over the ring records of a removal's young draw: forfeit, forfeited depth and refunds.
    /// @dev SPEC 8.2 and 8.3, per block on the young amount present at the block's open, `Y_q = sum of the parts with
    ///      addBlock < q`, as one amount. For `q < b` with an entry, the forfeit adds `floor(c(Y_q) * w_s / RATE_SCALE)`
    ///      (section 7.1, SPEC 13 "Earnings, forfeits"), settled or unsettled by the cursor. At `q = b`, `c(Y_b)` is the
    ///      forfeited depth. For every `q <= b` whose record holds `q`, each exact side owes
    ///      `max(individual, share)`. Bounded by the oldest part's age, below `k <= RING_SIZE`, so the ring never wraps.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param parts The young parts, youngest first.
    /// @param cursor The position's next unsettled entry.
    /// @param a The removal's fixed inputs.
    /// @return pass What the pass found.
    function _ringPass(
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        YoungPart[] memory parts,
        uint256 cursor,
        ExitArgs memory a
    ) private view returns (Pass memory pass) {
        uint256 oldest = parts[parts.length - 1].addBlock;
        uint256 span = block.number - oldest;
        pass.owing = Owing(new uint256[](span), new uint256[](span), new uint160[](span), 0);
        (pass.sqrtLower, pass.sqrtUpper) =
        (TickMath.getSqrtPriceAtTick(a.tickLower), TickMath.getSqrtPriceAtTick(a.tickUpper));
        uint256 next = parts.length;
        uint128 y = 0;
        // Bounded by the oldest part's age, below k <= RING_SIZE blocks.
        for (uint256 q = oldest + 1; q <= block.number; q++) {
            // Parts are youngest first, so the oldest are at the end; a part joins Y once q passes its add block.
            while (next != 0 && parts[next - 1].addBlock < q) {
                y += parts[next - 1].liquidity;
                next--;
            }
            BlockRecord storage rec = ring[q % RING_SIZE];
            if (rec.blockNumber != q) continue;
            // A block before b with no entry and no volume owes neither forfeit nor refund: every term is zero.
            if (q != block.number && rec.entryIndex == NO_ENTRY && rec.volumeBid == 0 && rec.volumeAsk == 0) {
                continue;
            }
            _priceBlock(entries, rec, q, y, cursor, a, pass);
        }
    }

    /// @notice Prices one ring record for the young amount present at its open.
    /// @param entries The pool's entries.
    /// @param rec The ring record of block `q`.
    /// @param q The block.
    /// @param y The young amount present at `q`'s open, in liquidity units.
    /// @param cursor The position's next unsettled entry.
    /// @param a The removal's fixed inputs.
    /// @param pass The running totals, updated in place.
    // slither-disable-next-line incorrect-equality
    function _priceBlock(
        Entry[] storage entries,
        BlockRecord storage rec,
        uint256 q,
        uint128 y,
        uint256 cursor,
        ExitArgs memory a,
        Pass memory pass
    ) private view {
        uint160 p = rec.sqrtPriceX96;
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, a.bandBps);
        (uint160 sl, uint160 su) = (pass.sqrtLower, pass.sqrtUpper);
        // Contributions round down once (SPEC 13, "Contribution"), so neither a forfeit nor X exceeds what Y supplied.
        uint256 cBid = BandMeter.contributionAt(y, sl, su, p, eBid);
        uint256 cAsk = BandMeter.contributionAt(y, sl, su, p, eAsk);
        if (q == block.number) {
            (pass.xBid, pass.xAsk) = (cBid, cAsk);
        } else if (rec.entryIndex != NO_ENTRY) {
            uint256 index = rec.entryIndex;
            // The entry's price is block q's open price, which the ring record holds too (both written from q's
            // open), so only the two rates are read. Each forfeit rounds down (SPEC 13, "Earnings, forfeits").
            (uint256 wBid, uint256 wAsk) = (entries[index].wBid, entries[index].wAsk);
            uint256 f0 = wBid == 0 ? 0 : PositionLedger.earning(cBid, wBid);
            uint256 f1 = wAsk == 0 ? 0 : PositionLedger.earning(cAsk, wAsk);
            Forfeit memory f = pass.forfeit;
            if (index < cursor) (f.settled0, f.settled1) = (f.settled0 + f0, f.settled1 + f1);
            else (f.unsettled0, f.unsettled1) = (f.unsettled0 + f0, f.unsettled1 + f1);
        }
        Owing memory o = pass.owing;
        uint256 i = o.count++;
        o.price[i] = p;
        // A side with no volume refunds nothing, so its priced, young and rounded-up inputs are never read.
        if (rec.flags & FLAG_EXACT_BID != 0 && rec.volumeBid != 0) {
            o.bid[i] = _refundTerm(
                rec.volumeBid,
                rec.pricedBid,
                rec.youngBid,
                cBid,
                BandMeter.contributionAtUp(y, sl, su, p, eBid),
                rec.feesBid,
                rec.forfeitedBid,
                a.targetBid,
                a
            );
        }
        if (rec.flags & FLAG_EXACT_ASK != 0 && rec.volumeAsk != 0) {
            o.ask[i] = _refundTerm(
                rec.volumeAsk,
                rec.pricedAsk,
                rec.youngAsk,
                cAsk,
                BandMeter.contributionAtUp(y, sl, su, p, eAsk),
                rec.feesAsk,
                rec.forfeitedAsk,
                a.targetAsk,
                a
            );
        }
    }

    /// @notice One block's refund on one side: `max(individual, share)`.
    /// @dev SPEC 8.3 "Per block". `individual = max(0, floor(V * rate_u(max(P - X - c, 0)) / PIPS - F))` and
    ///      `J = max(0, floor(V * rate_u(max(P - Yhat, 0)) / PIPS - F))`, with the counterfactual ramp unfloored and `F`
    ///      the fees actually charged on the side in the block, so the terms are exact however often young exits raised
    ///      the rate; each floored once and never negative (SPEC 13, "Refund, individual term and joint discount `J`").
    ///      `share = ceil(J * cup / Yhat)`, zero when `Yhat = 0` (SPEC 13, "Refund, joint share", up).
    /// @param volume `V_s(q)`, the net input of every swap on the side in block `q` (SPEC 6.3), in its input currency.
    /// @param priced `P_s(q)`, in the same currency.
    /// @param yhat `Yhat_s(q)`, in the same currency.
    /// @param c The young amount's contribution `c`, rounded down, in the same currency.
    /// @param cup The young amount's contribution rounded up, in the same currency.
    /// @param fees `F_s(q)`, the fees charged on the side in block `q`, in the same currency.
    /// @param forfeited `X_s(q)`, the forfeited depth in block `q` when the term is priced, in the same currency.
    /// @param target The side's target `T`, in the same currency.
    /// @param a The removal's fixed inputs, for the pool's curve.
    /// @return The block's refund on this side, in the side's input currency.
    function _refundTerm(
        uint256 volume,
        uint256 priced,
        uint256 yhat,
        uint256 c,
        uint256 cup,
        uint256 fees,
        uint256 forfeited,
        uint256 target,
        ExitArgs memory a
    ) internal pure returns (uint256) {
        if (volume == 0) return 0;
        // The individual counterfactual nets the forfeited depth already in the block, so a later exit is never credited
        // with an earlier exit's raise (SPEC 8.3).
        uint256 absent = forfeited + c;
        uint256 individual = _discount(volume, priced > absent ? priced - absent : 0, fees, target, a);
        if (yhat == 0) return individual;
        uint256 joint = _discount(volume, priced > yhat ? priced - yhat : 0, fees, target, a);
        // Rounds up (SPEC 13, "Refund, joint share"): shares of any split sum to at least J (X-06).
        uint256 share = FullMath.mulDivRoundingUp(joint, cup, yhat);
        return individual > share ? individual : share;
    }

    /// @notice `max(0, floor(V * rate_u(P') / PIPS) - F)`: what takers would have paid at the counterfactual priced depth
    ///         `P'` less what they paid.
    /// @dev SPEC 8.3 with the SPEC 5.3 ramp unfloored: `rate_u(P') = maxRatePips * (den - P' * BPS) / den` when
    ///      `P' * BPS < den = T * (BPS - s0)`, else zero. `F` is an integer, so `floor(x - F) = floor(x) - F`.
    ///      `den < 2^128 * 2^14` and `maxRatePips <= 50,000`, so every product stays far below `2^256`. Floored once
    ///      (SPEC 13, "Refund, individual term and joint discount `J`").
    /// @param volume `V`, in the side's input currency.
    /// @param pPrime The counterfactual priced depth `P'`, in the same currency.
    /// @param fees `F`, the fees charged, in the same currency.
    /// @param target The side's target `T`, in the same currency.
    /// @param a The removal's fixed inputs, for the pool's curve.
    /// @return The discount, in the side's input currency.
    function _discount(uint256 volume, uint256 pPrime, uint256 fees, uint256 target, ExitArgs memory a)
        private
        pure
        returns (uint256)
    {
        uint256 den = target * (BPS - a.thresholdBps);
        uint256 scaled = pPrime * BPS;
        if (scaled >= den) return 0;
        // Rounds down, once (SPEC 13, "Refund, individual term and joint discount `J`").
        uint256 counterfactual = FullMath.mulDiv(volume, uint256(a.maxRatePips) * (den - scaled), den * PIPS);
        return counterfactual > fees ? counterfactual - fees : 0;
    }

    /// @notice Takes the refund from the principal: every block's part in its side's currency first, in ascending
    ///         blocks, then each remainder converted at its block's open price from the other currency.
    /// @dev SPEC 8.3 "Currency". Both sides take their in-currency parts before any conversion; the bid remainder draws
    ///      only on token1 and the ask remainder only on token0, so the conversions never compete. Each conversion is
    ///      capped by what is left (`_convertCapped`), and the rest is waived (X-05).
    /// @param o The refund owed per block.
    /// @param a The removal's fixed inputs.
    /// @return t What was taken, and the principal left.
    // slither-disable-next-line incorrect-equality
    function _takeRefunds(Owing memory o, ExitArgs memory a) private pure returns (Taken memory t) {
        // A positive int128 fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        t.left0 = a.withdrawn0 > 0 ? uint256(uint128(a.withdrawn0)) : 0;
        // forge-lint: disable-next-line(unsafe-typecast)
        t.left1 = a.withdrawn1 > 0 ? uint256(uint128(a.withdrawn1)) : 0;
        // Bounded by o.count <= k blocks.
        for (uint256 i; i < o.count; i++) {
            uint256 b0 = o.bid[i] < t.left0 ? o.bid[i] : t.left0;
            uint256 b1 = o.ask[i] < t.left1 ? o.ask[i] : t.left1;
            (o.bid[i], o.ask[i]) = (o.bid[i] - b0, o.ask[i] - b1);
            (t.left0, t.left1, t.refund0, t.refund1) =
            (t.left0 - b0, t.left1 - b1, t.refund0 + b0, t.refund1 + b1);
        }
        // Bounded as above.
        for (uint256 i; i < o.count; i++) {
            if (o.bid[i] == 0 && o.ask[i] == 0) continue;
            uint256 c1 = _convertCapped(o.bid[i], o.price[i], true, t.left1);
            uint256 c0 = _convertCapped(o.ask[i], o.price[i], false, t.left0);
            (t.left0, t.left1, t.refund0, t.refund1) =
            (t.left0 - c0, t.left1 - c1, t.refund0 + c0, t.refund1 + c1);
        }
    }

    /// @notice Converts an amount owed in one currency into the other at an open price, rounding up twice, and takes at
    ///         most `available` of it.
    /// @dev SPEC 8.3 "Currency": token0 to token1 `ceil(ceil(a * p / 2^96) * p / 2^96)`, token1 to token0
    ///      `ceil(ceil(a * 2^96 / p) * 2^96 / p)`, each step up (SPEC 13, "Refund conversion"), against the remover.
    ///      Equal to `min(convert(a), available)`, computed without overflow: before each step it checks whether the
    ///      result would already exceed `available` and, if so, takes all of it without computing the excess (X-05).
    /// @param amount The amount owed in the source currency.
    /// @param sqrtPriceX96 The open price, as sqrtPriceX96.
    /// @param zeroToOne True to convert token0 into token1.
    /// @param available What is left in the target currency.
    /// @return The amount taken in the target currency.
    // slither-disable-next-line incorrect-equality
    function _convertCapped(uint256 amount, uint160 sqrtPriceX96, bool zeroToOne, uint256 available)
        internal
        pure
        returns (uint256)
    {
        if (amount == 0 || available == 0) return 0;
        uint256 q96 = 1 << 96;
        uint256 x;
        if (zeroToOne) {
            // The first step overflows only when p > 2^96 and amount * p / 2^96 >= 2^256; then x would exceed every
            // available * 2^96 / p + 1 (available < 2^128, p >= 2^32), so the result exceeds available: take it all.
            if (sqrtPriceX96 > q96 && amount > FullMath.mulDiv(type(uint256).max, q96, sqrtPriceX96)) {
                return available;
            }
            // Rounds up (SPEC 13, "Refund conversion").
            x = FullMath.mulDivRoundingUp(amount, sqrtPriceX96, q96);
            // x * p / 2^96 > available whenever x > available * 2^96 / p + 1, so take it all without the second step;
            // otherwise x * p <= available * 2^96 + p and the second step cannot overflow.
            if (x > FullMath.mulDiv(available, q96, sqrtPriceX96) + 1) return available;
            // Rounds up (SPEC 13, "Refund conversion").
            x = FullMath.mulDivRoundingUp(x, sqrtPriceX96, q96);
        } else {
            // The first step overflows only when p < 2^96 and amount * 2^96 / p >= 2^256; then x would exceed every
            // available * p / 2^96 + 1, so the result exceeds available: take it all.
            if (sqrtPriceX96 < q96 && amount > FullMath.mulDiv(type(uint256).max, sqrtPriceX96, q96)) {
                return available;
            }
            // Rounds up (SPEC 13, "Refund conversion").
            x = FullMath.mulDivRoundingUp(amount, q96, sqrtPriceX96);
            // x * 2^96 / p > available whenever x > available * p / 2^96 + 1; otherwise the second step cannot
            // overflow.
            if (x > FullMath.mulDiv(available, sqrtPriceX96, q96) + 1) return available;
            // Rounds up (SPEC 13, "Refund conversion").
            x = FullMath.mulDivRoundingUp(x, q96, sqrtPriceX96);
        }
        return x < available ? x : available;
    }

    /// @notice Settles the forfeit and books the refund: the settled forfeit from `owed`, the claimed rest from what the
    ///         refund left of the principal, and everything collected into this block's surcharge pot.
    /// @dev SPEC 8.2 and 8.3. `owed` never goes negative (X-04). Only what is collected joins `S`, in the currency it
    ///      was collected in, so custody always covers it; the waived rest is never counted. The taken amounts are
    ///      minted to the hook, which the hook's positive return delta credits back.
    /// @param a The removal's fixed inputs.
    /// @param total The forfeit over the young draw.
    /// @param t The refund taken and the principal left.
    /// @param young The young liquidity removed.
    /// @param owed The position's owed amounts.
    /// @param receipt The position's receipt.
    /// @param open The pool's open state for this block.
    /// @return take0 Taken from the withdrawal in token0.
    /// @return take1 Taken from the withdrawal in token1.
    function _collect(
        ExitArgs memory a,
        Forfeit memory total,
        Taken memory t,
        uint128 young,
        Owed storage owed,
        Receipt storage receipt,
        OpenState storage open
    ) private returns (uint256 take0, uint256 take1) {
        uint256 fromOwed0 = total.settled0 < owed.owed0 ? total.settled0 : owed.owed0;
        uint256 fromOwed1 = total.settled1 < owed.owed1 ? total.settled1 : owed.owed1;
        // fromOwed is at most owed, so the subtraction cannot underflow (X-04), and owed fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        (owed.owed0, owed.owed1) = (owed.owed0 - uint128(fromOwed0), owed.owed1 - uint128(fromOwed1));
        (uint256 f0, uint256 f1) = _takeShortfall(
            total.settled0 - fromOwed0, total.settled1 - fromOwed1, t.left0, t.left1, open.sqrtPriceX96
        );
        uint256 pot0 = fromOwed0 + total.unsettled0 + f0;
        uint256 pot1 = fromOwed1 + total.unsettled1 + f1;
        (take0, take1) = (t.refund0 + f0, t.refund1 + f1);
        if (pot0 != 0 || pot1 != 0 || take0 != 0 || take1 != 0) {
            open.surchargeBid = PositionLedger._saturatingAdd(open.surchargeBid, pot0 + t.refund0);
            open.surchargeAsk = PositionLedger._saturatingAdd(open.surchargeAsk, pot1 + t.refund1);
            receipt.forfeited0 = PositionLedger._saturatingAdd(receipt.forfeited0, pot0);
            receipt.forfeited1 = PositionLedger._saturatingAdd(receipt.forfeited1, pot1);
            receipt.refunded0 = PositionLedger._saturatingAdd(receipt.refunded0, t.refund0);
            receipt.refunded1 = PositionLedger._saturatingAdd(receipt.refunded1, t.refund1);
        }
        // External calls, made as the hook: the PoolManager mints the taken amounts to the hook, which the positive
        // delta the hook returns credits back, so the hook ends the removal with no open delta.
        if (take0 != 0) a.manager.mint(address(this), a.currency0.toId(), take0);
        if (take1 != 0) a.manager.mint(address(this), a.currency1.toId(), take1);
        // The only external calls before this event are the PoolManager's ERC-6909 mints, which have no receiver
        // callback, so nothing can reenter before it.
        // forge-lint: disable-next-line(reentrancy-events)
        emit ILowtide.ExitPriced(a.poolId, a.positionKey, young, t.refund0, t.refund1, pot0, pot1);
    }

    /// @notice Credits an aged removal's band contribution to withheld depth, and to the receipt during a shortfall.
    /// @dev SPEC 5.1 and 8.5: both sides' contributions at the block's open price join `W`, so the removal alone never
    ///      switches the surcharge on (R-04). A side whose rate in force is positive (`_inShortfall`) records them as
    ///      `withdrawnInShortfall` (E-03).
    /// @param a The removal's fixed inputs.
    /// @param aged The aged liquidity removed.
    /// @param receipt The position's receipt.
    /// @param open The pool's open state for this block.
    /// @param withheld The pool's withheld depth.
    function _withholdAged(
        ExitArgs memory a,
        uint128 aged,
        Receipt storage receipt,
        OpenState storage open,
        WithheldState storage withheld
    ) private {
        uint160 p = open.sqrtPriceX96;
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, a.bandBps);
        uint160 sl = TickMath.getSqrtPriceAtTick(a.tickLower);
        uint160 su = TickMath.getSqrtPriceAtTick(a.tickUpper);
        // Contributions round down once (SPEC 13, "Contribution").
        uint256 cBid = BandMeter.contributionAt(aged, sl, su, p, eBid);
        uint256 cAsk = BandMeter.contributionAt(aged, sl, su, p, eAsk);
        Withheld.accrue(withheld, block.number, a.halfLife, cBid, cAsk);
        if (_inShortfall(open, true, a)) {
            receipt.withdrawnInShortfallBid =
                PositionLedger._saturatingAdd(receipt.withdrawnInShortfallBid, cBid);
        }
        if (_inShortfall(open, false, a)) {
            receipt.withdrawnInShortfallAsk =
                PositionLedger._saturatingAdd(receipt.withdrawnInShortfallAsk, cAsk);
        }
        // No external call precedes this event in the removal's pricing; the lint sees the delegatecall's caller.
        // forge-lint: disable-next-line(reentrancy-events)
        emit ILowtide.Withheld(a.poolId, a.positionKey, cBid, cAsk);
    }

    /// @notice Whether a side's rate in force is positive: the open's rate, raised by the block's young exits so far.
    /// @dev SPEC 8.5 and 5.3. The raised rate is never below the open's, so a positive open rate settles it; otherwise
    ///      the side is short now only if a young exit set its raised bit on an exact side and `rate(max(P - X, 0))` is
    ///      positive, floored as SPEC 13 "Rate" rounds. Called after this removal's young part added its forfeited depth,
    ///      so the aged part is judged against the rate its own young exit raised (SPEC 8.5).
    /// @param open The pool's open state for this block.
    /// @param bid True for the bid side.
    /// @param a The removal's fixed inputs, for the pool's curve.
    /// @return Whether the side's rate in force is positive.
    function _inShortfall(OpenState storage open, bool bid, ExitArgs memory a) private view returns (bool) {
        uint8 flags = open.flags;
        if (bid) {
            if (open.rateBid != 0) return true;
            if (flags & FLAG_RAISED_BID == 0 || flags & FLAG_EXACT_BID == 0) return false;
            (uint256 p, uint256 x) = (open.pricedBid, open.forfeitedBid);
            return RateCurve.rate(p > x ? p - x : 0, a.targetBid, a.thresholdBps, a.maxRatePips) != 0;
        }
        if (open.rateAsk != 0) return true;
        if (flags & FLAG_RAISED_ASK == 0 || flags & FLAG_EXACT_ASK == 0) return false;
        (uint256 pa, uint256 xa) = (open.pricedAsk, open.forfeitedAsk);
        return RateCurve.rate(pa > xa ? pa - xa : 0, a.targetAsk, a.thresholdBps, a.maxRatePips) != 0;
    }

    /// @notice Takes an already-claimed forfeit from what the refund left of the principal: in its own currency first,
    ///         then the remainder converted at the open price from the other currency, the rest waived.
    /// @dev SPEC 8.2 with the 8.3 currency rules: the token0 remainder draws only on token1 and the token1 remainder only
    ///      on token0, each after both in-currency parts, so the conversions never compete. Never more than is left in
    ///      a currency, and the conversion never overflows (`_convertCapped`), so a removal never reverts (X-05).
    /// @param short0 Claimed forfeit owed in token0.
    /// @param short1 Claimed forfeit owed in token1.
    /// @param w0 Principal left in token0.
    /// @param w1 Principal left in token1.
    /// @param sqrtPriceX96 The block's open price, as sqrtPriceX96.
    /// @return take0 Taken in token0.
    /// @return take1 Taken in token1.
    // slither-disable-next-line incorrect-equality
    function _takeShortfall(uint256 short0, uint256 short1, uint256 w0, uint256 w1, uint160 sqrtPriceX96)
        private
        pure
        returns (uint256 take0, uint256 take1)
    {
        if (short0 == 0 && short1 == 0) return (0, 0);
        take0 = short0 < w0 ? short0 : w0;
        take1 = short1 < w1 ? short1 : w1;
        uint256 c1 = _convertCapped(short0 - take0, sqrtPriceX96, true, w1 - take1);
        uint256 c0 = _convertCapped(short1 - take1, sqrtPriceX96, false, w0 - take0);
        (take0, take1) = (take0 + c0, take1 + c1);
    }

    /// @notice Draws `amount` from a position's unexpired lots, youngest first, reversing each draw's ghost amount, and
    ///         returns the young parts and the aged rest.
    /// @dev SPEC 8.1. Lots are consumed from the end backward down to `firstLive`: young lots give young parts, matured
    ///      but unexpired lots give aged liquidity, and every draw from an unexpired lot leaves the ghost book. What they
    ///      do not cover comes from expired lots, already out of the ghost book, as aged liquidity. Each young part gives
    ///      back its share of what its lot's adds consumed from `W` (SPEC 5.1, `_giveBack`). Bounded by the
    ///      unexpired lots; the young ones, at most `minStay`, are the only ones that fill the buffer.
    /// @param book The position's lots.
    /// @param ghost The pool's ghost book.
    /// @param a The removal's fixed inputs.
    /// @return parts The young parts, youngest first.
    /// @return aged The liquidity removed from aged liquidity.
    /// @return giveBid Bid withheld depth the young parts give back (SPEC 5.1), in token0.
    /// @return giveAsk Ask withheld depth the young parts give back (SPEC 5.1), in token1.
    function _consumeLots(LotBook storage book, GhostState storage ghost, ExitArgs memory a)
        private
        returns (YoungPart[] memory parts, uint128 aged, uint256 giveBid, uint256 giveAsk)
    {
        Lot[] storage lots = book.lots;
        uint256 n = lots.length;
        uint256 live = book.firstLive;
        uint256 cap = n - live < a.minStay ? n - live : a.minStay;
        YoungPart[] memory buffer = new YoungPart[](cap);
        uint256 count = 0;
        uint128 left = a.removed;
        // Bounded by the position's unexpired lots, from the newest down to firstLive: at most minStay young ones (one
        // per block) plus the matured ones the pool's queue has not yet expired, a backlog each open drains by
        // EXPIRY_PER_OPEN and anyone can clear with `expire`.
        for (uint256 i = n; i > live && left != 0; i--) {
            Lot storage lot = lots[i - 1];
            uint128 held = lot.liquidity;
            uint128 take = held < left ? held : left;
            if (take == 0) continue;
            if (block.number - lot.addBlock < a.minStay) {
                buffer[count++] = YoungPart(lot.addBlock, take);
                (uint256 gBid, uint256 gAsk) = _giveBack(lot, take, held, a.halfLife);
                (giveBid, giveAsk) = (giveBid + gBid, giveAsk + gAsk);
            } else {
                aged += take;
            }
            lot.liquidity = held - take;
            left -= take;
        }
        // Every unexpired lot drawn leaves the ghost book. All of a position's lots share its range, and the ghost
        // update is linear in the amount, so one reversal of the total equals one per lot.
        if (a.removed != left) GhostBook.remove(ghost, a.tickLower, a.tickUpper, a.removed - left);
        aged += left;
        parts = new YoungPart[](count);
        // Bounded by count <= minStay.
        for (uint256 i; i < count; i++) {
            parts[i] = buffer[i];
        }
    }

    /// @notice A young part's share of the withheld depth its lot's adds consumed, decayed from the add block, and the
    ///         lot's record of it reduced by the undecayed share.
    /// @dev SPEC 5.1: `decay(floor(u * take / held), b - addBlock)` per side. The share rounds down and the decay rounds
    ///      down (SPEC 13, "`W` consumed by an add, given back by a young exit"), so a young exit never gives back more
    ///      than its add consumed. Each given-back amount is at most the lot's `u`, below `2^128`, so the caller's sums
    ///      over at most `minStay` parts cannot overflow.
    /// @param lot The lot drawn from.
    /// @param take The liquidity drawn, in liquidity units.
    /// @param held The lot's liquidity before the draw, in liquidity units; at least `take`, nonzero.
    /// @param halfLife Half-life `H`, in blocks.
    /// @return gBid Bid withheld depth given back, in token0.
    /// @return gAsk Ask withheld depth given back, in token1.
    function _giveBack(Lot storage lot, uint128 take, uint128 held, uint256 halfLife)
        private
        returns (uint256 gBid, uint256 gAsk)
    {
        uint128 uBid = lot.consumedBid;
        uint128 uAsk = lot.consumedAsk;
        if (uBid == 0 && uAsk == 0) return (0, 0);
        // Rounds down (SPEC 13, "W consumed by an add, given back by a young exit"). share <= u because take <= held.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 shareBid = uint128(FullMath.mulDiv(uBid, take, held));
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 shareAsk = uint128(FullMath.mulDiv(uAsk, take, held));
        (lot.consumedBid, lot.consumedAsk) = (uBid - shareBid, uAsk - shareAsk);
        uint256 elapsed = block.number - lot.addBlock;
        // Rounds down (SPEC 13, "Decay of W").
        gBid = Withheld.decay(shareBid, elapsed, halfLife);
        gAsk = Withheld.decay(shareAsk, elapsed, halfLife);
    }

    /// @notice Removes a removal's young parts from the live segments: each part from every segment with
    ///         `fromBlock >= addBlock` (SPEC 8.2).
    /// @dev So entries not yet settled never credit them, and they are excluded from the removal block's own entry.
    ///      Deleted segments cover only settled entries, whose part of the forfeit comes out of `owed`. One backward pass:
    ///      a segment from block `f` loses the sum of the parts added at or before `f`, which is the young total less the
    ///      parts added after `f`; parts are youngest first, so that suffix grows as the walk moves back. The walk stops
    ///      once `f` is older than every part. Bounded by the segments since the oldest part's add, fewer than `minStay`.
    /// @param segments The position's segments.
    /// @param firstSegment The position's first live segment.
    /// @param parts The young parts, youngest first.
    /// @return young The young liquidity removed.
    function _reduceSegments(Segment[] storage segments, uint256 firstSegment, YoungPart[] memory parts)
        private
        returns (uint128 young)
    {
        // Bounded by the young parts: at most minStay of them.
        for (uint256 i; i < parts.length; i++) {
            young += parts[i].liquidity;
        }
        uint128 later = 0;
        uint256 next = 0;
        // Bounded as stated above: one segment per block since the oldest part's add.
        for (uint256 i = segments.length; i > firstSegment; i--) {
            Segment storage s = segments[i - 1];
            uint256 f = s.fromBlock;
            while (next < parts.length && parts[next].addBlock > f) {
                later += parts[next].liquidity;
                next++;
            }
            if (next == parts.length && later == young) break;
            uint128 amount = young - later;
            s.liquidity = s.liquidity > amount ? s.liquidity - amount : 0;
        }
    }
}
