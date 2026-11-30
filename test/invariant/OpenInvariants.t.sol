// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_PROVEN_ASK,
    FLAG_PROVEN_BID,
    OpenState
} from "../../src/types/LowtideTypes.sol";
import {OpenHandler} from "./OpenHandler.sol";

/// @title OpenInvariants
/// @notice Properties R-03, R-07 and M-07 as handler invariants: after any sequence of adds, removals, swaps and
///         block changes, the stored open is the measurement of the book before the block's first call, priced
///         as the full walk would price it, and nothing later in the block changes it (SPEC 3, 5).
contract OpenInvariants is Test {
    /// @notice The handler that owns the pool and the book.
    OpenHandler internal handler;

    /// @notice Deploys the handler and targets its four actions.
    function setUp() public {
        handler = new OpenHandler();
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = OpenHandler.addPosition.selector;
        selectors[1] = OpenHandler.removePosition.selector;
        selectors[2] = OpenHandler.swap.selector;
        selectors[3] = OpenHandler.roll.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Property R-07: the latest open measured the book as it stood before its block's first call: an
    ///         exact side equals the full-walk depth, an early-stopped side never exceeds it.
    function invariant_R07_openIsFirstCall() public view {
        assertEq(handler.ghost_missedOpens(), 0, "a hook call left its block unopened");
        OpenState memory o = handler.currentOpen();
        // The constructor's setup adds open block 1 before the handler tracks anything; check from its first open.
        if (handler.ghost_opens() == 0) return;
        assertEq(o.blockNumber, handler.ghost_expectedBlock(), "open from an unexpected block");
        _assertSide(o.flags, FLAG_EXACT_BID, FLAG_PROVEN_BID, o.depthBid, handler.ghost_fullDepthBid());
        _assertSide(o.flags, FLAG_EXACT_ASK, FLAG_PROVEN_ASK, o.depthAsk, handler.ghost_fullDepthAsk());
    }

    /// @notice Property R-03: every later call in the block sees exactly the measurement and rates stored at its first
    ///         call; only `S` grows, with each surcharged swap and forfeit, and `X`, with each young exit (SPEC 6.3,
    ///         8.2).
    function invariant_R03_rateFixedPerBlock() public view {
        OpenState memory o = handler.currentOpen();
        // The constructor's setup adds open block 1 before the handler tracks anything; check from its first open.
        if (handler.ghost_opens() == 0) return;
        assertEq(handler.measurementHash(o), handler.ghost_firstOpenHash(), "open changed within its block");
    }

    /// @notice Property M-07: the stored rates equal the SPEC 5.3 rates of the full walk, whether the open
    ///         walked `FULL` or stopped early; a side that stopped early has full-walk rate zero.
    function invariant_M07_earlyStopNeverChangesRate() public view {
        OpenState memory o = handler.currentOpen();
        // The constructor's setup adds open block 1 before the handler tracks anything; check from its first open.
        if (handler.ghost_opens() == 0) return;
        assertEq(o.rateBid, handler.ghost_fullRateBid(), "bid rate differs from the full walk");
        assertEq(o.rateAsk, handler.ghost_fullRateAsk(), "ask rate differs from the full walk");
        if (o.flags & FLAG_PROVEN_BID != 0) {
            assertEq(handler.ghost_fullRateBid(), 0, "bid stop without proof");
        }
        if (o.flags & FLAG_PROVEN_ASK != 0) {
            assertEq(handler.ghost_fullRateAsk(), 0, "ask stop without proof");
        }
    }

    /// @notice Call summary: the invariants are only meaningful if every action ran and opens happened.
    function afterInvariant() public view {
        assertGt(handler.ghost_adds(), 0, "vacuous: no adds");
        assertGt(handler.ghost_removes(), 0, "vacuous: no removals");
        assertGt(handler.ghost_swaps(), 0, "vacuous: no swaps");
        assertGt(handler.ghost_rolls(), 0, "vacuous: no block rolls");
        assertGt(handler.ghost_opens(), 0, "vacuous: no opens");
    }

    /// @notice Asserts one side of R-07: exactly one of exact or proven is set on a registered pool, an exact
    ///         depth equals the full walk, and a proven depth is a lower bound of it.
    /// @param flags The open's flags.
    /// @param exactBit The side's exact flag.
    /// @param provenBit The side's proven flag.
    /// @param depth The stored depth, in the side's input currency.
    /// @param full The full-walk depth before the first call, in the same currency.
    function _assertSide(uint8 flags, uint8 exactBit, uint8 provenBit, uint256 depth, uint256 full)
        internal
        pure
    {
        bool exact = flags & exactBit != 0;
        bool proven = flags & provenBit != 0;
        assertTrue(exact != proven, "a registered walk is either exact or proven");
        if (exact) assertEq(depth, full, "exact depth differs from the full walk");
        else assertLe(depth, full, "early-stopped depth exceeds the full walk");
    }
}
