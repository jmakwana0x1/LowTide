// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {Books} from "../utils/Books.sol";

/// @title MeterHandler
/// @notice Drives one registered pool through adds, removals, swaps and block changes, so the M-04 invariant
///         sees the meter and the closed form on books the fuzzer shapes.
/// @dev The book is real v4 state built through the PositionManager. Swaps stop at a 10% band edge so the price
///      stays where positions can be funded from `TEST_SUPPLY`.
contract MeterHandler is Books {
    using StateLibrary for IPoolManager;

    /// @notice The registered pool's band, in basis points: the default 2%.
    uint16 internal constant BAND_BPS = DEFAULT_BAND_BPS;
    /// @notice Band edge swaps stop at, in basis points: the widest registrable band.
    uint16 internal constant SWAP_LIMIT_BPS = 1000;
    /// @notice Most live positions the handler keeps, so one invariant check stays cheap.
    uint256 internal constant MAX_POSITIONS = 24;
    /// @notice Half-width of the range draw around the price, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 40;
    /// @notice Most blocks one `roll` advances (as `max_block_delay`).
    uint256 internal constant MAX_ROLL = 3;

    /// @notice Calls per action, for the call-summary invariant.
    uint256 public ghost_adds;
    /// @notice Successful removals.
    uint256 public ghost_removes;
    /// @notice Successful swaps.
    uint256 public ghost_swaps;
    /// @notice Block rolls.
    uint256 public ghost_rolls;

    constructor() {
        setUp();
        _newRegisteredPool(BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _balanced();
    }

    /// @notice Adds a position near the price with liquidity from 1e15 to 1e22.
    function addPosition(uint256 seed) external {
        if (positions.length >= MAX_POSITIONS) return;
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 sp = bookKey.tickSpacing;
        int24 lower = tick + int24(int256(bound(seed, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp
            - RANGE_SPACINGS * sp;
        int24 width = int24(int256(bound(seed >> 32, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
        uint128 liquidity = uint128(bound(seed >> 64, 1e15, 1e22));
        _addPosition(lower, lower + width, liquidity);
        ghost_adds++;
    }

    /// @notice Removes one recorded position.
    function removePosition(uint256 index) external {
        if (positions.length == 0) return;
        _removePosition(bound(index, 0, positions.length - 1));
        ghost_removes++;
    }

    /// @notice An exact-input swap of 1e6 to 1e24 that stops at most 10% from the price.
    function swap(bool zeroForOne, uint256 amount) external {
        (uint160 eBid, uint160 eAsk) = _edges(SWAP_LIMIT_BPS);
        swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(bound(amount, 1e6, 1e24)),
                sqrtPriceLimitX96: zeroForOne ? eBid : eAsk
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        ghost_swaps++;
    }

    /// @notice Advances one to `MAX_ROLL` blocks.
    function roll(uint256 blocks) external {
        vm.roll(block.number + bound(blocks, 1, MAX_ROLL));
        ghost_rolls++;
    }

    /// @notice Walks one side of the current band and sums every live position's closed-form contribution.
    /// @param bid True for the bid side, false for the ask side.
    /// @return m The walk to the side's edge.
    /// @return sum Sum of closed-form contributions, in the side's input currency.
    /// @return n Positions with a nonzero real-valued contribution.
    function measure(bool bid) external view returns (BandMeter.Walk memory m, uint256 sum, uint256 n) {
        (uint160 eBid, uint160 eAsk) = _edges(BAND_BPS);
        uint160 edge = bid ? eBid : eAsk;
        m = _walk(edge, 0);
        (sum, n) = _sumContributions(edge);
    }
}
