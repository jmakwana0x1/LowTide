// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseSetup} from "@chimera/BaseSetup.sol";

import {LowtideHandler} from "../invariant/LowtideHandler.sol";
import {OpenHandler} from "../invariant/OpenHandler.sol";

/// @title Setup
/// @notice Deploys the two Foundry invariant handlers, so Echidna, Medusa and Foundry drive the same actions against
///         the same pools and the same oracle (TESTING 4.3).
/// @dev Each handler's constructor builds its own PoolManager, PositionManager, Permit2 and mined LOWTIDE hook, then
///      registers and seeds its pool, exactly as `LowtideInvariants` and `OpenInvariants` do. The hook's linked
///      libraries are deployed by each engine at the addresses in `echidna.yaml` and `medusa.json`.
abstract contract Setup is BaseSetup {
    /// @notice The main handler: traders, LPs, JIT, spoofers, withdrawers, settlers, claimers and a keeper.
    LowtideHandler internal handler;
    /// @notice The open handler: adds, removals, swaps and rolls around the block open.
    OpenHandler internal openHandler;

    /// @notice Deploys both handlers.
    function setup() internal virtual override {
        handler = new LowtideHandler();
        openHandler = new OpenHandler();
    }
}
