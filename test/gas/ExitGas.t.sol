// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Books} from "../utils/Books.sol";

/// @title ExitGasTest
/// @notice Property G-01 for exit pricing (ARCHITECTURE 5, "Removal"): gas snapshots of an aged removal, which credits
///         `W`, and of a young removal, which forfeits over a few surcharged entries.
/// @dev Each snapshot wraps exactly one PositionManager burn, so it includes the PositionManager and the PoolManager.
///      The removal block is opened first by a bid probe in a separate transaction, so the open is not in these rows
///      (it is in `OpenGas`).
contract ExitGasTest is Books {
    /// @notice A surcharged ask swap, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice A bid probe that opens a block without a charge, in token0.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice Liquidity of the measured position, in liquidity units: small enough that the thin ask stays short.
    uint128 internal constant LOT = 4e23;
    /// @notice Surcharged blocks the young position lives through before its removal.
    uint256 internal constant YOUNG_BLOCKS = 3;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "exit";

    /// @notice Registers the default 2% pool on `thinAsk` (short ask) and rolls past the young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
    }

    /// @notice Property G-01: removing an aged position, which accrues its contribution into `W`.
    function test_G01_agedRemoval() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(0, BOOK_HALF_WIDTH, LOT);
        uint256 index = positions.length - 1;
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _swap(bookKey, true, PROBE_IN);

        vm.startSnapshotGas(GROUP, "agedRemoval");
        _removePosition(index);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: removing a young position that earned over `YOUNG_BLOCKS` surcharged entries, which
    ///         forfeits them into this block's `S`.
    function test_G01_youngRemoval() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(0, BOOK_HALF_WIDTH, LOT);
        uint256 index = positions.length - 1;
        for (uint256 i; i < YOUNG_BLOCKS; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _swap(bookKey, false, CHARGED_IN);
        }
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);

        vm.startSnapshotGas(GROUP, "youngRemoval");
        _removePosition(index);
        vm.stopSnapshotGas();
    }
}
