// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {POINTER_WORDS_PER_OPEN} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title PointerGasTest
/// @notice Property G-01 for the young pointer's bound (ARCHITECTURE 5): the worst first call of a block after a price
///         move far past `POINTER_WORDS_PER_OPEN` words with a young lot alive, so the open reads its full allowance of
///         bitmap words, stops, and stores `Yhat = D`; and `advancePointer` finishing the move.
/// @dev The pool uses the smallest spacing the 2% band registers with, as in `PointerTest`. The moving swap and the young
///      add run in earlier blocks, outside the snapshot. The measured swap is limited to one tick, because the band
///      around the far price is empty and an unlimited swap would walk the pool to its price bound, pool cost the open
///      does not cause.
contract PointerGasTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Liquidity of the young lot, in liquidity units.
    uint128 internal constant LOT = 1e21;
    /// @notice An exact input larger than the book, so the swap reaches its price limit.
    int256 internal constant SWEEP_IN = 1e30;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "pointer";

    /// @notice Registers a 2% pool at the smallest spacing on `balanced`, adds a young lot, and moves the price up
    ///         across four times `POINTER_WORDS_PER_OPEN` words.
    function setUp() public override {
        super.setUp();
        int24 sp = _minSpacing(DEFAULT_BAND_BPS);
        _newRegisteredPool(DEFAULT_BAND_BPS, sp, SQRT_PRICE_1_1);
        _balanced();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        hook.expire(bookId, type(uint256).max);
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(-10 * sp, 10 * sp, LOT);
        vm.roll(vm.getBlockNumber() + 1);
        int24 target = int24(int256(4 * POINTER_WORDS_PER_OPEN * 256)) * sp;
        swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: false,
                amountSpecified: -SWEEP_IN,
                sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(target)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.roll(vm.getBlockNumber() + 1);
    }

    /// @notice Property G-01: the first call of a block whose pointer must cross more words than one open reads: it
    ///         reads `POINTER_WORDS_PER_OPEN` words and stores `Yhat = D`.
    function test_G01_firstCallPointerCapped() public {
        (, int24 tick,,) = manager.getSlot0(bookId);
        SwapParams memory params = SwapParams({
            zeroForOne: false,
            amountSpecified: -1e15,
            sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick + 1)
        });
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        vm.startSnapshotGas(GROUP, "firstCallPointerCapped");
        swapRouter.swap(bookKey, params, settings, "");
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: one `advancePointer` page of `POINTER_WORDS_PER_OPEN` words, outside any open.
    function test_G01_advancePointer() public {
        vm.startSnapshotGas(GROUP, "advancePointer");
        hook.advancePointer(bookId, POINTER_WORDS_PER_OPEN);
        vm.stopSnapshotGas();
    }
}
