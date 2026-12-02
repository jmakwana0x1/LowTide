// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../interfaces/ILowtide.sol";
import {
    BlockRecord,
    Entry,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    OpenState,
    RATE_SCALE,
    RING_SIZE
} from "../types/LowtideTypes.sol";

/// @title EntryLog
/// @notice The per-pool list of entries: one record per closed block that collected surcharge (SPEC 3 step 1, 7).
/// @dev Append-only and in block order; positions read it from their settlement cursor.
library EntryLog {
    /// @notice The entry rate of one side: surcharge per unit of the block's depth, scaled by `RATE_SCALE`.
    /// @dev SPEC 3 step 1: `w = floor(S * RATE_SCALE / D)`. Rounds down (SPEC 13, "Entry rate `w`"), so the
    ///      positions' earnings never exceed `S`. `S < 2^128` (it is stored as `uint128`) and `RATE_SCALE = 2^96`, so
    ///      the product is below `2^224`.
    /// @param surcharge `S_s(q)`, the side's surcharge collected in the block, in its input currency.
    /// @param depth `D_s(q)`, the side's exact band depth at the block's open, in the same currency. Nonzero.
    /// @return w The entry rate, in input currency per unit of depth, scaled by `RATE_SCALE`.
    function entryRate(uint256 surcharge, uint256 depth) internal pure returns (uint256 w) {
        // Rounds down (SPEC 13, "Entry rate `w`").
        w = surcharge * RATE_SCALE / depth;
    }

    /// @notice Appends an entry and returns its index.
    /// @dev `blockNumber < 2^48` on every chain this hook targets, so the cast is safe.
    /// @param log The pool's entry list.
    /// @param blockNumber Block `q` the entry closes, in blocks.
    /// @param sqrtPriceX96 Open price `p_q`, as sqrtPriceX96.
    /// @param wBid Bid entry rate, scaled by `RATE_SCALE`.
    /// @param wAsk Ask entry rate, scaled by `RATE_SCALE`.
    /// @return index The new entry's index.
    function append(
        Entry[] storage log,
        uint256 blockNumber,
        uint160 sqrtPriceX96,
        uint256 wBid,
        uint256 wAsk
    ) internal returns (uint256 index) {
        index = log.length;
        // forge-lint: disable-next-line(unsafe-typecast)
        log.push(
            Entry({blockNumber: uint48(blockNumber), sqrtPriceX96: sqrtPriceX96, wBid: wBid, wAsk: wAsk})
        );
    }

    /// @notice Closes the previous open block: turns each priced side's surcharge into an entry rate, or carries it.
    /// @dev SPEC 3 step 1. For a side with `S > 0`: when its depth is exact and exceeds the forfeited depth `X` of
    ///      SPEC 8.2, `w = floor(S * 2^96 / (D - X))` (`entryRate`); otherwise `S` carries into the new block. A `w` that floors to zero leaves `S` as dust
    ///      (SPEC 7.5). When either `w` is nonzero the entry is appended, `EntryAppended` emitted from the hook (this runs
    ///      by `delegatecall`, ADR-016), and its index written into the block's ring record when one exists. Entry counts
    ///      stay below `2^40`, the width of `BlockRecord.entryIndex`.
    /// @param poolId The pool.
    /// @param prev The open being closed.
    /// @param log The pool's entry list.
    /// @param ring The pool's ring of block records.
    /// @return carryBid Bid surcharge carried into the new block, in token0.
    /// @return carryAsk Ask surcharge carried into the new block, in token1.
    function close(
        PoolId poolId,
        OpenState storage prev,
        Entry[] storage log,
        BlockRecord[RING_SIZE] storage ring
    ) external returns (uint128 carryBid, uint128 carryAsk) {
        (uint256 sBid, uint256 sAsk) = (prev.surchargeBid, prev.surchargeAsk);
        if (sBid == 0 && sAsk == 0) return (0, 0);
        uint256 q = prev.blockNumber;
        uint8 flags = prev.flags;
        uint256 wBid = 0;
        uint256 wAsk = 0;
        // SPEC 3 step 1 and 8.2: each side divides by its depth less the forfeited depth `X`, the contributions of
        // young parts removed in block q, so their share of S is paid to the rest; a zero denominator carries S.
        (uint256 dBid, uint256 dAsk) = (prev.depthBid, prev.depthAsk);
        (uint256 xBid, uint256 xAsk) = (prev.forfeitedBid, prev.forfeitedAsk);
        if (sBid != 0) {
            if (flags & FLAG_EXACT_BID != 0 && dBid > xBid) wBid = entryRate(sBid, dBid - xBid);
            else carryBid = uint128(sBid);
        }
        if (sAsk != 0) {
            if (flags & FLAG_EXACT_ASK != 0 && dAsk > xAsk) wAsk = entryRate(sAsk, dAsk - xAsk);
            else carryAsk = uint128(sAsk);
        }
        if (wBid == 0 && wAsk == 0) return (carryBid, carryAsk);
        uint256 index = append(log, q, prev.sqrtPriceX96, wBid, wAsk);
        emit ILowtide.EntryAppended(poolId, index, q, wBid, wAsk);
        // The ring index of block q is q % RING_SIZE (SPEC 3 step 6); nothing here is randomness.
        // forge-lint: disable-next-line(weak-prng)
        BlockRecord storage rec = ring[q % RING_SIZE];
        // forge-lint: disable-next-line(unsafe-typecast)
        if (rec.blockNumber == q) rec.entryIndex = uint40(index);
    }
}
