// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MeterHandler} from "./MeterHandler.sol";

/// @title MeterInvariants
/// @notice Property M-04 as a handler invariant: after any sequence of adds, removals, swaps and block changes,
///         the closed-form contributions of every live position never exceed the band depth, and the gap is
///         below `steps + n` (SPEC 4.4).
contract MeterInvariants is Test {
    /// @notice The handler that owns the pool and the book.
    MeterHandler internal handler;

    function setUp() public {
        handler = new MeterHandler();
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = MeterHandler.addPosition.selector;
        selectors[1] = MeterHandler.removePosition.selector;
        selectors[2] = MeterHandler.swap.selector;
        selectors[3] = MeterHandler.roll.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Property M-04: on both sides, `sum c <= D`, and `D - sum c < steps + n` for a walk of at least
    ///         one step.
    function invariant_M04_contributionsNeverExceedDepth() public view {
        _assertGap(true);
        _assertGap(false);
    }

    /// @notice Call summary: the invariant is only meaningful if every action ran.
    function afterInvariant() public view {
        assertGt(handler.ghost_adds(), 0, "vacuous: no adds");
        assertGt(handler.ghost_removes(), 0, "vacuous: no removals");
        assertGt(handler.ghost_swaps(), 0, "vacuous: no swaps");
        assertGt(handler.ghost_rolls(), 0, "vacuous: no block rolls");
    }

    /// @notice Asserts both M-04 inequalities on one side.
    function _assertGap(bool bid) internal view {
        (BandMeter.Walk memory m, uint256 sum, uint256 n) = handler.measure(bid);
        assertTrue(m.reachedPrice, "premise: walk incomplete");
        assertLe(sum, m.depth, "M-04: contributions exceed depth");
        if (m.steps > 0) {
            assertLt(m.depth - sum, m.steps + n, "M-04: gap not below steps + n");
        } else {
            assertEq(m.depth, 0, "empty band with nonzero depth");
            assertEq(sum, 0, "empty band with nonzero contributions");
        }
    }
}
