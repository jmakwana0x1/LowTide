// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FoundryAsserts} from "@chimera/FoundryAsserts.sol";

import {TargetFunctions} from "./TargetFunctions.sol";

/// @title CryticToFoundry
/// @notice The Chimera suite under Foundry: the same target functions and properties Echidna and Medusa run, as
///         Foundry invariants, so a fuzzer's counterexample replays locally as a Foundry test (TESTING 4.3).
/// @dev `forge test --match-contract CryticToFoundry`. The targets are the Chimera wrappers only; each `invariant_`
///      runs its property after every call, and `afterInvariant` repeats the Foundry suites' vacuity checks.
contract CryticToFoundry is TargetFunctions, FoundryAsserts {
    /// @notice Deploys the handlers and targets the fifteen wrappers.
    function setUp() public {
        setup();
        bytes4[] memory selectors = new bytes4[](15);
        selectors[0] = this.handler_swapExactIn.selector;
        selectors[1] = this.handler_swapExactOut.selector;
        selectors[2] = this.handler_addPosition.selector;
        selectors[3] = this.handler_removePosition.selector;
        selectors[4] = this.handler_roll.selector;
        selectors[5] = this.handler_jit.selector;
        selectors[6] = this.handler_settler.selector;
        selectors[7] = this.handler_claimer.selector;
        selectors[8] = this.handler_agedWithdrawer.selector;
        selectors[9] = this.handler_spoofer.selector;
        selectors[10] = this.handler_keeper.selector;
        selectors[11] = this.open_addPosition.selector;
        selectors[12] = this.open_removePosition.selector;
        selectors[13] = this.open_swap.selector;
        selectors[14] = this.open_roll.selector;
        targetSelector(FuzzSelector({addr: address(this), selectors: selectors}));
        targetContract(address(this));
    }

    /// @notice Property C-01 on the Chimera suite.
    function invariant_C01_onlyShortSidePays() public {
        property_C01_onlyShortSidePays();
    }

    /// @notice Property C-03 on the Chimera suite.
    function invariant_C03_custodyMatchesLedger() public {
        property_C03_custodyMatchesLedger();
        property_C03_claimsMoveOnlyByLedger();
    }

    /// @notice Property C-05 on the Chimera suite.
    function invariant_C05_noHookReverts() public {
        property_C05_noHookReverts();
    }

    /// @notice Property D-01 on the Chimera suite, per call.
    function invariant_D01_conservation() public {
        property_D01_conservation();
    }

    /// @notice Property D-03 on the Chimera suite.
    function invariant_D03_presentAtOpen() public {
        property_D03_presentAtOpen();
    }

    /// @notice Property D-05 on the Chimera suite.
    function invariant_D05_matchesOracle() public {
        property_D05_matchesOracle();
    }

    /// @notice Property D-07 on the Chimera suite.
    function invariant_D07_changesNeverWait() public {
        property_D07_changesNeverWait();
    }

    /// @notice Property E-01 on the Chimera suite.
    function invariant_E01_receiptsMonotone() public {
        property_E01_receiptsMonotone();
    }

    /// @notice Property E-02 on the Chimera suite.
    function invariant_E02_suppliedMatchesOracle() public {
        property_E02_suppliedMatchesOracle();
    }

    /// @notice Property R-03 on the Chimera suite: both handlers' forms.
    function invariant_R03_rateFixed() public {
        property_R03_rateNeverFallsInBlock();
        property_R03_rateFixedPerBlock();
    }

    /// @notice Property R-04 on the Chimera suite.
    function invariant_R04_withdrawalNeverRaisesRate() public {
        property_R04_withdrawalNeverRaisesRate();
    }

    /// @notice Property R-07 on the Chimera suite.
    function invariant_R07_openIsFirstCall() public {
        property_R07_openIsFirstCall();
    }

    /// @notice Property X-02 on the Chimera suite.
    function invariant_X02_spoofNeverProfits() public {
        property_X02_spoofNeverProfits();
    }

    /// @notice Property X-03 on the Chimera suite.
    function invariant_X03_agedExitsFree() public {
        property_X03_agedExitsFree();
    }

    /// @notice Property X-04 on the Chimera suite.
    function invariant_X04_owedNonNegative() public {
        property_X04_owedNonNegative();
    }

    /// @notice Property X-06 on the Chimera suite.
    function invariant_X06_splitNeverBeatsJoint() public {
        property_X06_splitNeverBeatsJoint();
    }

    /// @notice Property X-07 on the Chimera suite.
    function invariant_X07_ghostMatchesLots() public {
        property_X07_ghostMatchesLots();
    }

    /// @notice Property R-04: Medusa's counterexample from CI run 46917207242, replayed call by call at the blocks and
    ///         times Medusa used: an aged withdrawal after a swap must leave each side's rate as the open stored it.
    function test_R04_medusaCounterexample() public {
        vm.roll(135);
        vm.warp(135);
        handler_agedWithdrawer(
            11_400_479_130_737_322_469_691_070_544_431_162_237_420_592_496_467_747_431_753_093_397_967_425
        );
        vm.roll(4423);
        vm.warp(5232);
        handler_removePosition(
            46_613_245_021_290_942_636_139_607_014_309_966_340_943_317_458_576_048_386_711_088_497_371_680
        );
        handler_addPosition(
            4_645_431_516_784_219_553_318_146_287_820_335_666_355_275_054_768_662_858_475_133_455_915_113_320
        );
        vm.roll(4550);
        vm.warp(5363);
        handler_swapExactIn(
            40_234_219_431_875_033_095_186_627_365_686_826_925_865_655_848_047_388_750_031_258_696_140_223_311_733,
            3
        );
        vm.roll(4551);
        handler_agedWithdrawer(
            674_466_718_939_159_780_773_511_075_549_150_502_754_287_972_057_920_112_343_386_091_645_952_888_671
        );

        property_R04_withdrawalNeverRaisesRate();
    }

    /// @notice End-state D-01 with its dust bound and D-02 with the oracle's pending, then the vacuity checks.
    function afterInvariant() public {
        property_D01_conservationWithDust();
        property_D02_solvency();
        assertGt(handler.ghost_swaps(), 0, "vacuous: no swaps");
        assertGt(handler.ghost_charged(), 0, "vacuous: no surcharged swaps");
        assertGt(handler.ghost_adds(), 0, "vacuous: no adds");
        assertGt(handler.ghost_rolls(), 0, "vacuous: no block rolls");
    }
}
