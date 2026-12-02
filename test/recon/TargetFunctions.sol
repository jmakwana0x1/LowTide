// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseTargetFunctions} from "@chimera/BaseTargetFunctions.sol";

import {Properties} from "./Properties.sol";

/// @title TargetFunctions
/// @notice Every action of the two Foundry handlers, as the Chimera entrypoints Echidna and Medusa call, so a property
///         means the same thing on every engine (TESTING 4.3).
/// @dev Each wrapper forwards its fuzzed arguments unchanged; the handlers `bound` them and count every outcome in the
///      ghost variables the properties read. Wrappers on the main handler snapshot the hook's claims around the call.
abstract contract TargetFunctions is BaseTargetFunctions, Properties {
    /// @notice An exact-input swap.
    /// @param side Odd for a bid-side swap.
    /// @param amount Input, bounded by the handler.
    function handler_swapExactIn(uint256 side, uint256 amount) public updateGhosts {
        handler.swapExactIn(side, amount);
    }

    /// @notice An exact-output swap.
    /// @param side Odd for a bid-side swap.
    /// @param amount Output, bounded by the handler.
    function handler_swapExactOut(uint256 side, uint256 amount) public updateGhosts {
        handler.swapExactOut(side, amount);
    }

    /// @notice An honest add.
    /// @param seed Range and size.
    function handler_addPosition(uint256 seed) public updateGhosts {
        handler.addPosition(seed);
    }

    /// @notice A removal of a live position, young or aged.
    /// @param index Which position.
    function handler_removePosition(uint256 index) public updateGhosts {
        handler.removePosition(index);
    }

    /// @notice Rolls the chain forward.
    /// @param blocks Blocks, bounded by the handler.
    function handler_roll(uint256 blocks) public updateGhosts {
        handler.roll(blocks);
    }

    /// @notice Same-block add and remove around a swap.
    /// @param seed Range, size and swap.
    function handler_jit(uint256 seed) public updateGhosts {
        handler.jit(seed);
    }

    /// @notice Settles a position, paged.
    /// @param seed Which position.
    /// @param page Entries per page.
    function handler_settler(uint256 seed, uint256 page) public updateGhosts {
        handler.settler(seed, page);
    }

    /// @notice Claims a position's earnings.
    /// @param seed Which position.
    function handler_claimer(uint256 seed) public updateGhosts {
        handler.claimer(seed);
    }

    /// @notice An aged withdrawal at an unmoved price.
    /// @param seed Which position and how much.
    function handler_agedWithdrawer(uint256 seed) public updateGhosts {
        handler.agedWithdrawer(seed);
    }

    /// @notice A spoof, alone or split.
    /// @param seed Size, range and timing.
    /// @param split Parts.
    function handler_spoofer(uint256 seed, uint256 split) public updateGhosts {
        handler.spoofer(seed, split);
    }

    /// @notice Expires lots and advances the young pointer.
    /// @param seed How much.
    function handler_keeper(uint256 seed) public updateGhosts {
        handler.keeper(seed);
    }

    /// @notice An add on the open handler's pool.
    /// @param seed Range and size.
    function open_addPosition(uint256 seed) public {
        openHandler.addPosition(seed);
    }

    /// @notice A removal on the open handler's pool.
    /// @param index Which position.
    function open_removePosition(uint256 index) public {
        openHandler.removePosition(index);
    }

    /// @notice A swap on the open handler's pool.
    /// @param zeroForOne Direction.
    /// @param amount Input, bounded by the handler.
    function open_swap(bool zeroForOne, uint256 amount) public {
        openHandler.swap(zeroForOne, amount);
    }

    /// @notice Rolls the chain forward, from the open handler.
    /// @param blocks Blocks, bounded by the handler.
    function open_roll(uint256 blocks) public {
        openHandler.roll(blocks);
    }
}
