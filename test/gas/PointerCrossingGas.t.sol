// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {POINTER_CROSSINGS_PER_OPEN} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title PointerCrossingGasTest
/// @notice Property G-01 for the young pointer's crossing budget (ARCHITECTURE 5, SPEC 8.3): the worst first call of a
///         block after a price move across more than `POINTER_CROSSINGS_PER_OPEN` initialized ticks within a few bitmap
///         words, with young lots alive, so the open spends its full crossing budget, stops, and stores `Yhat = D`.
/// @dev The pool uses the smallest spacing the 2% band registers with, as in `PointerTest`. Adjacent dust positions one
///      spacing wide initialize the ticks; they, the young lot and the moving swap run in earlier blocks, outside the
///      snapshot. The measured swap is limited to one tick, as in `PointerGasTest`.
contract PointerCrossingGasTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Liquidity of the young lot, in liquidity units.
    uint128 internal constant LOT = 1e21;
    /// @notice Liquidity of each dust position, in liquidity units.
    uint128 internal constant TICK_DUST = 1e15;
    /// @notice First compressed tick of the dust positions: above the young lot's range of `10 * sp`.
    int24 internal constant DUST_FROM = 11;
    /// @notice Dust positions: past the crossing budget, so the open spends all of it.
    uint256 internal constant FLOOD = POINTER_CROSSINGS_PER_OPEN + 40;
    /// @notice An exact input larger than the book, so the swap reaches its price limit.
    int256 internal constant SWEEP_IN = 1e30;
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "pointer";

    /// @notice Registers a 2% pool at the smallest spacing on `balanced`, adds a young lot and `FLOOD` dust positions,
    ///         and moves the price up past them.
    function setUp() public override {
        super.setUp();
        int24 sp = _minSpacing(DEFAULT_BAND_BPS);
        _newRegisteredPool(DEFAULT_BAND_BPS, sp, SQRT_PRICE_1_1);
        _balanced();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        hook.expire(bookId, type(uint256).max);
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(-10 * sp, 10 * sp, LOT);
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        for (uint256 i; i < FLOOD; i++) {
            int24 lower = (DUST_FROM + int24(int256(i))) * sp;
            router.modifyLiquidity(
                bookKey,
                ModifyLiquidityParams({
                    tickLower: lower,
                    tickUpper: lower + sp,
                    liquidityDelta: int256(uint256(TICK_DUST)),
                    salt: 0
                }),
                ""
            );
        }
        vm.roll(vm.getBlockNumber() + 1);
        int24 target = (DUST_FROM + int24(int256(FLOOD)) + 4) * sp;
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

    /// @notice Property G-01: the first call of a block whose pointer must cross more initialized ticks than one open
    ///         crosses: it crosses `POINTER_CROSSINGS_PER_OPEN` and stores `Yhat = D`.
    function test_G01_firstCallCrossingCapped() public {
        (, int24 tick,,) = manager.getSlot0(bookId);
        SwapParams memory params = SwapParams({
            zeroForOne: false,
            amountSpecified: -1e15,
            sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick + 1)
        });
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        vm.startSnapshotGas(GROUP, "firstCallCrossingCapped");
        swapRouter.swap(bookKey, params, settings, "");
        vm.stopSnapshotGas();
    }
}
