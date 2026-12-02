// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {console2} from "forge-std/Script.sol";

import {LowtideHook} from "../src/LowtideHook.sol";
import {DemoScript} from "./DemoScript.sol";
import {UnichainSepolia} from "./UnichainSepolia.sol";

/// @title CreatePool
/// @notice Sets up the demo on Unichain Sepolia after `Deploy`: two demo tokens, the same-block demo router, the demo
///         pool registered on the hook at price 1:1 with the SPEC 2.1 defaults, and a funded `ReceiptGatedIncentives`.
/// @dev `make create-pool-sepolia`. Records every address in `deployments/unichain-sepolia.json` for `Demo.s.sol`.
contract CreatePool is DemoScript {
    /// @notice Runs the setup and records it.
    function run() external {
        _requireChain();
        LowtideHook deployed =
            LowtideHook(vm.parseJsonAddress(vm.readFile(UnichainSepolia.DEPLOYMENTS), ".hook"));
        vm.startBroadcast(_key());
        _createPool(deployed);
        vm.stopBroadcast();
        _save(".token0", Currency.unwrap(key.currency0));
        _save(".token1", Currency.unwrap(key.currency1));
        _save(".incentives", address(incentives));
        _save(".demoRouter", address(demoRouter));
        _save(".poolId", PoolId.unwrap(_poolId()));
        console2.log("pool registered on hook", address(hook));
        console2.logBytes32(PoolId.unwrap(_poolId()));
    }
}
