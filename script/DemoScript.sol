// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Script} from "forge-std/Script.sol";

import {LowtideHook} from "../src/LowtideHook.sol";
import {ReceiptGatedIncentives} from "../src/periphery/ReceiptGatedIncentives.sol";
import {DemoRouter} from "./DemoRouter.sol";
import {DemoSteps} from "./DemoSteps.sol";
import {UnichainSepolia} from "./UnichainSepolia.sol";

/// @title DemoScript
/// @notice What `CreatePool.s.sol` and `Demo.s.sol` share: the broadcasting wallet as the demo's actor, and the demo
///         state loaded from and saved to `deployments/unichain-sepolia.json`.
/// @dev The key is read from `PRIVATE_KEY` at broadcast time; only its public address is ever logged.
abstract contract DemoScript is Script, DemoSteps {
    /// @notice The script ran on a chain other than Unichain Sepolia.
    /// @param chainId The chain it ran on.
    error WrongChain(uint256 chainId);

    /// @notice The broadcasting wallet's key, from the environment.
    /// @return The key.
    function _key() internal view returns (uint256) {
        return vm.envUint("PRIVATE_KEY");
    }

    /// @inheritdoc DemoSteps
    function _actor() internal view override returns (address) {
        return vm.addr(_key());
    }

    /// @notice Reverts unless on Unichain Sepolia.
    function _requireChain() internal view {
        if (block.chainid != UnichainSepolia.CHAIN_ID) revert WrongChain(block.chainid);
    }

    /// @notice Loads the demo state recorded by `Deploy`, `CreatePool` and step 1.
    function _load() internal {
        string memory json = vm.readFile(UnichainSepolia.DEPLOYMENTS);
        hook = LowtideHook(vm.parseJsonAddress(json, ".hook"));
        key = PoolKey({
            currency0: Currency.wrap(vm.parseJsonAddress(json, ".token0")),
            currency1: Currency.wrap(vm.parseJsonAddress(json, ".token1")),
            fee: LP_FEE,
            tickSpacing: SPACING,
            hooks: IHooks(address(hook))
        });
        incentives = ReceiptGatedIncentives(vm.parseJsonAddress(json, ".incentives"));
        demoRouter = DemoRouter(vm.parseJsonAddress(json, ".demoRouter"));
        tokenIdBase = vm.parseJsonUint(json, ".tokenIdBase");
        tokenIdA = vm.parseJsonUint(json, ".tokenIdA");
        tokenIdB = vm.parseJsonUint(json, ".tokenIdB");
    }

    /// @notice Records an address in the deployments file.
    /// @param path The JSON key, such as ".token0".
    /// @param value The address.
    function _save(string memory path, address value) internal {
        vm.writeJson(string.concat("\"", vm.toString(value), "\""), UnichainSepolia.DEPLOYMENTS, path);
    }

    /// @notice Records a 32-byte value in the deployments file.
    /// @param path The JSON key.
    /// @param value The value.
    function _save(string memory path, bytes32 value) internal {
        vm.writeJson(string.concat("\"", vm.toString(value), "\""), UnichainSepolia.DEPLOYMENTS, path);
    }

    /// @notice Records a number in the deployments file.
    /// @param path The JSON key.
    /// @param value The number.
    function _save(string memory path, uint256 value) internal {
        vm.writeJson(vm.toString(value), UnichainSepolia.DEPLOYMENTS, path);
    }
}
