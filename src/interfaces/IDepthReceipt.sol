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
}
