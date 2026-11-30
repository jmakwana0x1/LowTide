// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../interfaces/ILowtide.sol";
import {
    BlockRecord,
    Entry,
    LedgerCursor,
    Lot,
    NO_ENTRY,
    OpenState,
    Owed,
    RING_SIZE,
    Receipt,
    Segment,
    WithheldState,
    YoungPart
} from "../types/LowtideTypes.sol";
import {BandEdges} from "./BandEdges.sol";
import {BandMeter} from "./BandMeter.sol";
import {PositionLedger} from "./PositionLedger.sol";
import {Withheld} from "./Withheld.sol";

/// @title ExitPricing
/// @notice What a removal costs: young liquidity forfeits what it earned (SPEC 8.2) and, from step 5b, refunds the
///         discount it created (SPEC 8.3); aged liquidity credits its band contribution back to `W` (SPEC 8.5).
/// @dev A linked library (ADR-016): `priceExit` runs by `delegatecall` against the hook's own storage, so the whole
///      removal pricing stays out of the hook's runtime code. Events are emitted through `ILowtide`'s qualified names,
///      so they come from the hook's address, and the PoolManager calls are made as the hook.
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
    }

    /// @notice A young amount's forfeit, split by whether the entries are already settled.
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

    /// @notice Prices a removal: draws the youngest lots first; the young part forfeits what it earned, the aged part
    ///         credits its contribution back to `W`.
    /// @dev SPEC 8.1, 8.2, 8.5. Returns what is taken from the withdrawal (an already-claimed forfeit), minted to the
    ///      hook as claims, which the hook returns as its `afterRemoveLiquidityReturnDelta`. Never reverts on account of
    ///      its own accounting (X-05).
    /// @param a The removal's fixed inputs.
    /// @param lots The position's lots.
    /// @param receipt The position's receipt.
    /// @param owed The position's owed amounts.
    /// @param cursor The position's cursor.
    /// @param segments The position's segments.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param open The pool's open state for this block.
    /// @param withheld The pool's withheld depth.
    /// @return take0 Taken from the withdrawal in token0.
    /// @return take1 Taken from the withdrawal in token1.
    function priceExit(
        ExitArgs memory a,
        Lot[] storage lots,
        Receipt storage receipt,
        Owed storage owed,
        LedgerCursor storage cursor,
        Segment[] storage segments,
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        OpenState storage open,
        WithheldState storage withheld
    ) external returns (uint256 take0, uint256 take1) {
        (YoungPart[] memory parts, uint128 aged) = _consumeLots(lots, a.removed, block.number, a.minStay);
        // block.number < 2^48 on every chain this hook targets, below 2^64.
        // forge-lint: disable-next-line(unsafe-typecast)
        receipt.lastChangeBlock = uint64(block.number);
        if (aged != 0) _withholdAged(a, aged, receipt, open, withheld);
        if (parts.length == 0) return (0, 0);
        (Forfeit memory total, uint128 young) = _forfeitParts(entries, ring, segments, cursor, parts, a);
        _forfeitDepth(a, parts, open);
        (take0, take1) = _collect(a, total, young, owed, receipt, open);
    }

    /// @notice Removes the young parts present at this block's open from its entry denominator.
    /// @dev SPEC 8.2 and 3 step 1: a part with `addBlock < b` was present at `b`'s open, so its contribution
    ///      `c(x, range, b, s)` at `p_b` joins `X_s(b)`, and block `b`'s entry rate divides `S_s(b)` by `D_s(b) - X_s(b)`.
    ///      Its own share of `S_s(b)` is then paid to the rest rather than stranded (D-01). A part added in this block
    ///      was not present at the open and contributes nothing. Each contribution rounds down (SPEC 13,
    ///      "Contribution"), and the position's remaining credit `c(L - x)` plus `c(x)` never exceeds `c(L)`, so the
    ///      credited contributions still sum to at most `D - X` (SPEC 7.5).
    /// @param a The removal's fixed inputs.
    /// @param parts The young parts, youngest first.
    /// @param open The pool's open state for this block.
    function _forfeitDepth(ExitArgs memory a, YoungPart[] memory parts, OpenState storage open) private {
        uint160 p = open.sqrtPriceX96;
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, a.bandBps);
        uint160 sl = TickMath.getSqrtPriceAtTick(a.tickLower);
        uint160 su = TickMath.getSqrtPriceAtTick(a.tickUpper);
        uint256 xBid;
        uint256 xAsk;
        // Bounded by the young lots: at most minStay of them. Each contribution rounds down once (SPEC 13,
        // "Contribution"), as SPEC 8.2 sums them, so X never exceeds what the parts supplied.
        for (uint256 i; i < parts.length; i++) {
            if (parts[i].addBlock >= block.number) continue;
            xBid += BandMeter.contributionAt(parts[i].liquidity, sl, su, p, eBid);
            xAsk += BandMeter.contributionAt(parts[i].liquidity, sl, su, p, eAsk);
        }
        if (xBid == 0 && xAsk == 0) return;
        open.forfeitedBid = PositionLedger._saturatingAdd(open.forfeitedBid, xBid);
        open.forfeitedAsk = PositionLedger._saturatingAdd(open.forfeitedAsk, xAsk);
    }

    /// @notice Sums the forfeits of a removal's young parts and removes each part from the live segments.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param segments The position's segments.
    /// @param cursor The position's cursor.
    /// @param parts The young parts, youngest first.
    /// @param a The removal's fixed inputs.
    /// @return total The forfeit over every part.
    /// @return young The young liquidity removed.
    function _forfeitParts(
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        Segment[] storage segments,
        LedgerCursor storage cursor,
        YoungPart[] memory parts,
        ExitArgs memory a
    ) private returns (Forfeit memory total, uint128 young) {
        uint256 next = cursor.nextEntry;
        uint256 first = cursor.firstSegment;
        // Bounded by the young lots: at most minStay of them.
        for (uint256 i; i < parts.length; i++) {
            Forfeit memory f = _forfeitOf(entries, ring, parts[i], next, a);
            total.settled0 += f.settled0;
            total.settled1 += f.settled1;
            total.unsettled0 += f.unsettled0;
            total.unsettled1 += f.unsettled1;
            _reduceSegments(segments, first, parts[i].addBlock, parts[i].liquidity);
            young += parts[i].liquidity;
        }
    }

    /// @notice Converts an amount of one currency into the other at an open price, rounding up twice (SPEC 8.3).
    /// @dev token0 to token1: `ceil(ceil(a * p / 2^96) * p / 2^96)`; token1 to token0:
    ///      `ceil(ceil(a * 2^96 / p) * 2^96 / p)`. Rounds up at each step (SPEC 13, "Refund conversion"), against the
    ///      remover. `FullMath.mulDivRoundingUp` because a product with `p` can exceed 256 bits.
    /// @param amount The amount owed in the source currency.
    /// @param sqrtPriceX96 The open price, as sqrtPriceX96.
    /// @param zeroToOne True to convert token0 into token1.
    /// @return The amount in the other currency.
    function convertUp(uint256 amount, uint160 sqrtPriceX96, bool zeroToOne) internal pure returns (uint256) {
        uint256 q96 = 1 << 96;
        if (zeroToOne) {
            // Rounds up (SPEC 13, "Refund conversion"), both steps.
            uint256 t = FullMath.mulDivRoundingUp(amount, sqrtPriceX96, q96);
            return FullMath.mulDivRoundingUp(t, sqrtPriceX96, q96);
        }
        // Rounds up (SPEC 13, "Refund conversion"), both steps.
        uint256 u = FullMath.mulDivRoundingUp(amount, q96, sqrtPriceX96);
        return FullMath.mulDivRoundingUp(u, q96, sqrtPriceX96);
    }

    /// @notice Settles the forfeit: the settled part from `owed`, the claimed rest from the withdrawal, all of it
    ///         collected into this block's surcharge pot.
    /// @dev SPEC 8.2. `owed` never goes negative (X-04). Only what is collected joins `S`, so custody always covers it;
    ///      the waived rest is never counted.
    /// @param a The removal's fixed inputs.
    /// @param total The forfeit over every young part.
    /// @param young The young liquidity removed.
    /// @param owed The position's owed amounts.
    /// @param receipt The position's receipt.
    /// @param open The pool's open state for this block.
    /// @return take0 Taken from the withdrawal in token0.
    /// @return take1 Taken from the withdrawal in token1.
    function _collect(
        ExitArgs memory a,
        Forfeit memory total,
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
        (take0, take1) =
            _takeShortfall(total.settled0 - fromOwed0, total.settled1 - fromOwed1, a, open.sqrtPriceX96);
        uint256 pot0 = fromOwed0 + total.unsettled0 + take0;
        uint256 pot1 = fromOwed1 + total.unsettled1 + take1;
        if (pot0 != 0 || pot1 != 0) {
            open.surchargeBid = PositionLedger._saturatingAdd(open.surchargeBid, pot0);
            open.surchargeAsk = PositionLedger._saturatingAdd(open.surchargeAsk, pot1);
            receipt.forfeited0 = PositionLedger._saturatingAdd(receipt.forfeited0, pot0);
            receipt.forfeited1 = PositionLedger._saturatingAdd(receipt.forfeited1, pot1);
        }
        // External calls, made as the hook: the PoolManager mints the taken amounts to the hook, which the positive
        // delta the hook returns credits back, so the hook ends the removal with no open delta.
        if (take0 != 0) a.manager.mint(address(this), a.currency0.toId(), take0);
        if (take1 != 0) a.manager.mint(address(this), a.currency1.toId(), take1);
        emit ILowtide.ExitPriced(a.poolId, a.positionKey, young, 0, 0, pot0, pot1);
    }

    /// @notice Credits an aged removal's band contribution to withheld depth, and to the receipt during a shortfall.
    /// @dev SPEC 5.1 and 8.5: both sides' contributions at the block's open price join `W`, so the removal alone never
    ///      switches the surcharge on (R-04). A side whose rate is positive records them as `withdrawnInShortfall`
    ///      (E-03).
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
        (uint256 cBid, uint256 cAsk) = _contributions(
            aged, a.tickLower, a.tickUpper, open.sqrtPriceX96, a.bandBps
        );
        Withheld.accrue(withheld, block.number, a.halfLife, cBid, cAsk);
        if (open.rateBid != 0) {
            receipt.withdrawnInShortfallBid =
                PositionLedger._saturatingAdd(receipt.withdrawnInShortfallBid, cBid);
        }
        if (open.rateAsk != 0) {
            receipt.withdrawnInShortfallAsk =
                PositionLedger._saturatingAdd(receipt.withdrawnInShortfallAsk, cAsk);
        }
        emit ILowtide.Withheld(a.poolId, a.positionKey, cBid, cAsk);
    }

    /// @notice The forfeit of one young part, split by whether its entries are settled.
    /// @dev SPEC 8.2: for each side, `F_s = sum over entries e with addBlock < block(e) < block.number of
    ///      floor(c(x, range, block(e), s) * w_s(e) / RATE_SCALE)`, the section 7.1 formula on the same entries
    ///      (`PositionLedger.earning`, rounding down per SPEC 13 "Earnings, forfeits"). The entries are found through the
    ///      entry index each ring record stores; a slot that does not hold block `q` means no open happened in `q`. The
    ///      lot is young, so `block.number - addBlock < k <= RING_SIZE` and the scan never wraps the ring.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param part The young part.
    /// @param cursor The position's settlement cursor.
    /// @param a The removal's fixed inputs.
    /// @return f The forfeit per side, settled and unsettled.
    function _forfeitOf(
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        YoungPart memory part,
        uint256 cursor,
        ExitArgs memory a
    ) private view returns (Forfeit memory f) {
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(a.tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(a.tickUpper);
        // Bounded by the lot's age, below k <= RING_SIZE blocks.
        for (uint256 q = uint256(part.addBlock) + 1; q < block.number; q++) {
            BlockRecord storage rec = ring[q % RING_SIZE];
            if (rec.blockNumber != q || rec.entryIndex == NO_ENTRY) continue;
            uint256 index = rec.entryIndex;
            // The entry's price is block q's open price, which the ring record holds too (both written from q's
            // open), so only the two rates are read from the entry.
            uint160 p = rec.sqrtPriceX96;
            (uint256 wBid, uint256 wAsk) = (entries[index].wBid, entries[index].wAsk);
            (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, a.bandBps);
            uint256 f0;
            uint256 f1;
            // Contributions round down once (SPEC 13, "Contribution") and each forfeit rounds down (SPEC 13, "Earnings,
            // forfeits"), the section 7.1 formula, so a forfeit is never more than the part earned.
            if (wBid != 0) {
                f0 = PositionLedger.earning(
                    BandMeter.contributionAt(part.liquidity, sqrtLower, sqrtUpper, p, eBid), wBid
                );
            }
            if (wAsk != 0) {
                f1 = PositionLedger.earning(
                    BandMeter.contributionAt(part.liquidity, sqrtLower, sqrtUpper, p, eAsk), wAsk
                );
            }
            if (index < cursor) (f.settled0, f.settled1) = (f.settled0 + f0, f.settled1 + f1);
            else (f.unsettled0, f.unsettled1) = (f.unsettled0 + f0, f.unsettled1 + f1);
        }
    }

    /// @notice Takes an already-claimed forfeit from the withdrawal: in its own currency first, then the remainder
    ///         converted at the open price from the other currency, the rest waived.
    /// @dev SPEC 8.2 with the 8.3 currency rules: the token0 remainder draws only on token1 and the token1 remainder only
    ///      on token0, each after both in-currency parts, so the conversions never compete. Never more than the
    ///      withdrawal holds in a currency, so a removal never reverts (X-05).
    /// @param short0 Claimed forfeit owed in token0.
    /// @param short1 Claimed forfeit owed in token1.
    /// @param a The removal's fixed inputs.
    /// @param sqrtPriceX96 The block's open price, as sqrtPriceX96.
    /// @return take0 Taken in token0.
    /// @return take1 Taken in token1.
    function _takeShortfall(uint256 short0, uint256 short1, ExitArgs memory a, uint160 sqrtPriceX96)
        private
        pure
        returns (uint256 take0, uint256 take1)
    {
        if (short0 == 0 && short1 == 0) return (0, 0);
        // A positive int128 fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 w0 = a.withdrawn0 > 0 ? uint256(uint128(a.withdrawn0)) : 0;
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 w1 = a.withdrawn1 > 0 ? uint256(uint128(a.withdrawn1)) : 0;
        take0 = short0 < w0 ? short0 : w0;
        take1 = short1 < w1 ? short1 : w1;
        if (short0 > take0 && w1 > take1) {
            uint256 need1 = convertUp(short0 - take0, sqrtPriceX96, true);
            take1 += need1 < w1 - take1 ? need1 : w1 - take1;
        }
        if (short1 > take1 && w0 > take0) {
            uint256 need0 = convertUp(short1 - take1, sqrtPriceX96, false);
            take0 += need0 < w0 - take0 ? need0 : w0 - take0;
        }
    }

    /// @notice Draws `amount` from a position's lots, youngest first, and returns the young parts and the aged rest.
    /// @dev SPEC 8.1. A lot is young while `block - addBlock < minStay`. Young lots are consumed from the end of the
    ///      array backward; the loop stops at the first aged lot, so it reads at most `minStay <= 256` young lots plus
    ///      one. What the young lots do not cover comes from the position's aged liquidity.
    /// @param lots The position's lots.
    /// @param amount The liquidity removed.
    /// @param blockNumber The removal's block.
    /// @param minStay `k`, in blocks.
    /// @return parts The young parts, youngest first.
    /// @return aged The liquidity removed from aged liquidity.
    function _consumeLots(Lot[] storage lots, uint128 amount, uint256 blockNumber, uint256 minStay)
        private
        returns (YoungPart[] memory parts, uint128 aged)
    {
        uint256 n = lots.length;
        // Lots are appended one per add block, so at most minStay of them are young: the buffer never grows with the
        // position's lifetime lot count.
        YoungPart[] memory buffer = new YoungPart[](n < minStay ? n : minStay);
        uint256 count;
        uint128 left = amount;
        // Bounded by the young lots: at most minStay of them, one per block.
        for (uint256 i = n; i > 0 && left != 0; i--) {
            Lot storage lot = lots[i - 1];
            if (blockNumber - lot.addBlock >= minStay) break;
            uint128 take = lot.liquidity < left ? lot.liquidity : left;
            if (take == 0) continue;
            lot.liquidity -= take;
            left -= take;
            buffer[count++] = YoungPart({addBlock: lot.addBlock, liquidity: take});
        }
        parts = new YoungPart[](count);
        // Bounded by count <= minStay.
        for (uint256 i; i < count; i++) {
            parts[i] = buffer[i];
        }
        aged = left;
    }

    /// @notice Removes a forfeited young amount from every live segment from its lot's add block on (SPEC 8.2).
    /// @dev So entries not yet settled never credit it, and it is excluded from the removal block's own entry. Deleted
    ///      segments cover only settled entries, whose part of the forfeit comes out of `owed`.
    /// @param segments The position's segments.
    /// @param firstSegment The position's first live segment.
    /// @param fromBlock The lot's add block.
    /// @param amount The young amount.
    function _reduceSegments(
        Segment[] storage segments,
        uint256 firstSegment,
        uint256 fromBlock,
        uint128 amount
    ) private {
        // Segments are in block order, so the walk runs backward and stops at the first segment before the lot: it
        // touches at most one segment per block since the lot's add, fewer than minStay.
        for (uint256 i = segments.length; i > firstSegment; i--) {
            Segment storage s = segments[i - 1];
            if (s.fromBlock < fromBlock) break;
            s.liquidity = s.liquidity > amount ? s.liquidity - amount : 0;
        }
    }

    /// @notice Both sides' closed-form contributions of liquidity on a range at an open price (SPEC 4.4).
    /// @dev `BandMeter.contributionAt` against the band edges of `sqrtPriceX96`, rounding down once (SPEC 13,
    ///      "Contribution").
    /// @param liquidity The liquidity, in liquidity units.
    /// @param tickLower The range's lower tick.
    /// @param tickUpper The range's upper tick.
    /// @param sqrtPriceX96 The open price, as sqrtPriceX96.
    /// @param bandBps The pool's band half-width, in basis points.
    /// @return cBid Bid contribution, in token0.
    /// @return cAsk Ask contribution, in token1.
    function _contributions(
        uint128 liquidity,
        int24 tickLower,
        int24 tickUpper,
        uint160 sqrtPriceX96,
        uint16 bandBps
    ) private pure returns (uint256 cBid, uint256 cAsk) {
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(sqrtPriceX96, bandBps);
        uint160 sl = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 su = TickMath.getSqrtPriceAtTick(tickUpper);
        cBid = BandMeter.contributionAt(liquidity, sl, su, sqrtPriceX96, eBid);
        cAsk = BandMeter.contributionAt(liquidity, sl, su, sqrtPriceX96, eAsk);
    }
}
