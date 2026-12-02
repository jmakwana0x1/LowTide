// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ReceiptGatedIncentives} from "../../src/periphery/ReceiptGatedIncentives.sol";
import {Receipt as DepthReceipt} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title IncentivesHookTest
/// @notice Property E-04 end to end on the real hook: an aged PositionManager position supplying ask depth to a short
///         pool is paid SPEC 10's formula on its settled receipt; the payout follows the NFT when it changes hands; a
///         young position that settles and then exits within its window is paid nothing; and a claim settles the
///         position itself, so entries appended after an owner's own settle cannot block it.
/// @dev Expected payouts are SPEC 10 written out over the receipt deltas the hook reports.
contract IncentivesHookTest is Books {
    /// @notice SPEC 10's rate unit: budget-token units are quoted per this much depth.
    uint256 internal constant RATE_UNIT = 1e18;
    /// @notice Bid rate, in budget-token units per `RATE_UNIT` of supplied bid depth.
    uint256 internal constant RATE_BID = 1e18;
    /// @notice Ask rate, in budget-token units per `RATE_UNIT` of supplied ask depth.
    uint256 internal constant RATE_ASK = 2e18;
    /// @notice Window length, in blocks.
    uint256 internal constant WINDOW = 4;
    /// @notice A funded budget, in budget-token units.
    uint256 internal constant BUDGET = 1e30;
    /// @notice Liquidity of the measured position: small enough that the thin ask stays short.
    uint128 internal constant LOT = 4e23;
    /// @notice A surcharged ask swap, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice A bid probe that opens a block, in token0.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice The young lot of the zero-forfeit exit, as a fraction of `LOT`.
    uint256 internal constant YOUNG_FRACTION = 4;
    /// @notice Settle with no entry limit.
    uint256 internal constant ALL_ENTRIES = type(uint256).max;

    /// @notice The budget token.
    MockERC20 internal budgetToken;
    /// @notice The program under test.
    ReceiptGatedIncentives internal program;

    /// @notice Registers the default 2% pool on `thinAsk`, rolls past the young window, and deploys a funded program.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        budgetToken = new MockERC20("Budget", "BGT", 18);
        program = new ReceiptGatedIncentives(hook, bookId, address(budgetToken), RATE_BID, RATE_ASK, WINDOW);
        budgetToken.mint(address(this), BUDGET);
        budgetToken.approve(address(program), BUDGET);
        program.fund(BUDGET);
    }

    /// @notice Property E-04: an aged position supplying ask depth to a short pool is paid exactly the formula on its
    ///         settled receipt's deltas.
    function test_E04_realHookPaysSuppliedDepth() public {
        bytes32 key = _agedRegisteredPosition();
        DepthReceipt memory before = hook.receiptOf(bookId, key);
        _surchargedBlocks(WINDOW);
        _probeAndSettle(key);
        DepthReceipt memory after_ = hook.receiptOf(bookId, key);
        uint256 expected = RATE_BID * (after_.suppliedBid - before.suppliedBid) / RATE_UNIT + RATE_ASK
            * (after_.suppliedAsk - before.suppliedAsk) / RATE_UNIT;

        uint256 paid = program.claimIncentive(key, ALL_ENTRIES);

        assertGt(
            after_.suppliedAsk, before.suppliedAsk, "premise: the position supplied surcharged ask depth"
        );
        assertEq(paid, expected, "the formula on the settled receipt");
    }

    /// @notice Property E-04: once the position's NFT changes hands, its old owner cannot claim and the new one can.
    function test_E04_realHookPayoutFollowsNft() public {
        bytes32 key = _agedRegisteredPosition();
        address buyer = makeAddr("buyer");
        posm.transferFrom(address(this), buyer, positions[positions.length - 1].tokenId);
        _surchargedBlocks(WINDOW);
        _probeAndSettle(key);

        vm.expectRevert(ReceiptGatedIncentives.NotPositionOwner.selector);
        program.claimIncentive(key, ALL_ENTRIES);
        vm.prank(buyer);
        uint256 paid = program.claimIncentive(key, ALL_ENTRIES);

        assertGt(paid, 0, "the NFT's new owner claims the window");
    }

    /// @notice Property E-04: a claim settles the position itself, so a surcharged block between the owner's own
    ///         `settle` and the claim, which appends a new entry, cannot make it revert.
    function test_E04_settlesItselfDespiteNewEntries() public {
        bytes32 key = _agedRegisteredPosition();
        _surchargedBlocks(WINDOW);
        _probeAndSettle(key);
        _surchargedBlocks(1);
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);

        uint256 paid = program.claimIncentive(key, ALL_ENTRIES);

        assertTrue(hook.isSettled(bookId, key), "the claim settled the new entry");
        assertGt(paid, 0, "and paid");
    }

    /// @notice Property E-04: a young position registered while settled, which settles its supplied depth mid-window and
    ///         then exits young, refunding and forfeiting, is paid nothing for that window.
    function test_E04_realYoungExitVoidsWindow() public {
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        ModifyLiquidityParams memory add = ModifyLiquidityParams({
            tickLower: 0, tickUpper: BOOK_HALF_WIDTH, liquidityDelta: int256(uint256(LOT)), salt: 0
        });
        vm.roll(vm.getBlockNumber() + 1);
        router.modifyLiquidity(bookKey, add, "");
        bytes32 key = V4Position.calculatePositionKey(address(router), 0, BOOK_HALF_WIDTH, 0);
        _probeAndSettle(key);
        vm.prank(address(router));
        program.register(key, ALL_ENTRIES);
        _surchargedBlocks(WINDOW);
        // Settle mid-window, so the supplied depth is credited before the young exit: the case a gate must catch.
        _probeAndSettle(key);
        add.liquidityDelta = -add.liquidityDelta;
        vm.roll(vm.getBlockNumber() + 1);
        router.modifyLiquidity(bookKey, add, "");
        _probeAndSettle(key);
        DepthReceipt memory r = hook.receiptOf(bookId, key);

        vm.prank(address(router));
        uint256 paid = program.claimIncentive(key, ALL_ENTRIES);

        assertGt(r.refunded1 + r.forfeited1, 0, "premise: the young exit paid back");
        assertGt(r.suppliedAsk, 0, "premise: it supplied depth in the window");
        assertEq(paid, 0, "a window with a refund or forfeit pays nothing");
    }

    /// @notice Property E-04: a young exit whose forfeit and refund are both zero still counts in `youngExits`, and voids
    ///         the window it falls in.
    /// @dev An aged direct position supplies surcharged ask depth and settles; then it adds a lot and removes exactly
    ///      that lot in the next block, with no surcharged block between, so the young exit pays nothing back.
    function test_E04_youngExitCounted() public {
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        ModifyLiquidityParams memory add = ModifyLiquidityParams({
            tickLower: 0, tickUpper: BOOK_HALF_WIDTH, liquidityDelta: int256(uint256(LOT)), salt: 0
        });
        router.modifyLiquidity(bookKey, add, "");
        bytes32 key = V4Position.calculatePositionKey(address(router), 0, BOOK_HALF_WIDTH, 0);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _probeAndSettle(key);
        vm.prank(address(router));
        program.register(key, ALL_ENTRIES);
        _surchargedBlocks(WINDOW);
        _probeAndSettle(key);
        DepthReceipt memory before = hook.receiptOf(bookId, key);
        add.liquidityDelta = int256(uint256(LOT / YOUNG_FRACTION));
        router.modifyLiquidity(bookKey, add, "");
        vm.roll(vm.getBlockNumber() + 1);

        add.liquidityDelta = -add.liquidityDelta;
        router.modifyLiquidity(bookKey, add, "");

        DepthReceipt memory r = hook.receiptOf(bookId, key);
        assertEq(r.youngExits, before.youngExits + 1, "the young exit is counted");
        assertEq(r.refunded1 + r.forfeited1 + r.refunded0 + r.forfeited0, 0, "premise: it paid nothing back");
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS);
        _probeAndSettle(key);
        vm.prank(address(router));
        uint256 paid = program.claimIncentive(key, ALL_ENTRIES);
        assertGt(hook.receiptOf(bookId, key).suppliedAsk, 0, "premise: it supplied depth in the window");
        assertEq(paid, 0, "a window with a young exit pays nothing");
    }

    /// @notice Adds an ask-side PositionManager position, ages it past `k`, settles it, and registers it.
    /// @return key The position's v4 key.
    function _agedRegisteredPosition() internal returns (bytes32 key) {
        _addPosition(0, BOOK_HALF_WIDTH, LOT);
        Position memory p = positions[positions.length - 1];
        key = V4Position.calculatePositionKey(address(posm), p.lower, p.upper, bytes32(p.tokenId));
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _probeAndSettle(key);
        program.register(key, ALL_ENTRIES);
    }

    /// @notice Opens a new block with a bid probe and settles the position fully, so its receipt is current.
    /// @param key The v4 position key.
    function _probeAndSettle(bytes32 key) internal {
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);
        hook.settle(bookId, key, ALL_ENTRIES);
    }

    /// @notice `n` blocks, each with a surcharged ask swap.
    /// @param n Blocks.
    function _surchargedBlocks(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _swap(bookKey, false, CHARGED_IN);
        }
    }
}
