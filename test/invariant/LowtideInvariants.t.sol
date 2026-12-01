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

    /// @notice Deploys the handler and targets its eleven actions.
    function setUp() public {
        handler = new LowtideHandler();
        bytes4[] memory selectors = new bytes4[](11);
        selectors[0] = LowtideHandler.swapExactIn.selector;
        selectors[1] = LowtideHandler.swapExactOut.selector;
        selectors[2] = LowtideHandler.addPosition.selector;
        selectors[3] = LowtideHandler.removePosition.selector;
        selectors[4] = LowtideHandler.roll.selector;
        selectors[5] = LowtideHandler.jit.selector;
        selectors[6] = LowtideHandler.settler.selector;
        selectors[7] = LowtideHandler.claimer.selector;
        selectors[8] = LowtideHandler.agedWithdrawer.selector;
        selectors[9] = LowtideHandler.spoofer.selector;
        selectors[10] = LowtideHandler.keeper.selector;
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
    ///         while the ring is active each swap's net input lands in the ring record's `V`. Custody is the fees less
    ///         what claims have paid out.
    /// @dev The handler reads each fee from the rise of the hook's ERC-6909 balance, so the custody lines guard
    ///      against claims moving outside a swap or a claim; the substantive checks are the SPEC 6 fee, `S` and `V`.
    function invariant_C03_custodyMatchesLedger() public view {
        IPoolManager manager = handler.poolManager();
        address hook = handler.hookAddress();
        (Currency c0, Currency c1) = handler.currencies();
        assertEq(handler.ghost_feeMismatches(), 0, "C-03: a fee differs from SPEC 6");
        assertEq(handler.ghost_volumeMismatches(), 0, "C-03: ring V differs from the net input");
        assertEq(handler.ghost_ringFeeMismatches(), 0, "C-03: ring F differs from the fees charged");
        assertEq(
            manager.balanceOf(hook, c0.toId()),
            handler.ghost_fees0() + handler.ghost_taken0() - handler.ghost_claimed0(),
            "C-03: token0 claims != fees + taken - claimed"
        );
        assertEq(
            manager.balanceOf(hook, c1.toId()),
            handler.ghost_fees1() + handler.ghost_taken1() - handler.ghost_claimed1(),
            "C-03: token1 claims != fees + taken - claimed"
        );
        assertEq(
            handler.ghost_closedS0() + handler.ghost_lastS0(),
            handler.ghost_fees0() + handler.ghost_pot0(),
            "C-03: S_bid != fees + refunds + forfeits"
        );
        assertEq(
            handler.ghost_closedS1() + handler.ghost_lastS1(),
            handler.ghost_fees1() + handler.ghost_pot1(),
            "C-03: S_ask != fees + refunds + forfeits"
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

    /// @notice Property D-01, checked after every call without the oracle's `pending`: per currency, what was
    ///         collected covers what was claimed, what is owed and the open block's `S`. The full identity, with
    ///         `pending` and the dust bound, runs in `afterInvariant`.
    function invariant_D01_conservation() public view {
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        assertGe(
            handler.ghost_fees0() + handler.ghost_taken0(),
            handler.ghost_claimed0() + o0 + s0,
            "D-01: token0 paid out more than collected"
        );
        assertGe(
            handler.ghost_fees1() + handler.ghost_taken1(),
            handler.ghost_claimed1() + o1 + s1,
            "D-01: token1 paid out more than collected"
        );
    }

    /// @notice Property D-02, checked after every call without `pending`: the hook's claims in each currency cover what
    ///         is owed and the open block's `S`. The full check, with the oracle's `pending`, runs in `afterInvariant`.
    function invariant_D02_solvency() public view {
        IPoolManager manager = handler.poolManager();
        (Currency c0, Currency c1) = handler.currencies();
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        assertGe(manager.balanceOf(handler.hookAddress(), c0.toId()), o0 + s0, "D-02: token0 claims short");
        assertGe(manager.balanceOf(handler.hookAddress(), c1.toId()), o1 + s1, "D-02: token1 claims short");
    }

    /// @notice Property D-03: liquidity added and removed within one block is never present at an open, so every JIT
    ///         position settles to zero.
    function invariant_D03_presentAtOpen() public view {
        assertEq(handler.ghost_jitEarnings(), 0, "D-03: JIT liquidity earned");
    }

    /// @notice Property D-05: every settlement credited, and every claim paid, exactly what the oracle computes over
    ///         the entries it processed; neither ever reverted.
    function invariant_D05_matchesOracle() public view {
        assertEq(handler.ghost_settleMismatches(), 0, "D-05: settle differs from the oracle");
        assertEq(handler.ghost_claimMismatches(), 0, "D-05: claim differs from owed plus the oracle");
        assertEq(handler.ghost_ledgerReverts(), 0, "D-05: settle or claim reverted");
    }

    /// @notice Property D-07: every add and removal succeeded, whatever entries were left unsettled.
    function invariant_D07_changesNeverWait() public view {
        assertEq(
            handler.ghost_lpFailures(),
            0,
            string.concat("D-07: a liquidity change reverted: ", vm.toString(handler.ghost_lastLpRevert()))
        );
    }

    /// @notice Property X-03: removing liquidity older than `k` blocks never forfeits and never has anything taken.
    function invariant_X03_agedExitsFree() public view {
        assertEq(handler.ghost_agedCharges(), 0, "X-03: an aged exit paid");
    }

    /// @notice Property X-04: `owed` never goes negative: for every position, what it is owed plus what it claimed
    ///         never exceeds its gross earnings, so a forfeit only ever takes back what was earned.
    function invariant_X04_owedNonNegative() public view {
        assertEq(handler.owedOverEarned(), 0, "X-04: owed plus claimed exceeds earnings");
    }

    /// @notice Property X-02: no spoof, alone or split, saved more surcharge than it paid back in refunds and forfeits,
    ///         within one base unit per swap and per part.
    function invariant_X02_spoofNeverProfits() public view {
        assertEq(
            handler.ghost_spoofProfits(),
            0,
            string.concat("X-02: a spoof profited: ", vm.toString(handler.ghost_lastSpoof()))
        );
    }

    /// @notice Property X-06: a spoof split across positions refunds at least the joint share of the whole spoof at its
    ///         block, within one base unit per part.
    function invariant_X06_splitNeverBeatsJoint() public view {
        assertEq(handler.ghost_jointShortfalls(), 0, "X-06: split refunds fell short of the joint share");
    }

    /// @notice Property X-07: the ghost book holds exactly the live, unexpired lots: every tracked tick's `youngNet` and
    ///         the pointer's `active` equal the sums over them.
    function invariant_X07_ghostMatchesLots() public view {
        assertEq(handler.ghostMismatches(), 0, "X-07: the ghost book differs from the unexpired lots");
    }

    /// @notice Property E-01: no receipt field ever decreases.
    function invariant_E01_receiptsMonotone() public view {
        assertEq(handler.ghost_receiptDecreases(), 0, "E-01: a receipt field decreased");
    }

    /// @notice Property E-02: every settlement's supplied bid and ask depth equals the oracle's over the entries it
    ///         processed.
    function invariant_E02_suppliedMatchesOracle() public view {
        assertEq(handler.ghost_suppliedMismatches(), 0, "E-02: supplied differs from the oracle");
    }

    /// @notice Property R-03: within a block, the rate a swap pays is never below the rate the open stored; young exits
    ///         only raise it (SPEC 5.3).
    function invariant_R03_rateNeverFallsInBlock() public view {
        assertEq(handler.ghost_rateFalls(), 0, "R-03: a swap paid less than the open's rate");
    }

    /// @notice Property R-04: an aged withdrawal at an unmoved price never changes a side's rate at the next open,
    ///         before decay.
    function invariant_R04_withdrawalNeverRaisesRate() public view {
        assertEq(handler.ghost_r04Violations(), 0, "R-04: an aged withdrawal changed the rate");
    }

    /// @notice End-state oracles D-01 and D-02, and the call summary.
    /// @dev D-01 (SPEC 7.5): per currency `collected = claimed + owed + pending + open + dust` with
    ///      `0 <= dust <= ` the accumulated bound, where `pending` is the oracle's unsettled earnings of every tracked
    ///      position. D-02: the hook's claims cover `owed + pending + open`. These walk every position over every entry,
    ///      so they run once per run rather than after every call. The constructor's seed swap is surcharged in a
    ///      ring-active block, so every run has a charge and a V check.
    function afterInvariant() public view {
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 p0, uint256 p1) = handler.pendingTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        _assertConserved(
            handler.ghost_fees0() + handler.ghost_taken0(),
            handler.ghost_claimed0(),
            o0,
            p0,
            s0,
            handler.ghost_dustBound0(),
            "0"
        );
        _assertConserved(
            handler.ghost_fees1() + handler.ghost_taken1(),
            handler.ghost_claimed1(),
            o1,
            p1,
            s1,
            handler.ghost_dustBound1(),
            "1"
        );
        IPoolManager manager = handler.poolManager();
        (Currency c0, Currency c1) = handler.currencies();
        assertGe(
            manager.balanceOf(handler.hookAddress(), c0.toId()), o0 + p0 + s0, "D-02: token0 claims short"
        );
        assertGe(
            manager.balanceOf(handler.hookAddress(), c1.toId()), o1 + p1 + s1, "D-02: token1 claims short"
        );
        assertGt(handler.ghost_swaps(), 0, "vacuous: no swaps");
        // The constructor's seed swap is surcharged in a ring-active block, so every run has a charge and a V check.
        assertGt(handler.ghost_charged(), 0, "vacuous: no surcharged swaps");
        assertGt(handler.ghost_volumeChecks(), 0, "vacuous: no swap in a ring-active block");
        assertGt(handler.ghost_adds(), 0, "vacuous: no adds");
        assertGt(handler.ghost_removes(), 0, "vacuous: no removals");
        assertGt(handler.ghost_rolls(), 0, "vacuous: no block rolls");
        assertGt(handler.ghost_spoofs(), 0, "vacuous: no spoofs");
    }

    /// @notice One currency of D-01: the identity holds with `0 <= dust <= bound`.
    /// @param collected Fees minted to the hook.
    /// @param claimed Paid out by claims.
    /// @param owed Owed to positions.
    /// @param pending Unsettled earnings, by the oracle.
    /// @param open The open block's `S`.
    /// @param bound The SPEC 7.5 dust bound.
    /// @param currency "0" or "1", for the message.
    function _assertConserved(
        uint256 collected,
        uint256 claimed,
        uint256 owed,
        uint256 pending,
        uint256 open,
        uint256 bound,
        string memory currency
    ) internal pure {
        uint256 accounted = claimed + owed + pending + open;
        assertGe(collected, accounted, string.concat("D-01: token", currency, " dust below zero"));
        assertLe(
            collected - accounted, bound, string.concat("D-01: token", currency, " dust above the bound")
        );
    }
}
