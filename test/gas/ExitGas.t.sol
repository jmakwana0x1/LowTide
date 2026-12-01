// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {EXPIRY_PER_OPEN} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title ExitGasTest
/// @notice Property G-01 for exit pricing and the ghost book (ARCHITECTURE 5, "Removal", "Young removal", "expire"):
///         an aged removal, which credits `W`; a young removal over a few surcharged entries; a young removal drawing
///         `k` lots, one per block, the worst case of the per-block ring pass; `expire` of `EXPIRY_PER_OPEN` lots; and a
///         first call whose young pointer crosses young ticks.
/// @dev The PositionManager rows wrap one burn; the `k`-lot row adds to one position every block through the direct
///      router, so it wraps one router removal. Removal blocks are opened first by a bid probe in a separate
///      transaction, so the open is not in the removal rows.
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
    /// @notice Salt of the direct router's position.
    bytes32 internal constant SALT = bytes32(uint256(11));

    /// @notice The direct liquidity router, for one position with many lots.
    PoolModifyLiquidityTest internal router;

    /// @notice Registers the default 2% pool on `thinAsk` (short ask) and rolls past the young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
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

    /// @notice Property G-01: a young removal drawing `k - 1` lots of one position, one added in each block with a
    ///         surcharged swap, so the ring pass prices `k - 1` records with forfeits and refunds: the worst case.
    function test_G01_youngRemovalAtK() public {
        uint256 lots = DEFAULT_MIN_STAY_BLOCKS - 1;
        for (uint256 i; i < lots; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _modify(0, BOOK_HALF_WIDTH, int256(uint256(LOT / lots)));
            _swap(bookKey, false, CHARGED_IN);
        }
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);

        vm.startSnapshotGas(GROUP, "youngRemovalAtK");
        _modify(0, BOOK_HALF_WIDTH, -int256(uint256(LOT / lots) * lots));
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: `expire` of `EXPIRY_PER_OPEN` matured lots, each still holding liquidity, outside any
    ///         open.
    function test_G01_expire() public {
        for (uint256 i; i < EXPIRY_PER_OPEN; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _modify(0, BOOK_HALF_WIDTH, int256(uint256(LOT / EXPIRY_PER_OPEN)));
        }
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);

        vm.startSnapshotGas(GROUP, "expire");
        hook.expire(bookId, EXPIRY_PER_OPEN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: the first call of a block whose young pointer crosses four young ticks the previous
    ///         block's swap moved the price across, published as its own row.
    function test_G01_firstCallPointerCrossings() public {
        int24 sp = DEFAULT_TICK_SPACING;
        vm.roll(vm.getBlockNumber() + 1);
        for (int24 i; i < 4; i++) {
            _modify(i * sp, (i + 1) * sp, int256(uint256(LOT)));
        }
        vm.roll(vm.getBlockNumber() + 1);
        swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: false,
                amountSpecified: -1e30,
                sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(4 * sp)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.roll(vm.getBlockNumber() + 1);

        vm.startSnapshotGas(GROUP, "firstCallPointerCrossings");
        _swap(bookKey, true, PROBE_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Adds or removes liquidity on one range through the direct router.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param delta The liquidity change.
    function _modify(int24 lower, int24 upper, int256 delta) internal {
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({tickLower: lower, tickUpper: upper, liquidityDelta: delta, salt: SALT}),
            ""
        );
    }
}
