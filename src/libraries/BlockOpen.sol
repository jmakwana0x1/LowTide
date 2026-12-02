// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../interfaces/ILowtide.sol";
import {
    BlockRecord,
    DeclineReason,
    EXPIRY_PER_OPEN,
    Entry,
    FLAG_EXACT_BID,
    FLAG_PROVEN_BID,
    GhostState,
    LotBook,
    NO_ENTRY,
    OpenState,
    POINTER_CROSSINGS_PER_OPEN,
    POINTER_WORDS_PER_OPEN,
    PoolConfig,
    RING_SIZE,
    Side,
    WithheldState
} from "../types/LowtideTypes.sol";
import {BandEdges} from "./BandEdges.sol";
import {BandMeter} from "./BandMeter.sol";
import {EntryLog} from "./EntryLog.sol";
import {GhostBook} from "./GhostBook.sol";
import {RateCurve} from "./RateCurve.sol";
import {Withheld} from "./Withheld.sol";

/// @title BlockOpen
/// @notice The open of a block (SPEC 3): closes the previous block, measures both sides of the band, prices them and
///         stores the open and its ring record, once per pool per block.
/// @dev A linked library (ADR-016): `open` is `external` and runs by `delegatecall` against the hook's storage, so the
///      hook's runtime code stays under EIP-170. Events are declared on `ILowtide` and carry the hook's address. The
///      hook's `_openBlock` decides whether this call is the block's first (R-07); everything here assumes it is.
library BlockOpen {
    using StateLibrary for IPoolManager;

    /// @notice One side's measurement and price at an open.
    /// @dev Flags use the bid bit positions (`FLAG_EXACT_BID`, `FLAG_PROVEN_BID`); `_storeOpen` shifts the ask's
    ///      left by one into `FLAG_EXACT_ASK`, `FLAG_PROVEN_ASK`.
    /// @param depth `D_s(b)`, in the side's input currency.
    /// @param priced `P_s(b) = D + W`, in the same currency, saturated at `2^128 - 1`.
    /// @param rate `r_s(b)`, in pips.
    /// @param flags Exact or proven, in the bid bit positions; zero when declined.
    /// @param young `Yhat_s(b)`, the ghost book's band depth on a `FULL` walk, in the same currency; zero otherwise.
    struct SidePrice {
        uint128 depth;
        uint128 priced;
        uint24 rate;
        uint8 flags;
        uint128 young;
    }

    /// @notice The pool state an open reads and writes.
    /// @param manager The v4 PoolManager.
    /// @param poolId The pool.
    /// @param fee The pool's LP fee, in pips, for the meter's swap steps.
    /// @param tickSpacing The pool's tick spacing.
    /// @param youngUntil `max(addBlock + k)` over the pool's lots, in blocks (SPEC 8.1).
    struct OpenArgs {
        IPoolManager manager;
        PoolId poolId;
        uint24 fee;
        int24 tickSpacing;
        uint64 youngUntil;
    }

    /// @notice Opens the current block: SPEC 3 steps 1 to 6.
    /// @dev Step 1 closes the previous block into its entry or carries its surcharge (`EntryLog.close`); step 3 reads
    ///      `W` at this block without writing it back (SPEC 5.2); step 4 walks `FULL` while some lot may be young
    ///      (`block.number < youngUntil`) and `EARLY_STOP` otherwise, after expiring up to `EXPIRY_PER_OPEN` matured lots
    ///      and moving the young pointer to `p_b`, and a `FULL` walk also walks the ghost book for `Yhat` (SPEC 8.3);
    ///      step 5 prices each side (`_rate`); step 6 stores the open and, while the ring is active, the block's ring
    ///      record with `Yhat`.
    /// @param a The pool's fixed inputs.
    /// @param cfg The pool's config.
    /// @param openState The pool's open state, overwritten with this block's.
    /// @param withheld The pool's withheld depth.
    /// @param entries The pool's entries.
    /// @param ring The pool's ring of block records.
    /// @param ghost The pool's ghost book.
    /// @param books Every position's lots, by ledger id.
    // slither-disable-next-line unused-return
    function open(
        OpenArgs memory a,
        PoolConfig storage cfg,
        OpenState storage openState,
        WithheldState storage withheld,
        Entry[] storage entries,
        BlockRecord[RING_SIZE] storage ring,
        GhostState storage ghost,
        mapping(bytes32 ledgerId => LotBook book) storage books
    ) external {
        // Step 1: close the previous open block; a block with no surcharge closes to nothing.
        (uint128 carryBid, uint128 carryAsk) = (0, 0);
        if (openState.surchargeBid != 0 || openState.surchargeAsk != 0) {
            (carryBid, carryAsk) = EntryLog.close(a.poolId, openState, entries, ring);
        }
        // Step 2: the open price, tick and active liquidity, read through StateLibrary.
        (uint160 sqrtPriceX96, int24 tick,,) = a.manager.getSlot0(a.poolId);
        // Step 3: withheld depth at this block, read and never written back (SPEC 5.2).
        (uint256 wBid, uint256 wAsk) = Withheld.valueAt(withheld, block.number, cfg.halfLifeBlocks);
        // Step 4: expire matured lots and move the young pointer, then walk FULL while some lot may be young, else
        // EARLY_STOP.
        GhostBook.expireMatured(ghost, books, EXPIRY_PER_OPEN, cfg.minStayBlocks);
        bool reached = GhostBook.movePointer(
            ghost,
            a.manager,
            a.poolId,
            a.tickSpacing,
            tick,
            POINTER_WORDS_PER_OPEN,
            POINTER_CROSSINGS_PER_OPEN
        );
        bool full = block.number < a.youngUntil;
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(sqrtPriceX96, cfg.bandBps);
        BandMeter.WalkParams memory params = BandMeter.WalkParams({
            sqrtPriceStartX96: sqrtPriceX96,
            tickStart: tick,
            liquidityStart: a.manager.getLiquidity(a.poolId),
            sqrtPriceTargetX96: eBid,
            depthTarget: full ? 0 : _earlyStopTarget(cfg.targetBid, cfg.thresholdBps, wBid),
            feePips: a.fee,
            tickSpacing: a.tickSpacing
        });
        // Step 5: price both sides.
        SidePrice memory bid = _rate(a.poolId, Side.BID, _measureBand(a, params), wBid, cfg.targetBid, cfg);
        params.sqrtPriceTargetX96 = eAsk;
        params.depthTarget = full ? 0 : _earlyStopTarget(cfg.targetAsk, cfg.thresholdBps, wAsk);
        SidePrice memory ask = _rate(a.poolId, Side.ASK, _measureBand(a, params), wAsk, cfg.targetAsk, cfg);
        if (full) {
            // A lagging pointer cannot walk the ghost book from this open's price, so Yhat = D on both sides: an
            // overstatement, the safe direction (SPEC 8.3, 8.4).
            (bid.young, ask.young) = reached
                ? (
                    _young(ghost, a, sqrtPriceX96, tick, eBid, bid.depth),
                    _young(ghost, a, sqrtPriceX96, tick, eAsk, ask.depth)
                )
                : (bid.depth, ask.depth);
        }
        // Step 6: store the open and, while the ring is active, the block's ring record.
        _storeOpen(a.poolId, openState, ring, sqrtPriceX96, bid, ask, full, carryBid, carryAsk);
    }

    /// @notice Writes the open of the current block, its ring record when the ring is active, and `Opened`.
    /// @dev SPEC 3 step 6. `block.number < 2^48` on every chain this hook targets (about 8.9 million years of
    ///      one-second blocks), so the `uint48` cast is safe.
    /// @param poolId The pool.
    /// @param openState The pool's open state.
    /// @param ring The pool's ring of block records.
    /// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
    /// @param bid The bid side's measurement and price.
    /// @param ask The ask side's measurement and price.
    /// @param ringActive Whether some lot may be young, so the block needs a ring record.
    /// @param carryBid Bid surcharge carried from the closed block, the new block's starting `S_bid`, in token0.
    /// @param carryAsk Ask surcharge carried from the closed block, the new block's starting `S_ask`, in token1.
    function _storeOpen(
        PoolId poolId,
        OpenState storage openState,
        BlockRecord[RING_SIZE] storage ring,
        uint160 sqrtPriceX96,
        SidePrice memory bid,
        SidePrice memory ask,
        bool ringActive,
        uint128 carryBid,
        uint128 carryAsk
    ) private {
        uint8 flags = bid.flags | (ask.flags << 1);
        // forge-lint: disable-next-line(unsafe-typecast)
        uint48 blockNumber = uint48(block.number);
        (
            openState.blockNumber,
            openState.rateBid,
            openState.rateAsk,
            openState.flags,
            openState.sqrtPriceX96
        ) = (blockNumber, bid.rate, ask.rate, flags, sqrtPriceX96);
        (openState.depthBid, openState.depthAsk, openState.pricedBid, openState.pricedAsk) =
        (bid.depth, ask.depth, bid.priced, ask.priced);
        (openState.surchargeBid, openState.surchargeAsk) = (carryBid, carryAsk);
        // The forfeited depth is per block (SPEC 8.2); its slot is written only when the closed block had any.
        if (openState.forfeitedBid != 0 || openState.forfeitedAsk != 0) {
            (openState.forfeitedBid, openState.forfeitedAsk) = (0, 0);
        }
        if (ringActive) {
            // The ring index of block b is b % RING_SIZE (SPEC 3 step 6); nothing here is randomness.
            // forge-lint: disable-next-line(weak-prng)
            ring[block.number % RING_SIZE] = BlockRecord({
                blockNumber: blockNumber,
                sqrtPriceX96: sqrtPriceX96,
                entryIndex: NO_ENTRY,
                flags: flags,
                pricedBid: bid.priced,
                pricedAsk: ask.priced,
                volumeBid: 0,
                volumeAsk: 0,
                youngBid: bid.young,
                youngAsk: ask.young,
                feesBid: 0,
                feesAsk: 0,
                forfeitedBid: 0,
                forfeitedAsk: 0
            });
        }
        // The only external calls before this event are view extsload reads of the PoolManager, which cannot
        // reenter.
        // forge-lint: disable-next-line(reentrancy-events)
        emit ILowtide.Opened(
            poolId,
            block.number,
            sqrtPriceX96,
            bid.depth,
            ask.depth,
            bid.priced,
            ask.priced,
            bid.rate,
            ask.rate
        );
    }

    /// @notice The ghost book's depth on one side of the band, `Yhat_s(b)`, saturated to `uint128`; `D` when the ghost
    ///         walk could not finish.
    /// @dev SPEC 8.3 through `GhostBook.walkYoung`. `Yhat <= D < 2^128` on a consistent book; saturating keeps the
    ///      cast safe regardless. A ghost walk follows the meter's own steps, so on an exact side it always finishes;
    ///      if it ever stopped at `MAX_WALK_STEPS`, the open stores `D`, an overstatement, never a partial walk.
    /// @param ghost The pool's ghost book, its pointer already at this open.
    /// @param a The pool's fixed inputs.
    /// @param sqrtPriceX96 The open price, as sqrtPriceX96.
    /// @param tick The open's `slot0` tick.
    /// @param edge The band edge, as sqrtPriceX96.
    /// @param depth The side's measured depth `D`, in its input currency.
    /// @return The young depth, in the side's input currency.
    function _young(
        GhostState storage ghost,
        OpenArgs memory a,
        uint160 sqrtPriceX96,
        int24 tick,
        uint160 edge,
        uint128 depth
    ) private view returns (uint128) {
        (uint256 y, bool complete) = GhostBook.walkYoung(
            ghost, a.manager, a.poolId, a.tickSpacing, sqrtPriceX96, tick, edge
        );
        if (!complete) return depth;
        // Capped at 2^128 - 1 first, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(y > type(uint128).max ? type(uint128).max : y);
    }

    /// @notice Walks one side of the band from the open price to its edge through the live tick book.
    /// @dev SPEC 4. `params.depthTarget` is 0 for a `FULL` walk and the `_earlyStopTarget` otherwise. Bounded by
    ///      `MAX_WALK_STEPS` steps (SPEC 2.3, M-03).
    /// @param a The pool's fixed inputs.
    /// @param params Start state, band edge and early-stop depth.
    /// @return m The walk record.
    function _measureBand(OpenArgs memory a, BandMeter.WalkParams memory params)
        private
        view
        returns (BandMeter.Walk memory m)
    {
        m = BandMeter.walk(a.manager, a.poolId, params);
    }

    /// @notice Prices one side from its walk: priced depth `P = D + W` and the SPEC 5.3 rate, or zero when the
    ///         walk must be declined.
    /// @dev SPEC 4.3 and 5.3. Decline, never guess (M-08): an `anchorMismatch`, `exhausted` or `capped` walk
    ///      prices at zero, stores zero `D` and `P`, carries neither flag and emits `MeasurementDeclined`.
    ///      A walk that reached the edge is exact; one that stopped at the early-stop target proves the rate is zero
    ///      (M-07), and its depth is a lower bound. `D` fits `uint128` because the replayed input is at most
    ///      `2^128 - 1`; `P` is stored saturated at `2^128 - 1`, which never changes a rate because every target
    ///      is below `2^128`.
    /// @param poolId The pool.
    /// @param side The side being priced.
    /// @param m The side's walk.
    /// @param w The side's withheld depth at this block, in the side's input currency.
    /// @param target The side's target `T`, in the same currency.
    /// @param cfg The pool's config.
    /// @return s The side's depth, priced depth, rate and flags, with the flags in the bid positions.
    function _rate(
        PoolId poolId,
        Side side,
        BandMeter.Walk memory m,
        uint256 w,
        uint128 target,
        PoolConfig storage cfg
    ) private returns (SidePrice memory s) {
        (bool declined, DeclineReason reason) = BandMeter.declineReason(m);
        if (declined) {
            // Decline, never guess (SPEC 4.3): D, P and the rate stay zero with neither flag; nothing from the
            // partial walk is stored. The walk's only external calls are view extsload reads of the PoolManager,
            // which cannot reenter.
            // forge-lint: disable-next-line(reentrancy-events)
            emit ILowtide.MeasurementDeclined(poolId, side, reason);
            return s;
        }
        if (m.reachedPrice) s.flags = FLAG_EXACT_BID;
        else if (m.proven) s.flags = FLAG_PROVEN_BID;
        // A walk that neither reached the edge nor cleared its target ended for one of the declined reasons above,
        // so no other walk reaches this line; if one ever did, it keeps no flag and prices at zero.
        else return s;
        // The meter's depth is a sum of step inputs bounded by its 2^128 - 1 replayed input.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.depth = uint128(m.depth);
        uint256 priced = m.depth + w;
        // Saturated (SPEC 3 step 6): no rate depends on P above its target, and every target is below 2^128.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.priced = uint128(priced > type(uint128).max ? type(uint128).max : priced);
        s.rate = RateCurve.rate(priced, target, cfg.thresholdBps, cfg.maxRatePips);
    }

    /// @notice The depth at which an early-stop walk may end: the least zero-rate priced depth less `W`, at least 1.
    /// @dev SPEC 3 step 4 and SPEC 13, "Early-stop depth target". A walk whose depth reaches it proves `D + W` is
    ///      at or above the threshold, so the rate is zero (M-07). Never 0, because `BandMeter.walk` reads 0 as a
    ///      full walk; when `W` alone clears the threshold the rate is zero whatever the walk finds.
    /// @param target The side's target `T`, in the side's input currency.
    /// @param thresholdBps The pool's threshold, in basis points.
    /// @param w The side's withheld depth at this block, in the same currency.
    /// @return The early-stop depth, in the same currency.
    function _earlyStopTarget(uint128 target, uint16 thresholdBps, uint256 w) private pure returns (uint256) {
        uint256 zero = RateCurve.zeroRateDepth(target, thresholdBps);
        return zero > w ? zero - w : 1;
    }
}
