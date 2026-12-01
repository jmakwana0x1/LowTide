// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ReceiptGatedIncentives} from "../../src/periphery/ReceiptGatedIncentives.sol";
import {Books} from "../utils/Books.sol";

/// @title IncentivesGasTest
/// @notice Property G-01 for `ReceiptGatedIncentives` (SPEC 10): `register` and a paying `claimIncentive` against the
///         real hook, for a settled PositionManager position.
/// @dev Each snapshot wraps exactly one call. Settlement runs before, outside the snapshot, as SPEC 9 asks of callers.
contract IncentivesGasTest is Books {
    /// @notice Window length, in blocks.
    uint256 internal constant WINDOW = 4;
    /// @notice A funded budget, in budget-token units.
    uint256 internal constant BUDGET = 1e30;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "incentives";

    /// @notice The program.
    ReceiptGatedIncentives internal program;
    /// @notice The measured position's key.
    bytes32 internal positionKey;

    /// @notice Registers the default pool on `thinAsk`, adds an aged position, settles it, and deploys a funded program.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        _addPosition(0, BOOK_HALF_WIDTH, 4e23);
        Position memory p = positions[positions.length - 1];
        positionKey = V4Position.calculatePositionKey(address(posm), p.lower, p.upper, bytes32(p.tokenId));
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _swap(bookKey, true, -1e15);
        hook.settle(bookId, positionKey, type(uint256).max);
        MockERC20 budgetToken = new MockERC20("Budget", "BGT", 18);
        program = new ReceiptGatedIncentives(hook, bookId, address(budgetToken), 1e18, 2e18, WINDOW);
        budgetToken.mint(address(this), BUDGET);
        budgetToken.approve(address(program), BUDGET);
        program.fund(BUDGET);
    }

    /// @notice Property G-01: `register` for a settled position.
    function test_G01_register() public {
        vm.startSnapshotGas(GROUP, "register");
        program.register(positionKey, type(uint256).max);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: a paying `claimIncentive` after a window of surcharged ask blocks.
    function test_G01_claimIncentive() public {
        program.register(positionKey, type(uint256).max);
        for (uint256 i; i < WINDOW; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _swap(bookKey, false, -1e21);
        }
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, -1e15);
        hook.settle(bookId, positionKey, type(uint256).max);

        vm.startSnapshotGas(GROUP, "claimIncentive");
        program.claimIncentive(positionKey, type(uint256).max);
        vm.stopSnapshotGas();
    }
}
