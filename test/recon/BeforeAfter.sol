// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";

import {Setup} from "./Setup.sol";

/// @title BeforeAfter
/// @notice The hook's ERC-6909 claims per currency before and after each target call, for the custody property
///         `property_C03_claimsMoveOnlyByLedger`.
abstract contract BeforeAfter is Setup {
    using CurrencyLibrary for Currency;

    /// @notice One snapshot.
    /// @param claims0 The hook's token0 claims.
    /// @param claims1 The hook's token1 claims.
    /// @param collected0 Fees plus amounts taken from exits, token0, as the handler counts them.
    /// @param collected1 The same, token1.
    /// @param claimed0 Paid out by claims, token0, as the handler counts them.
    /// @param claimed1 The same, token1.
    struct Vars {
        uint256 claims0;
        uint256 claims1;
        uint256 collected0;
        uint256 collected1;
        uint256 claimed0;
        uint256 claimed1;
    }

    /// @notice The snapshot before the current call.
    Vars internal _before;
    /// @notice The snapshot after it.
    Vars internal _after;

    /// @notice Snapshots around a target call.
    modifier updateGhosts() {
        _before = _snapshot();
        _;
        _after = _snapshot();
    }

    /// @notice Reads one snapshot.
    /// @return v The snapshot.
    function _snapshot() internal view returns (Vars memory v) {
        IPoolManager manager = handler.poolManager();
        address hook = handler.hookAddress();
        (Currency c0, Currency c1) = handler.currencies();
        v.claims0 = manager.balanceOf(hook, c0.toId());
        v.claims1 = manager.balanceOf(hook, c1.toId());
        v.collected0 = handler.ghost_fees0() + handler.ghost_taken0();
        v.collected1 = handler.ghost_fees1() + handler.ghost_taken1();
        v.claimed0 = handler.ghost_claimed0();
        v.claimed1 = handler.ghost_claimed1();
    }
}
