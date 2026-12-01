// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MAX_WALK_STEPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title OpenGasTest
/// @notice Property G-01 for the open (ARCHITECTURE 5): gas snapshots of the first call of a block on a healthy
///         pool and on a short pool, and of a later swap in the same block; and the walk-step budget.
/// @dev Each snapshot wraps exactly one `PoolSwapTest.swap`, so it includes the router and the PoolManager's swap
///      as well as the hook. The setup's adds are rolled past `minStayBlocks`, so the ring is inactive and the
///      open walks `EARLY_STOP`, the path every pool without young lots takes.
contract OpenGasTest is Books {
    /// @notice Size of each measured swap, in the input token: far below either side's band depth.
    int256 internal constant SWAP_IN = -1e18;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "open";

    /// @notice Registers the default 2% pool, at price 1, with no book yet.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
    }

    /// @notice Property G-01: first call of a block on a healthy pool, where both sides walk `EARLY_STOP` and
    ///         clear their zero-rate depth.
    function test_G01_firstCallHealthy() public {
        _balanced();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        // The book's lots matured; expiring them is the `expire` row, so this row is the steady state.
        hook.expire(bookId, type(uint256).max);

        vm.startSnapshotGas(GROUP, "firstCallHealthy");
        _swap(bookKey, true, SWAP_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: first call of a block on a pool whose ask side is short, so that side walks the
    ///         whole band.
    function test_G01_firstCallShort() public {
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        // The book's lots matured; expiring them is the `expire` row, so this row is the steady state.
        hook.expire(bookId, type(uint256).max);

        vm.startSnapshotGas(GROUP, "firstCallShort");
        _swap(bookKey, true, SWAP_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: first call of a block while the ring is active (an add within `minStayBlocks`), so
    ///         both sides walk `FULL`, the open writes a four-slot ring record, and the ghost walk measures `Yhat`.
    function test_G01_firstCallRingActive() public {
        _thinAsk();
        vm.roll(vm.getBlockNumber() + 1);

        vm.startSnapshotGas(GROUP, "firstCallRingActive");
        _swap(bookKey, true, SWAP_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: a later swap in the same block, which finds the open stored and does not walk.
    function test_G01_laterSwapSameBlock() public {
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _swap(bookKey, true, SWAP_IN);

        vm.startSnapshotGas(GROUP, "laterSwapSameBlock");
        _swap(bookKey, true, SWAP_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: on a band with every spacing initialized, the two walks of an open take at most
    ///         `2 * MAX_WALK_STEPS` steps between them, and neither is capped.
    function test_G01_walkWithinTwiceMaxSteps() public {
        _floodedBand(DEFAULT_BAND_BPS);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);

        BandMeter.Walk memory bid = _walk(eBid, 0);
        BandMeter.Walk memory ask = _walk(eAsk, 0);

        assertFalse(bid.capped || ask.capped, "a registered walk never caps");
        assertLe(bid.steps + ask.steps, 2 * MAX_WALK_STEPS, "walk budget");
    }
}
