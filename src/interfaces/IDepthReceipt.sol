// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {Receipt} from "../types/LowtideTypes.sol";

/// @title IDepthReceipt
/// @notice Read interface for LOWTIDE position receipts, for contracts that price against them (SPEC 9, 10).
/// @dev Gate on two snapshots taken after `settle`, never on a single reading.
interface IDepthReceipt {
    /// @notice A position's receipt as of its last settlement.
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @return The settled receipt.
    function receiptOf(PoolId poolId, bytes32 positionKey) external view returns (Receipt memory);

    /// @notice A position's receipt including up to `maxEntries` unsettled entries, without settling.
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @param maxEntries Most unsettled entries to include.
    /// @return The receipt with those entries applied.
    function pendingReceipt(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        external
        view
        returns (Receipt memory);

    /// @notice The address a position's `claim` pays: its sender, or the owner of its PositionManager NFT (SPEC 7.4, 9).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @return owner The owner, or the zero address for a position the hook has never seen. Reverts for a PositionManager
    ///         position whose NFT was burned, as `IERC721.ownerOf` does (SPEC 14.5).
    function ownerOf(PoolId poolId, bytes32 positionKey) external view returns (address owner);

    /// @notice Whether a position has no unsettled entry, so its `receiptOf` is current (SPEC 9).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @return settled True when the position exists and its cursor is at the end of the pool's entries.
    function isSettled(PoolId poolId, bytes32 positionKey) external view returns (bool settled);

    /// @notice Whether any of a position's liquidity is younger than `k`, so it could still exit young (SPEC 8.1, 10).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @return young True while an unexpired lot with liquidity is younger than `minStayBlocks`.
    function hasYoungLots(PoolId poolId, bytes32 positionKey) external view returns (bool young);

    /// @notice Credits a position with its earnings from up to `maxEntries` entries past its cursor (SPEC 7.3).
    /// @dev Permissionless, so a consumer can settle and read in one call (SPEC 9).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @param maxEntries Most entries to process, in entries.
    /// @return earned0 Earnings credited in this call, in token0.
    /// @return earned1 Earnings credited in this call, in token1.
    function settle(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        external
        returns (uint256 earned0, uint256 earned1);
}
