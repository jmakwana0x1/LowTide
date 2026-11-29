// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Books} from "../utils/Books.sol";

/// @title SwapGasTest
/// @notice Property G-01 for collection (ARCHITECTURE 5, "Surcharged swap"): gas snapshots of a surcharged swap,
///         exact input and exact output, and of an uncharged swap on the healthy side, each a later swap in a block
///         already opened.
/// @dev Each snapshot wraps exactly one `PoolSwapTest.swap`, so it includes the router and the PoolManager. The
///      block's first swap runs in `setUp`, a separate transaction, so the open is not in these rows (it is in
///      `OpenGas`) and the hook's storage starts cold, as in production. The first surcharged swap of a block pays
///      the zero-to-nonzero writes of `S` and of the hook's first claims in that currency;
///      `surchargedExactInSecond` measures a steady-state surcharged swap after them.
contract SwapGasTest is Books {
    /// @notice Size of each swap, in the specified token.
    int256 internal constant SWAP_AMOUNT = 1e18;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "swap";

    /// @notice Registers the default 2% pool on `thinAsk` (short ask), rolls past the young window and opens a
    ///         block with a probe swap.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _swap(bookKey, true, -SWAP_AMOUNT);
    }

    /// @notice Property G-01: a surcharged exact-input swap on the short ask side.
    function test_G01_surchargedExactIn() public {
        vm.startSnapshotGas(GROUP, "surchargedExactIn");
        _swap(bookKey, false, -SWAP_AMOUNT);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: a second surcharged exact-input swap in the block, after `S` and the hook's claims are
    ///         already nonzero.
    function test_G01_surchargedExactInSecond() public {
        _swap(bookKey, false, -SWAP_AMOUNT);

        vm.startSnapshotGas(GROUP, "surchargedExactInSecond");
        _swap(bookKey, false, -SWAP_AMOUNT);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: a surcharged exact-output swap on the short ask side.
    function test_G01_surchargedExactOut() public {
        vm.startSnapshotGas(GROUP, "surchargedExactOut");
        _swap(bookKey, false, SWAP_AMOUNT);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: an exact-input swap on the healthy bid side, which pays nothing.
    function test_G01_uncharged() public {
        vm.startSnapshotGas(GROUP, "uncharged");
        _swap(bookKey, true, -SWAP_AMOUNT);
        vm.stopSnapshotGas();
    }
}
