// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Entry, RATE_SCALE} from "../types/LowtideTypes.sol";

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
}
