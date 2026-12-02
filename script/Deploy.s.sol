// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Script, console2} from "forge-std/Script.sol";

import {LowtideHook} from "../src/LowtideHook.sol";
import {UnichainSepolia} from "./UnichainSepolia.sol";

/// @title Deploy
/// @notice Deploys the LOWTIDE hook to Unichain Sepolia at an address that carries exactly its SPEC 11 permission
///         flags, through the canonical CREATE2 deployer, and records it in `deployments/unichain-sepolia.json`.
/// @dev `make deploy-sepolia` runs it with `--broadcast --verify`; the key is read from `PRIVATE_KEY` at broadcast time
///      and never appears here. Forge deploys the six linked libraries (ADR-016) first and links their addresses into
///      the hook's creation code, so the salt is mined over the exact initcode the deployer receives. The address is
///      asserted against the mined one, and mined addresses starting `0x91` are skipped (P7 card).
contract Deploy is Script {
    /// @notice The SPEC 11 permission bitmap, the same set the test fixture deploys with (S-01).
    uint160 internal constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    /// @notice The leading address byte the miner skips (P7 card).
    uint160 internal constant SKIPPED_PREFIX = 0x91;
    /// @notice Salts tried before giving up: with 14 flag bits a match takes about 2^14 tries.
    uint256 internal constant MAX_SALTS = 1 << 20;

    /// @notice The script ran on a chain other than Unichain Sepolia.
    /// @param chainId The chain it ran on.
    error WrongChain(uint256 chainId);
    /// @notice The deploying wallet holds no ETH on this chain.
    /// @param deployer The wallet's address.
    error Unfunded(address deployer);
    /// @notice No salt within `MAX_SALTS` gives an address with exactly `FLAGS`.
    error NoSaltFound();
    /// @notice The CREATE2 deployer reverted or deployed somewhere other than the mined address.
    /// @param mined The mined address.
    /// @param deployed What the deployer returned.
    error NotAtMinedAddress(address mined, address deployed);

    /// @notice Mines the salt, deploys the hook and records its address.
    /// @return hook The deployed hook.
    function run() external returns (LowtideHook hook) {
        if (block.chainid != UnichainSepolia.CHAIN_ID) revert WrongChain(block.chainid);
        bytes memory initcode = abi.encodePacked(
            type(LowtideHook).creationCode,
            abi.encode(UnichainSepolia.POOL_MANAGER, UnichainSepolia.POSITION_MANAGER)
        );
        (address mined, bytes32 salt) = _mine(keccak256(initcode));
        uint256 key = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(key);
        console2.log("deployer", deployer);
        console2.log("deployer balance (wei)", deployer.balance);
        if (deployer.balance == 0) revert Unfunded(deployer);

        vm.startBroadcast(key);
        // External call: the canonical CREATE2 deployer takes `salt ++ initcode` and returns the new address.
        (bool ok, bytes memory ret) = UnichainSepolia.CREATE2_DEPLOYER.call(abi.encodePacked(salt, initcode));
        vm.stopBroadcast();

        address deployed = ok && ret.length == 20 ? address(bytes20(ret)) : address(0);
        if (deployed != mined) revert NotAtMinedAddress(mined, deployed);
        hook = LowtideHook(deployed);
        console2.log("LowtideHook", deployed);
        console2.logBytes32(salt);
        vm.writeJson(string.concat("\"", vm.toString(deployed), "\""), UnichainSepolia.DEPLOYMENTS, ".hook");
    }

    /// @notice Finds the first salt whose CREATE2 address carries exactly `FLAGS` and does not start with `0x91`.
    /// @param initcodeHash `keccak256` of the hook's initcode with its constructor arguments.
    /// @return mined The address.
    /// @return salt The salt.
    function _mine(bytes32 initcodeHash) internal pure returns (address mined, bytes32 salt) {
        // Bounded by MAX_SALTS.
        for (uint256 i; i < MAX_SALTS; i++) {
            salt = bytes32(i);
            mined = address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(
                                bytes1(0xff), UnichainSepolia.CREATE2_DEPLOYER, salt, initcodeHash
                            )
                        )
                    )
                )
            );
            if (uint160(mined) & Hooks.ALL_HOOK_MASK != FLAGS) continue;
            if (uint160(mined) >> 152 == SKIPPED_PREFIX) continue;
            return (mined, salt);
        }
        revert NoSaltFound();
    }
}
