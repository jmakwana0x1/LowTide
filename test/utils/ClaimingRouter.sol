// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";

/// @title ClaimingRouter
/// @notice A test router that owns positions and claims them from inside its own PoolManager unlock, the way a
///         manager contract would before burning a position in the same flow (SPEC 7.4).
contract ClaimingRouter is IUnlockCallback {
    /// @notice The PoolManager it unlocks.
    IPoolManager public immutable manager;

    /// @notice Binds the router to a PoolManager.
    /// @param manager_ The PoolManager.
    constructor(IPoolManager manager_) {
        manager = manager_;
    }

    /// @notice Unlocks the PoolManager and claims a position inside the unlock.
    /// @param hook The hook.
    /// @param poolId The pool.
    /// @param positionKey The position key.
    /// @return amount0 Paid, in token0.
    /// @return amount1 Paid, in token1.
    function claimInsideUnlock(ILowtide hook, PoolId poolId, bytes32 positionKey)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        (amount0, amount1) =
            abi.decode(manager.unlock(abi.encode(hook, poolId, positionKey)), (uint256, uint256));
    }

    /// @notice The unlock callback: claims to this router and returns the amounts.
    /// @param data `abi.encode(hook, poolId, positionKey)`.
    /// @return `abi.encode(amount0, amount1)`.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (ILowtide hook, PoolId poolId, bytes32 positionKey) = abi.decode(data, (ILowtide, PoolId, bytes32));
        (uint256 amount0, uint256 amount1) = hook.claim(poolId, positionKey, address(this), type(uint256).max);
        return abi.encode(amount0, amount1);
    }

    /// @notice Accepts PositionManager NFTs sent with `safeTransferFrom`.
    /// @return The ERC-721 receiver selector.
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }
}
