// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {Entry, RATE_SCALE} from "../../src/types/LowtideTypes.sol";

/// @title ReferenceLedger
/// @notice Brute-force oracle for SPEC 7: every position's liquidity history as the test recorded it, and its
///         earnings from any range of entries, computed straight from SPEC 7.1 and 7.2 (D-01, D-05).
/// @dev Independent of `PositionLedger`: the history comes from the amounts the test itself minted and burned, not
///      from the hook's segments, and nothing is ever pruned. Contributions use `BandMeter.contributionAt` (M-04, M-05)
///      and the band edges `BandEdges._bandEdges` (M-06), the same closed form SPEC 4.4 names.
abstract contract ReferenceLedger {
    /// @notice One position the oracle tracks.
    /// @param key The v4 position key.
    /// @param tickLower Lower tick.
    /// @param tickUpper Upper tick.
    /// @param jit True for liquidity added and removed within one block.
    struct Tracked {
        bytes32 key;
        int24 tickLower;
        int24 tickUpper;
        bool jit;
    }

    /// @notice Every position ever created, in creation order.
    Tracked[] internal tracked;
    /// @notice Each tracked position's liquidity change blocks, in order.
    mapping(bytes32 key => uint256[] blocks) internal historyBlocks;
    /// @notice Each tracked position's liquidity after each change.
    mapping(bytes32 key => uint128[] liquidity) internal historyLiquidity;

    /// @notice Starts tracking a position.
    /// @param key The v4 position key.
    /// @param tickLower Lower tick.
    /// @param tickUpper Upper tick.
    /// @param jit True for same-block liquidity.
    function _track(bytes32 key, int24 tickLower, int24 tickUpper, bool jit) internal {
        tracked.push(Tracked({key: key, tickLower: tickLower, tickUpper: tickUpper, jit: jit}));
    }

    /// @notice Records a position's liquidity after a change at `blockNumber`; a second change in the same block
    ///         overwrites the first.
    /// @param key The v4 position key.
    /// @param blockNumber The block of the change.
    /// @param liquidity Liquidity after the change.
    function _recordLiquidity(bytes32 key, uint256 blockNumber, uint128 liquidity) internal {
        uint256[] storage blocks = historyBlocks[key];
        uint256 n = blocks.length;
        if (n != 0 && blocks[n - 1] == blockNumber) {
            historyLiquidity[key][n - 1] = liquidity;
            return;
        }
        blocks.push(blockNumber);
        historyLiquidity[key].push(liquidity);
    }

    /// @notice SPEC 7.2: a position's liquidity at the open of block `q`, the last change before `q`, or zero.
    /// @param key The v4 position key.
    /// @param q The entry's block.
    /// @return liquidity The liquidity present at the open of `q`.
    function _liquidityAtOpen(bytes32 key, uint256 q) internal view returns (uint128 liquidity) {
        uint256[] storage blocks = historyBlocks[key];
        for (uint256 i; i < blocks.length && blocks[i] < q; i++) {
            liquidity = historyLiquidity[key][i];
        }
    }

    /// @notice SPEC 7.1: a tracked position's earnings from entries `[fromIndex, toIndex)` of a pool.
    /// @param hook The hook holding the entries.
    /// @param poolId The pool.
    /// @param t The position.
    /// @param fromIndex First entry.
    /// @param toIndex Last entry, exclusive.
    /// @param bandBps The pool's band, in basis points.
    /// @return e0 Earnings, in token0.
    /// @return e1 Earnings, in token1.
    function _oracleEarnings(
        ILowtide hook,
        PoolId poolId,
        Tracked memory t,
        uint256 fromIndex,
        uint256 toIndex,
        uint16 bandBps
    ) internal view returns (uint256 e0, uint256 e1) {
        uint160 sl = TickMath.getSqrtPriceAtTick(t.tickLower);
        uint160 su = TickMath.getSqrtPriceAtTick(t.tickUpper);
        for (uint256 i = fromIndex; i < toIndex; i++) {
            Entry memory e = hook.entryAt(poolId, i);
            uint128 liquidity = _liquidityAtOpen(t.key, e.blockNumber);
            if (liquidity == 0) continue;
            (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, bandBps);
            uint256 cBid = BandMeter.contributionAt(liquidity, sl, su, e.sqrtPriceX96, eBid);
            uint256 cAsk = BandMeter.contributionAt(liquidity, sl, su, e.sqrtPriceX96, eAsk);
            e0 += FullMath.mulDiv(cBid, e.wBid, RATE_SCALE);
            e1 += FullMath.mulDiv(cAsk, e.wAsk, RATE_SCALE);
        }
    }
}
