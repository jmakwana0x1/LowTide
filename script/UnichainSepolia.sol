// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title UnichainSepolia
/// @notice Uniswap v4 addresses on Unichain Sepolia (chain 1301) that the P7 scripts use, each checked on chain: every
///         address has code, and the PositionManager and both test routers report this PoolManager.
library UnichainSepolia {
    /// @notice Unichain Sepolia's chain id.
    uint256 internal constant CHAIN_ID = 1301;
    /// @notice The v4 PoolManager.
    address internal constant POOL_MANAGER = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;
    /// @notice The v4 PositionManager.
    address internal constant POSITION_MANAGER = 0xf969Aee60879C54bAAed9F3eD26147Db216Fd664;
    /// @notice v4-core's `PoolSwapTest` router.
    address internal constant SWAP_ROUTER = 0x9140a78c1A137c7fF1c151EC8231272aF78a99A4;
    /// @notice v4-core's `PoolModifyLiquidityTest` router.
    address internal constant MODIFY_ROUTER = 0x5fa728C0A5cfd51BEe4B060773f50554c0C8A7AB;
    /// @notice Canonical Permit2.
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    /// @notice The canonical CREATE2 deployer: `salt ++ initcode` in, the new address out.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    /// @notice Where the scripts record addresses and demo transactions.
    string internal constant DEPLOYMENTS = "deployments/unichain-sepolia.json";
}
