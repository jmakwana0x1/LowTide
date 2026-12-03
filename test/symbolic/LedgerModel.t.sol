// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {SymTest} from "halmos-cheatcodes/SymTest.sol";

import {EntryLog} from "../../src/libraries/EntryLog.sol";
import {PositionLedger} from "../../src/libraries/PositionLedger.sol";

/// @title Ledger
/// @notice The ledger half of D-01 as a state machine: each `close` appends one entry with symbolic surcharge `S` and
///         depth `D`, split between two positions whose contributions sum to `D`, and pays each its earning.
/// @dev Uses the hook's own formulas: `EntryLog.entryRate` for `w = floor(S * 2^96 / D)` and `PositionLedger.earning`
///      for `floor(c * w / 2^96)` (SPEC 3 step 1, 7.1, 13). Amounts are 16-bit, as in the other symbolic tests, so
///      the solver closes; they keep `D < 2^96`, the case the dust bound needs, and the handler invariants carry the
///      full domain (D-01, D-05).
contract Ledger {
    /// @notice Surcharge collected over every entry.
    uint256 public totalSurcharge;
    /// @notice Earnings credited over every entry and position.
    uint256 public totalPaid;
    /// @notice Entries closed.
    uint256 public entries;

    /// @notice Closes one entry and credits both positions.
    /// @param surcharge `S`, in the side's input currency.
    /// @param depth `D`, in the same currency; nonzero.
    /// @param c1 The first position's contribution, at most `D`; the second contributes the rest.
    function close(uint16 surcharge, uint16 depth, uint16 c1) external {
        if (depth == 0 || c1 > depth) return;
        uint256 w = EntryLog.entryRate(surcharge, depth);
        totalPaid += PositionLedger.earning(c1, w) + PositionLedger.earning(depth - c1, w);
        totalSurcharge += surcharge;
        entries++;
    }
}

/// @title LedgerModel
/// @notice Halmos invariants of D-01's ledger model: over any sequence of entries, the positions are never paid more
///         than was collected, and the dust left is at most two units per entry, one per position's floor.
/// @dev `make halmos-ledger` (`--match-contract LedgerModel --function invariant_ --invariant-depth 2`). Two
///      positions partition each entry's depth exactly, so the dust bound is tight: `w` floors once and each earning
///      floors once, and `D * floor(S * 2^96 / D) / 2^96 > S - 1` for `D < 2^96`. With 64-bit amounts both
///      invariants timed out (run 46870689288).
contract LedgerModel is SymTest, Test {
    /// @notice The model under test.
    Ledger internal ledger;

    /// @notice Deploys the model and targets it.
    function setUp() public {
        ledger = new Ledger();
        targetContract(address(ledger));
    }

    /// @notice Property D-01, ledger model: earnings never exceed the surcharge collected.
    function invariant_D01_ledgerNeverOverpays() public view {
        assert(ledger.totalPaid() <= ledger.totalSurcharge());
    }

    /// @notice Property D-01, ledger model: the dust is at most two units per entry, one per position.
    function invariant_D01_ledgerDustBounded() public view {
        assert(ledger.totalSurcharge() - ledger.totalPaid() <= 2 * ledger.entries());
    }
}
