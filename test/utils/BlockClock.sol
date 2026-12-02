// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title BlockClock
/// @notice Reads `block.number` in its own call frame, for test code that every engine runs (Foundry, Echidna, Medusa).
/// @dev Under via-IR a `block.number` read can be reused after a roll inside one function, which is why Foundry tests
///      use `vm.getBlockNumber`; Echidna and Medusa do not have that cheatcode. An external call reads the block number
///      fresh on all three, and a separate contract works even from a constructor.
contract BlockClock {
    /// @notice The current block number.
    /// @return The block number.
    function number() external view returns (uint256) {
        return block.number;
    }
}
