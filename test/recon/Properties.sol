// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Asserts} from "@chimera/Asserts.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";

import {
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_PROVEN_ASK,
    FLAG_PROVEN_BID,
    OpenState
} from "../../src/types/LowtideTypes.sol";
import {BeforeAfter} from "./BeforeAfter.sol";

/// @title Properties
/// @notice The Foundry handler invariants of `LowtideInvariants` and `OpenInvariants`, restated as Chimera properties
///         under the same IDs, so each property means the same thing on Foundry, Echidna and Medusa (TESTING 4.3).
/// @dev Every property reads the handlers' ghost counters and the hook's state and asserts through Chimera's
///      `Asserts`, which each engine implements. No property uses a cheatcode. Echidna and Medusa run in assertion
///      mode and call these as targets between actions; `CryticToFoundry` wraps each one as a Foundry `invariant_`.
abstract contract Properties is BeforeAfter, Asserts {
    using CurrencyLibrary for Currency;

    /// @notice Property C-01: no zero-rate side was charged, and every positive-rate side whose fee is not waived paid.
    function property_C01_onlyShortSidePays() public {
        eq(handler.ghost_wrongCharges(), 0, "C-01: a zero-rate side was charged");
        eq(handler.ghost_missedCharges(), 0, "C-01: a positive-rate side went uncharged");
    }

    /// @notice Property C-03: every fee is SPEC 6's, `S` and `V` match the fees and net inputs, and the hook's claims
    ///         equal what it collected less what claims paid.
    function property_C03_custodyMatchesLedger() public {
        IPoolManager manager = handler.poolManager();
        address hook = handler.hookAddress();
        (Currency c0, Currency c1) = handler.currencies();
        eq(handler.ghost_feeMismatches(), 0, "C-03: a fee differs from SPEC 6");
        eq(handler.ghost_volumeMismatches(), 0, "C-03: ring V differs from the net input");
        eq(handler.ghost_ringFeeMismatches(), 0, "C-03: ring F differs from the fees charged");
        eq(
            manager.balanceOf(hook, c0.toId()),
            handler.ghost_fees0() + handler.ghost_taken0() - handler.ghost_claimed0(),
            "C-03: token0 claims != fees + taken - claimed"
        );
        eq(
            manager.balanceOf(hook, c1.toId()),
            handler.ghost_fees1() + handler.ghost_taken1() - handler.ghost_claimed1(),
            "C-03: token1 claims != fees + taken - claimed"
        );
        eq(
            handler.ghost_closedS0() + handler.ghost_lastS0(),
            handler.ghost_fees0() + handler.ghost_pot0(),
            "C-03: S_bid != fees + refunds + forfeits"
        );
        eq(
            handler.ghost_closedS1() + handler.ghost_lastS1(),
            handler.ghost_fees1() + handler.ghost_pot1(),
            "C-03: S_ask != fees + refunds + forfeits"
        );
    }

    /// @notice Property C-03, per call: across the last target call the hook's claims moved by exactly what it
    ///         collected less what claims paid out.
    function property_C03_claimsMoveOnlyByLedger() public {
        eq(
            _after.claims0 + _after.claimed0 + _before.collected0,
            _before.claims0 + _before.claimed0 + _after.collected0,
            "C-03: token0 claims moved outside the ledger"
        );
        eq(
            _after.claims1 + _after.claimed1 + _before.collected1,
            _before.claims1 + _before.claimed1 + _after.collected1,
            "C-03: token1 claims moved outside the ledger"
        );
    }

    /// @notice Property C-05: no swap reverted inside the hook or against a hook delta.
    function property_C05_noHookReverts() public {
        eq(handler.ghost_hookReverts(), 0, "C-05: the hook made a swap revert");
    }

    /// @notice Property D-01, per call: what was collected covers what was claimed, what is owed and the open `S`.
    function property_D01_conservation() public {
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        gte(
            handler.ghost_fees0() + handler.ghost_taken0(),
            handler.ghost_claimed0() + o0 + s0,
            "D-01: token0 paid out more than collected"
        );
        gte(
            handler.ghost_fees1() + handler.ghost_taken1(),
            handler.ghost_claimed1() + o1 + s1,
            "D-01: token1 paid out more than collected"
        );
    }

    /// @notice Property D-01 in full (SPEC 7.5): per currency `collected = claimed + owed + pending + open + dust` with
    ///         `0 <= dust <=` the accumulated bound, `pending` from the oracle over every tracked position.
    function property_D01_conservationWithDust() public {
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 p0, uint256 p1) = handler.pendingTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        _conserved(
            handler.ghost_fees0() + handler.ghost_taken0(),
            handler.ghost_claimed0() + o0 + p0 + s0,
            handler.ghost_dustBound0(),
            "D-01: token0 dust out of bounds"
        );
        _conserved(
            handler.ghost_fees1() + handler.ghost_taken1(),
            handler.ghost_claimed1() + o1 + p1 + s1,
            handler.ghost_dustBound1(),
            "D-01: token1 dust out of bounds"
        );
    }

    /// @notice Property D-02: the hook's claims cover what is owed, what is pending by the oracle, and the open `S`.
    function property_D02_solvency() public {
        IPoolManager manager = handler.poolManager();
        (Currency c0, Currency c1) = handler.currencies();
        (uint256 o0, uint256 o1) = handler.owedTotals();
        (uint256 p0, uint256 p1) = handler.pendingTotals();
        (uint256 s0, uint256 s1) = handler.openSurcharge();
        gte(manager.balanceOf(handler.hookAddress(), c0.toId()), o0 + p0 + s0, "D-02: token0 claims short");
        gte(manager.balanceOf(handler.hookAddress(), c1.toId()), o1 + p1 + s1, "D-02: token1 claims short");
    }

    /// @notice Property D-03: liquidity added and removed within one block earns nothing.
    function property_D03_presentAtOpen() public {
        eq(handler.ghost_jitEarnings(), 0, "D-03: JIT liquidity earned");
    }

    /// @notice Property D-05: every settlement and claim matched the oracle, and none reverted.
    function property_D05_matchesOracle() public {
        eq(handler.ghost_settleMismatches(), 0, "D-05: settle differs from the oracle");
        eq(handler.ghost_claimMismatches(), 0, "D-05: claim differs from owed plus the oracle");
        eq(handler.ghost_ledgerReverts(), 0, "D-05: settle or claim reverted");
    }

    /// @notice Property D-07: every add and removal succeeded, whatever entries were left unsettled.
    function property_D07_changesNeverWait() public {
        eq(handler.ghost_lpFailures(), 0, "D-07: a liquidity change reverted");
    }

    /// @notice Property E-01: no receipt field ever decreases.
    function property_E01_receiptsMonotone() public {
        eq(handler.ghost_receiptDecreases(), 0, "E-01: a receipt field decreased");
    }

    /// @notice Property E-02: every settlement's supplied depth matched the oracle.
    function property_E02_suppliedMatchesOracle() public {
        eq(handler.ghost_suppliedMismatches(), 0, "E-02: supplied differs from the oracle");
    }

    /// @notice Property R-03: within a block, the rate a swap pays is never below the open's.
    function property_R03_rateNeverFallsInBlock() public {
        eq(handler.ghost_rateFalls(), 0, "R-03: a swap paid less than the open's rate");
    }

    /// @notice Property R-03: the open's measurement never changes within its block.
    function property_R03_rateFixedPerBlock() public {
        if (openHandler.ghost_opens() == 0) return;
        OpenState memory o = openHandler.currentOpen();
        t(
            openHandler.measurementHash(o) == openHandler.ghost_firstOpenHash(),
            "R-03: open changed within its block"
        );
    }

    /// @notice Property R-04: an aged withdrawal at an unmoved price never changes the next open's rate, before decay.
    function property_R04_withdrawalNeverRaisesRate() public {
        eq(handler.ghost_r04Violations(), 0, "R-04: an aged withdrawal changed the rate");
    }

    /// @notice Property R-07: every hook call opens its block first, and an exact side's depth equals the full walk.
    function property_R07_openIsFirstCall() public {
        eq(openHandler.ghost_missedOpens(), 0, "R-07: a hook call left its block unopened");
        if (openHandler.ghost_opens() == 0) return;
        OpenState memory o = openHandler.currentOpen();
        eq(o.blockNumber, openHandler.ghost_expectedBlock(), "R-07: open from an unexpected block");
        _side(o.flags, FLAG_EXACT_BID, FLAG_PROVEN_BID, o.depthBid, openHandler.ghost_fullDepthBid());
        _side(o.flags, FLAG_EXACT_ASK, FLAG_PROVEN_ASK, o.depthAsk, openHandler.ghost_fullDepthAsk());
    }

    /// @notice Property X-02: no spoof saved more surcharge than it paid back, within rounding.
    function property_X02_spoofNeverProfits() public {
        eq(handler.ghost_spoofProfits(), 0, "X-02: a spoof profited");
    }

    /// @notice Property X-03: an aged exit never pays.
    function property_X03_agedExitsFree() public {
        eq(handler.ghost_agedCharges(), 0, "X-03: an aged exit paid");
    }

    /// @notice Property X-04: owed plus claimed never exceeds gross earnings.
    function property_X04_owedNonNegative() public {
        eq(handler.owedOverEarned(), 0, "X-04: owed plus claimed exceeds earnings");
    }

    /// @notice Property X-06: a split spoof refunds at least the joint share, within rounding.
    function property_X06_splitNeverBeatsJoint() public {
        eq(handler.ghost_jointShortfalls(), 0, "X-06: split refunds fell short of the joint share");
    }

    /// @notice Property X-07: the ghost book holds exactly the live, unexpired lots.
    function property_X07_ghostMatchesLots() public {
        eq(handler.ghostMismatches(), 0, "X-07: the ghost book differs from the unexpired lots");
    }

    /// @notice One currency of D-01: `collected >= accounted` and `collected - accounted <= bound`.
    /// @param collected Collected, in the currency.
    /// @param accounted Claimed, owed, pending and open, in the currency.
    /// @param bound The SPEC 7.5 dust bound.
    /// @param reason The failure message.
    function _conserved(uint256 collected, uint256 accounted, uint256 bound, string memory reason) internal {
        gte(collected, accounted, reason);
        if (collected >= accounted) lte(collected - accounted, bound, reason);
    }

    /// @notice One side of R-07: a registered walk is exact or proven; an exact depth equals the full walk, a proven
    ///         one is at most it.
    /// @param flags The open's flags.
    /// @param exactBit The side's exact flag.
    /// @param provenBit The side's proven flag.
    /// @param depth The stored depth.
    /// @param full The full walk's depth.
    function _side(uint8 flags, uint8 exactBit, uint8 provenBit, uint256 depth, uint256 full) internal {
        bool exact = flags & exactBit != 0;
        t(exact != (flags & provenBit != 0), "R-07: a registered walk is either exact or proven");
        if (exact) eq(depth, full, "R-07: exact depth differs from the full walk");
        else lte(depth, full, "R-07: early-stopped depth exceeds the full walk");
    }
}
