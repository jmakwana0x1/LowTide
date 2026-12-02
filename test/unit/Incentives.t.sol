// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ReceiptGatedIncentives} from "../../src/periphery/ReceiptGatedIncentives.sol";
import {Receipt as DepthReceipt} from "../../src/types/LowtideTypes.sol";
import {FeeToken} from "../utils/FeeToken.sol";
import {MockDepthReceipt} from "../utils/MockDepthReceipt.sol";

/// @title IncentivesTest
/// @notice Property E-04 on `ReceiptGatedIncentives` against scripted receipts: a window pays exactly SPEC 10's formula,
///         nothing when it shows a refund, a forfeit, a shortfall withdrawal or a young exit, only to the owner of a settled position
///         with no young liquidity, and never beyond the budget.
/// @dev The consumer's only dependency is `IDepthReceipt` (SPEC 10), so its arithmetic and gating are tested against a
///      scripted provider; the real hook path is `IncentivesHookTest`. Expected payouts are SPEC 10 written out:
///      `floor(rateBid * dBid / 1e18) + floor(rateAsk * dAsk / 1e18)`.
contract IncentivesTest is Test {
    /// @notice The position under test.
    bytes32 internal constant KEY = bytes32(uint256(1));
    /// @notice SPEC 10's rate unit: budget-token units are quoted per this much depth.
    uint256 internal constant RATE_UNIT = 1e18;
    /// @notice Bid rate: 2 budget-token units per `RATE_UNIT` of supplied bid depth.
    uint256 internal constant RATE_BID = 2e18;
    /// @notice Ask rate: 3 budget-token units per `RATE_UNIT` of supplied ask depth.
    uint256 internal constant RATE_ASK = 3e18;
    /// @notice Window length, in blocks.
    uint256 internal constant WINDOW = 10;
    /// @notice A funded budget, in budget-token units.
    uint256 internal constant BUDGET = 1e30;
    /// @notice Supplied depth in a window, per side.
    uint128 internal constant SUPPLIED = 7e20;
    /// @notice Settle with no entry limit.
    uint256 internal constant ALL_ENTRIES = type(uint256).max;
    /// @notice The seven void conditions: refund or forfeit in either currency, shortfall withdrawal on either side, or
    ///         a young exit.
    uint256 internal constant VOID_KINDS = 7;
    /// @notice Most windows a budget fuzz claims.
    uint256 internal constant MAX_WINDOWS = 8;
    /// @notice Largest supplied depth per side per window in the budget fuzz: below `2^128`, as a receipt delta is.
    uint256 internal constant MAX_DEPTH = (1 << 100) - 1;

    /// @notice The scripted receipt provider.
    MockDepthReceipt internal receipts;
    /// @notice The budget token.
    MockERC20 internal token;
    /// @notice The program under test.
    ReceiptGatedIncentives internal program;
    /// @notice The position's owner.
    address internal owner = makeAddr("owner");
    /// @notice An address that owns nothing.
    address internal stranger = makeAddr("stranger");

    /// @notice Deploys the program over scripted receipts, funds it, and registers a settled position.
    function setUp() public {
        receipts = new MockDepthReceipt();
        token = new MockERC20("Budget", "BGT", 18);
        program = new ReceiptGatedIncentives(
            receipts, PoolId.wrap(bytes32(0)), address(token), RATE_BID, RATE_ASK, WINDOW
        );
        token.mint(address(this), BUDGET);
        token.approve(address(program), BUDGET);
        program.fund(BUDGET);
        DepthReceipt memory r;
        receipts.set(KEY, owner, true, r);
        vm.prank(owner);
        program.register(KEY, ALL_ENTRIES);
    }

    /// @notice Property E-04: a clean window pays exactly SPEC 10's formula to the owner; windows with a refund, a
    ///         forfeit or a shortfall withdrawal on either side, or a young exit, each pay zero and start the next
    ///         window.
    function test_E04_gatedByReceipt() public {
        DepthReceipt memory clean = _supplied();
        uint256 expected = RATE_BID * SUPPLIED / RATE_UNIT + RATE_ASK * SUPPLIED / RATE_UNIT;

        uint256 paid = _claimAfterWindow(clean);

        assertEq(paid, expected, "a clean window pays the formula");
        assertEq(token.balanceOf(owner), expected, "to the owner");
        // Receipts only grow (E-01), so each window's receipt builds on the last.
        DepthReceipt memory r = clean;
        for (uint256 kind; kind < VOID_KINDS; kind++) {
            r.suppliedBid += SUPPLIED;
            r.suppliedAsk += SUPPLIED;
            _taint(r, kind);
            assertEq(_claimAfterWindow(r), 0, "a tainted window pays zero");
            assertEq(
                program.registrationOf(KEY).snapshot.suppliedBid, r.suppliedBid, "and starts the next window"
            );
        }
    }

    /// @notice Property E-04: neither registering nor claiming is open to anyone but the owner `IDepthReceipt.ownerOf`
    ///         reports, and a new owner, after a transfer, is.
    function test_E04_onlyOwnerClaims() public {
        receipts.set(KEY, owner, true, _supplied());
        vm.roll(vm.getBlockNumber() + WINDOW);

        vm.prank(stranger);
        vm.expectRevert(ReceiptGatedIncentives.NotPositionOwner.selector);
        program.register(KEY, ALL_ENTRIES);
        vm.prank(stranger);
        vm.expectRevert(ReceiptGatedIncentives.NotPositionOwner.selector);
        program.claimIncentive(KEY, ALL_ENTRIES);
        receipts.set(KEY, stranger, true, _supplied());
        vm.prank(stranger);
        uint256 paid = program.claimIncentive(KEY, ALL_ENTRIES);

        assertGt(paid, 0, "the new owner claims");
        assertEq(token.balanceOf(stranger), paid, "and is paid");
    }

    /// @notice Property E-04: a position still unsettled after settling up to `maxEntries` can neither register nor
    ///         claim.
    function test_E04_requiresSettled() public {
        receipts.set(KEY, owner, false, _supplied());
        vm.roll(vm.getBlockNumber() + WINDOW);

        vm.prank(owner);
        vm.expectRevert(ReceiptGatedIncentives.PositionNotSettled.selector);
        program.claimIncentive(KEY, ALL_ENTRIES);
        vm.prank(owner);
        vm.expectRevert(ReceiptGatedIncentives.PositionNotSettled.selector);
        program.register(KEY, ALL_ENTRIES);
    }

    /// @notice Property E-04: a window cannot be claimed before `windowBlocks`, nor without a registration.
    function test_E04_windowMustElapse() public {
        receipts.set(KEY, owner, true, _supplied());
        uint256 end = vm.getBlockNumber() + WINDOW;

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(ReceiptGatedIncentives.WindowOpen.selector, end));
        program.claimIncentive(KEY, ALL_ENTRIES);
        vm.prank(stranger);
        vm.expectRevert(ReceiptGatedIncentives.NoWindow.selector);
        program.claimIncentive(bytes32(uint256(2)), ALL_ENTRIES);
    }

    /// @notice Property E-04: a claim is refused while the position holds young liquidity, so depth that could still
    ///         exit young into the next window is never paid; once it ages, the claim pays.
    function test_E04_claimRefusedWhileYoung() public {
        receipts.set(KEY, owner, true, _supplied());
        receipts.setYoung(KEY, true);
        vm.roll(vm.getBlockNumber() + WINDOW);

        vm.prank(owner);
        vm.expectRevert(ReceiptGatedIncentives.PositionYoung.selector);
        program.claimIncentive(KEY, ALL_ENTRIES);
        receipts.setYoung(KEY, false);
        vm.prank(owner);
        uint256 paid = program.claimIncentive(KEY, ALL_ENTRIES);

        assertGt(paid, 0, "aged, it pays");
    }

    /// @notice Property E-04: a hostile receipt provider that reports itself as the owner and calls `claimIncentive`
    ///         back from `settle` cannot enter a claim twice: the reentrant call reverts with the guard's error, and so
    ///         does the claim, which pays nothing.
    /// @dev Without the guard the reentrant claim would run inside the outer one and write the window under it.
    function test_E04_providerCannotReenter() public {
        address hostile = address(receipts);
        receipts.set(KEY, hostile, true, _supplied());
        vm.roll(vm.getBlockNumber() + WINDOW);
        receipts.setReentry(address(program), abi.encodeCall(program.claimIncentive, (KEY, ALL_ENTRIES)));

        vm.prank(hostile);
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        program.claimIncentive(KEY, ALL_ENTRIES);

        assertEq(token.balanceOf(hostile), 0, "nothing paid");
    }

    /// @notice Property E-04: `fund` credits what the contract received, so a fee-on-transfer budget token never leaves
    ///         the budget above the balance.
    function test_E04_fundCreditsReceived() public {
        FeeToken fee = new FeeToken();
        ReceiptGatedIncentives p = new ReceiptGatedIncentives(
            receipts, PoolId.wrap(bytes32(0)), address(fee), RATE_BID, RATE_ASK, WINDOW
        );
        fee.mint(address(this), BUDGET);
        fee.approve(address(p), BUDGET);

        p.fund(BUDGET);

        assertEq(p.budget(), fee.balanceOf(address(p)), "budget = what was received");
        assertLt(p.budget(), BUDGET, "premise: the token took its fee");
    }

    /// @notice Property E-04: across any sequence of windows, budgets and supplied depth, the total paid never exceeds
    ///         what was funded, and each claim pays the formula or what is left of the budget, whichever is less.
    /// @dev Domain: budget below 2^96, rates below 2^64, supplied depth per window below 2^100, 1 to 8 windows.
    /// @param budget The funded budget.
    /// @param rateBid The bid rate.
    /// @param rateAsk The ask rate.
    /// @param seed Per-window supplied depth.
    function testFuzz_E04_budgetCap(uint96 budget, uint64 rateBid, uint64 rateAsk, uint256 seed) public {
        ReceiptGatedIncentives p = new ReceiptGatedIncentives(
            receipts, PoolId.wrap(bytes32(0)), address(token), rateBid, rateAsk, WINDOW
        );
        token.mint(address(this), budget);
        token.approve(address(p), budget);
        p.fund(budget);
        DepthReceipt memory r;
        receipts.set(KEY, owner, true, r);
        vm.prank(owner);
        p.register(KEY, ALL_ENTRIES);
        uint256 paid;
        uint256 windows = bound(seed, 1, MAX_WINDOWS);

        for (uint256 i; i < windows; i++) {
            uint256 dBid = bound(uint256(keccak256(abi.encode(seed, i, "b"))), 0, MAX_DEPTH);
            uint256 dAsk = bound(uint256(keccak256(abi.encode(seed, i, "a"))), 0, MAX_DEPTH);
            r.suppliedBid += uint128(dBid);
            r.suppliedAsk += uint128(dAsk);
            receipts.set(KEY, owner, true, r);
            vm.roll(vm.getBlockNumber() + WINDOW);
            uint256 left = p.budget();
            uint256 formula = uint256(rateBid) * dBid / RATE_UNIT + uint256(rateAsk) * dAsk / RATE_UNIT;
            vm.prank(owner);
            uint256 got = p.claimIncentive(KEY, ALL_ENTRIES);
            assertEq(got, formula < left ? formula : left, "formula, capped by the budget");
            paid += got;
        }

        assertLe(paid, budget, "never beyond the budget");
        assertEq(token.balanceOf(address(p)), budget - paid, "custody matches the budget");
    }

    /// @notice A receipt with `SUPPLIED` of depth on each side and nothing else.
    /// @return r The receipt.
    function _supplied() internal pure returns (DepthReceipt memory r) {
        (r.suppliedBid, r.suppliedAsk) = (SUPPLIED, SUPPLIED);
    }

    /// @notice Marks one void condition on a receipt: a refund or forfeit in either currency, a shortfall withdrawal on
    ///         either side, or a young exit.
    /// @param r The receipt, changed in place.
    /// @param kind Which field, 0 to `VOID_KINDS - 1`.
    function _taint(DepthReceipt memory r, uint256 kind) internal pure {
        if (kind == 0) r.refunded0 += 1;
        else if (kind == 1) r.refunded1 += 1;
        else if (kind == 2) r.forfeited0 += 1;
        else if (kind == 3) r.forfeited1 += 1;
        else if (kind == 4) r.withdrawnInShortfallBid += 1;
        else if (kind == 5) r.withdrawnInShortfallAsk += 1;
        else r.youngExits += 1;
    }

    /// @notice Scripts the receipt at a window's end, lets the window elapse, and claims as the owner.
    /// @param r The receipt at the window's end.
    /// @return The amount paid.
    function _claimAfterWindow(DepthReceipt memory r) internal returns (uint256) {
        receipts.set(KEY, owner, true, r);
        vm.roll(vm.getBlockNumber() + WINDOW);
        vm.prank(owner);
        return program.claimIncentive(KEY, ALL_ENTRIES);
    }
}
