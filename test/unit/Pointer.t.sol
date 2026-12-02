// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {
    BlockRecord,
    OpenState,
    POINTER_CROSSINGS_PER_OPEN,
    POINTER_WORDS_PER_OPEN
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title PointerTest
/// @notice Property X-07 for the young pointer's bound (SPEC 8.3): after a price move across more bitmap words than
///         `POINTER_WORDS_PER_OPEN`, or more initialized ticks than `POINTER_CROSSINGS_PER_OPEN`, an open with young lots alive leaves the pointer lagging and stores `Yhat = D` on
///         both sides, and `advancePointer` finishes the move; with an empty young book the pointer jumps at once.
/// @dev The pool uses the smallest spacing the 2% band registers with, so a word spans few ticks and a move of
///      `2 * POINTER_WORDS_PER_OPEN` words stays inside v4's price range. The book sits around price 1; the swap that
///      moves the price crosses it and then runs through empty ticks to its limit. A bid probe opens the next block and
///      then moves the price back, so the pointer is compared with the tick of the open's stored price.
contract PointerTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Liquidity of the young lot, in liquidity units.
    uint128 internal constant LOT = 1e21;
    /// @notice An exact input larger than the book, so the swap reaches its price limit.
    int256 internal constant SWEEP_IN = 1e30;

    /// @notice Liquidity of each dust position that initializes ticks, in liquidity units.
    uint128 internal constant TICK_DUST = 1e15;
    /// @notice First compressed tick of the dust positions: above the young lot's range of `10 * sp`.
    int24 internal constant DUST_FROM = 11;
    /// @notice Dust positions in one bitmap word: more than `POINTER_WORDS_PER_OPEN`, fewer than the crossing budget.
    uint256 internal constant DENSE_IN_WORD = 2 * POINTER_WORDS_PER_OPEN;
    /// @notice Dust positions past the crossing budget: they span a few words only.
    uint256 internal constant PAST_CROSSINGS = POINTER_CROSSINGS_PER_OPEN + 40;

    /// @notice Spacing of the pool, in ticks.
    int24 internal sp;

    /// @notice Registers a 2% pool at the smallest spacing, on `balanced`, and rolls past the young window.
    function setUp() public override {
        super.setUp();
        sp = _minSpacing(DEFAULT_BAND_BPS);
        _newRegisteredPool(DEFAULT_BAND_BPS, sp, SQRT_PRICE_1_1);
        _balanced();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        hook.expire(bookId, type(uint256).max);
    }

    /// @notice Property X-07: with a young lot alive, a move across twice `POINTER_WORDS_PER_OPEN` words leaves the
    ///         pointer short of the open's tick, the open stores `Yhat = D` on both sides, and `advancePointer`
    ///         finishes the move.
    function test_X07_hugeMoveCapsPointer() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(-10 * sp, 10 * sp, LOT);
        _moveFar();
        vm.roll(vm.getBlockNumber() + 1);

        _swap(bookKey, true, -1e15);

        (int24 pointer,,,) = hook.ghostOf(bookId);
        OpenState memory o = hook.openOf(bookId);
        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        assertLt(pointer, TickMath.getTickAtSqrtPrice(o.sqrtPriceX96), "the pointer lags the open's tick");
        assertEq(rec.blockNumber, vm.getBlockNumber(), "premise: the ring is active");
        assertEq(rec.youngBid, o.depthBid, "lagging: Yhat_bid = D_bid");
        assertEq(rec.youngAsk, o.depthAsk, "lagging: Yhat_ask = D_ask");
        assertTrue(
            hook.advancePointer(bookId, 4 * POINTER_WORDS_PER_OPEN), "advancePointer finishes the move"
        );
        (int24 caught,,,) = hook.ghostOf(bookId);
        (, int24 now_,,) = manager.getSlot0(bookId);
        assertEq(caught, now_, "the pointer reaches the current tick");
    }

    /// @notice Property X-07: with no young lots, the same move costs the pointer nothing: the open moves it straight to
    ///         its tick with no young liquidity.
    function test_X07_hugeMoveEmptyBookJumps() public {
        _moveFar();
        vm.roll(vm.getBlockNumber() + 1);

        _swap(bookKey, true, -1e15);

        (int24 pointer, uint128 active, uint256 head, uint256 queued) = hook.ghostOf(bookId);
        int24 openTick = TickMath.getTickAtSqrtPrice(hook.openOf(bookId).sqrtPriceX96);
        assertEq(head, queued, "premise: the young book is empty");
        assertEq(pointer, openTick, "the pointer jumps to the open's tick");
        assertEq(active, 0, "with no young liquidity");
    }

    /// @notice Property X-07: many initialized ticks inside one bitmap word cost one word, so a move across them, with a
    ///         young lot alive, still reaches the open's tick.
    /// @dev `DENSE_IN_WORD` dust positions, each one spacing wide and adjacent, initialize about that many ticks in the
    ///      first word above price 1. Counting each bitmap call as a word would have lagged the pointer (SPEC 1.1.22).
    function test_X07_denseWordDoesNotLag() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(-10 * sp, 10 * sp, LOT);
        _dust(DENSE_IN_WORD);
        int24 target = (DUST_FROM + int24(int256(DENSE_IN_WORD)) + 4) * sp;
        _moveTo(target);
        vm.roll(vm.getBlockNumber() + 1);

        _swap(bookKey, true, -1e15);

        (int24 pointer,,,) = hook.ghostOf(bookId);
        int24 openTick = TickMath.getTickAtSqrtPrice(hook.openOf(bookId).sqrtPriceX96);
        assertLt(target / sp / 256, 1, "premise: the move stays in one bitmap word");
        assertEq(pointer, openTick, "the pointer reaches the open's tick");
    }

    /// @notice Property X-07: more than `POINTER_CROSSINGS_PER_OPEN` initialized ticks across a few words lag the
    ///         pointer, the open stores `Yhat = D` on both sides, and `advancePointer` finishes the move.
    function test_X07_crossingBudgetCapsPointer() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(-10 * sp, 10 * sp, LOT);
        _dust(PAST_CROSSINGS);
        _moveTo((DUST_FROM + int24(int256(PAST_CROSSINGS)) + 4) * sp);
        vm.roll(vm.getBlockNumber() + 1);

        _swap(bookKey, true, -1e15);

        (int24 pointer,,,) = hook.ghostOf(bookId);
        OpenState memory o = hook.openOf(bookId);
        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        assertLt(pointer, TickMath.getTickAtSqrtPrice(o.sqrtPriceX96), "the pointer lags the open's tick");
        assertEq(rec.youngBid, o.depthBid, "lagging: Yhat_bid = D_bid");
        assertEq(rec.youngAsk, o.depthAsk, "lagging: Yhat_ask = D_ask");
        assertTrue(hook.advancePointer(bookId, POINTER_WORDS_PER_OPEN), "advancePointer finishes the move");
    }

    /// @notice Adds `n` adjacent dust positions one spacing wide from compressed tick `DUST_FROM` up, through a direct
    ///         router, each initializing its upper tick.
    /// @param n Positions.
    function _dust(uint256 n) internal {
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        for (uint256 i; i < n; i++) {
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
    }

    /// @notice Moves the price up to `target`, in its own block.
    /// @param target The tick to move to.
    function _moveTo(int24 target) internal {
        vm.roll(vm.getBlockNumber() + 1);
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
    }

    /// @notice Moves the price up across about twice `POINTER_WORDS_PER_OPEN` bitmap words, through the book and then
    ///         empty ticks, in its own block.
    function _moveFar() internal {
        vm.roll(vm.getBlockNumber() + 1);
        int24 target = int24(int256(2 * POINTER_WORDS_PER_OPEN * 256)) * sp;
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
    }
}
