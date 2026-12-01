// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @title FeeToken
/// @notice A budget token that burns `FEE_BPS` of every `transferFrom`, for testing that `ReceiptGatedIncentives.fund`
///         credits what it received (SPEC 10).
contract FeeToken is MockERC20 {
    /// @notice The fee burned on each `transferFrom`, in basis points.
    uint256 public constant FEE_BPS = 100;
    /// @notice Basis points in one.
    uint256 internal constant BPS = 10_000;

    /// @notice Deploys an 18-decimal fee token.
    constructor() MockERC20("Fee", "FEE", 18) {}

    /// @notice Moves `amount` less `FEE_BPS` to `to`, burning the fee.
    /// @param from The payer.
    /// @param to The recipient.
    /// @param amount The amount debited from `from`.
    /// @return True.
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 fee = amount * FEE_BPS / BPS;
        super.transferFrom(from, to, amount);
        _burn(to, fee);
        return true;
    }
}
