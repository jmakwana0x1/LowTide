// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

/// @title DemoRouter
/// @notice Bundles the demo actions that must land in one block into one transaction: JIT (add, swap, remove) for
///         demo step 4, where separate transactions from a script could land in different blocks.
/// @dev Holds the demo tokens it is sent and pays through v4-core's test routers, so its positions are keyed by the
///      modify router and this contract's salt. Test infrastructure for the demo only; it holds nothing of value.
contract DemoRouter {
    /// @notice The modify-liquidity router it adds and removes through.
    PoolModifyLiquidityTest public immutable modifyRouter;
    /// @notice The swap router it swaps through.
    PoolSwapTest public immutable swapRouter;

    /// @notice Sets the routers.
    /// @param modifyRouter_ v4-core's `PoolModifyLiquidityTest`.
    /// @param swapRouter_ v4-core's `PoolSwapTest`.
    constructor(PoolModifyLiquidityTest modifyRouter_, PoolSwapTest swapRouter_) {
        (modifyRouter, swapRouter) = (modifyRouter_, swapRouter_);
    }

    /// @notice Approves both routers to pull `token` from this contract.
    /// @param token A demo token.
    function approveRouters(IERC20 token) external {
        token.approve(address(modifyRouter), type(uint256).max);
        token.approve(address(swapRouter), type(uint256).max);
    }

    /// @notice Adds liquidity, swaps through it, and removes it, in one transaction and so one block (demo step 4).
    /// @param key The pool.
    /// @param add The add; the removal is its negation.
    /// @param swap The swap between them.
    function jit(PoolKey calldata key, ModifyLiquidityParams calldata add, SwapParams calldata swap)
        external
    {
        modifyRouter.modifyLiquidity(key, add, "");
        swapRouter.swap(key, swap, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), "");
        ModifyLiquidityParams memory remove = add;
        remove.liquidityDelta = -add.liquidityDelta;
        modifyRouter.modifyLiquidity(key, remove, "");
    }

    /// @notice The PoolManager the routers use.
    /// @return The PoolManager.
    function manager() external view returns (IPoolManager) {
        return modifyRouter.manager();
    }
}
