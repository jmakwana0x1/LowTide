// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @title ReentrantToken
/// @notice A test ERC-20 that, once armed, calls a target during its next `transfer` and records the outcome, so a
///         test can attempt to re-enter `claim` from inside the payout (property S-05).
/// @dev The re-entry's result is caught and stored rather than bubbled, so the outer call completes and the test
///      reads why the inner one failed.
contract ReentrantToken is MockERC20 {
    /// @notice Contract the next transfer calls.
    address public target;
    /// @notice Calldata of that call.
    bytes public payload;
    /// @notice Whether the last re-entry attempt succeeded.
    bool public reentrySucceeded;
    /// @notice Revert data of the last re-entry attempt.
    bytes public reentryError;
    /// @notice Whether a re-entry was attempted since arming.
    bool public reentryAttempted;

    /// @notice Deploys an 18-decimal token named Reentrant.
    constructor() MockERC20("Reentrant", "RE", 18) {}

    /// @notice Arms the token: its next `transfer` calls `target_` with `payload_` first.
    /// @param target_ The contract to call.
    /// @param payload_ The calldata.
    function arm(address target_, bytes calldata payload_) external {
        (target, payload) = (target_, payload_);
    }

    /// @notice Transfers, after making the armed call once.
    /// @param to Recipient.
    /// @param amount Amount, in token units.
    /// @return Whether the transfer succeeded.
    function transfer(address to, uint256 amount) public override returns (bool) {
        if (target != address(0)) {
            address t = target;
            target = address(0);
            reentryAttempted = true;
            (reentrySucceeded, reentryError) = t.call(payload);
        }
        return super.transfer(to, amount);
    }
}
