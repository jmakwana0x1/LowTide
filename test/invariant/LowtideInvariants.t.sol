// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {Test} from "forge-std/Test.sol";

import {LowtideHandler} from "./LowtideHandler.sol";

/// @title LowtideInvariants
/// @notice Properties C-01, C-03 and C-05 as handler invariants over traders, a clock and LPs (SPEC 6): only a short
///         side pays, every fee is the SPEC 6 fee and lands in the hook's ERC-6909 claims and in `S`, and the hook
///         never makes a swap revert.
contract LowtideInvariants is Test {
    using CurrencyLibrary for Currency;

    /// @notice The handler that owns the pool, the book and the traders.
    LowtideHandler internal handler;

    /// @notice Deploys the handler and targets its five actions.
    function setUp() public {
        handler = new LowtideHandler();
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = LowtideHandler.swapExactIn.selector;
        selectors[1] = LowtideHandler.swapExactOut.selector;
        selectors[2] = LowtideHandler.addPosition.selector;
        selectors[3] = LowtideHandler.removePosition.selector;
        selectors[4] = LowtideHandler.roll.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Property C-01: no swap on a zero-rate side was charged, and every swap on a positive-rate side whose
    ///         fee is not waived paid one.
    function invariant_C01_onlyShortSidePays() public view {
        assertEq(handler.ghost_wrongCharges(), 0, "C-01: a zero-rate side was charged");
        assertEq(handler.ghost_missedCharges(), 0, "C-01: a positive-rate side went uncharged");
    }

    /// @notice Property C-03: every fee equals SPEC 6.1 or 6.2; the fees equal the sum of `S` over every block; and
    ///         while the ring is active each swap's net input lands in the ring record's `V`. No claim leaves before P4.
    /// @dev The handler reads each fee from the rise of the hook's ERC-6909 balance, so the claims-equal-fees lines
    ///      only guard against claims moving outside a swap; the substantive checks are the SPEC 6 fee, `S` and `V`.
    function invariant_C03_custodyMatchesLedger() public view {
        IPoolManager manager = handler.poolManager();
        address hook = handler.hookAddress();
        (Currency c0, Currency c1) = handler.currencies();
        assertEq(handler.ghost_feeMismatches(), 0, "C-03: a fee differs from SPEC 6");
        assertEq(handler.ghost_volumeMismatches(), 0, "C-03: ring V differs from the net input");
        assertEq(manager.balanceOf(hook, c0.toId()), handler.ghost_fees0(), "C-03: token0 claims != fees");
        assertEq(manager.balanceOf(hook, c1.toId()), handler.ghost_fees1(), "C-03: token1 claims != fees");
        assertEq(
            handler.ghost_closedS0() + handler.ghost_lastS0(), handler.ghost_fees0(), "C-03: S_bid != fees"
        );
        assertEq(
            handler.ghost_closedS1() + handler.ghost_lastS1(), handler.ghost_fees1(), "C-03: S_ask != fees"
        );
    }

    /// @notice Property C-05: no swap reverted inside the hook or against a hook delta.
    function invariant_C05_noHookReverts() public view {
        assertEq(
            handler.ghost_hookReverts(),
            0,
            string.concat("C-05: the hook made a swap revert: ", vm.toString(handler.ghost_lastHookRevert()))
        );
    }

    /// @notice Call summary: the invariants are only meaningful if swaps of both kinds, charges, LP actions and
    ///         block changes all happened.
    function afterInvariant() public view {
        assertGt(handler.ghost_swaps(), 0, "vacuous: no swaps");
        // The constructor's seed swap is surcharged in a ring-active block, so every run has a charge and a V check.
        assertGt(handler.ghost_charged(), 0, "vacuous: no surcharged swaps");
        assertGt(handler.ghost_volumeChecks(), 0, "vacuous: no swap in a ring-active block");
        assertGt(handler.ghost_adds(), 0, "vacuous: no adds");
        assertGt(handler.ghost_removes(), 0, "vacuous: no removals");
        assertGt(handler.ghost_rolls(), 0, "vacuous: no block rolls");
    }
}
