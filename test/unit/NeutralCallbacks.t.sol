// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {PoolConfig} from "../../src/types/LowtideTypes.sol";
import {LowtideFixture} from "../utils/LowtideFixture.sol";

/// @title NeutralCallbacksTest
/// @notice Property S-01, end to end: every flag that is set has a callback the PoolManager accepts, and on a pool
///         whose sides are never short each one returns a neutral delta, so a hooked pool behaves exactly like the
///         same pool without a hook. The open only reads and writes hook storage; the surcharge (SPEC 6) applies
///         only to a short side, so targets of one unit, which any book meets, keep both rates at zero.
/// @dev Threat T-16: a bit set without its callback reverts; a wrong selector or a nonzero return delta moves
///      value. Address validation alone cannot catch either, so this drives every set callback through the
///      real PoolManager and PositionManager.
contract NeutralCallbacksTest is LowtideFixture {
    /// @notice Lower tick of the test position, in ticks: ten spacings below the start price.
    int24 internal constant RANGE_LOWER = -600;
    /// @notice Upper tick of the test position, in ticks: ten spacings above the start price.
    int24 internal constant RANGE_UPPER = 600;
    /// @notice Liquidity of the test position, in liquidity units.
    uint256 internal constant POSITION_LIQUIDITY = 1e21;
    /// @notice Size of each test swap, in the specified token: small against the position, so no swap leaves
    ///         the range.
    int256 internal constant SWAP_SIZE = 1e18;
    /// @notice Depth target per side, in token units: one unit, so every side is healthy and both rates are zero.
    uint128 internal constant HEALTHY_TARGET = 1;
    /// @notice Number of swaps in the round trip: exact in and exact out, on each side.
    uint256 internal constant SWAP_COUNT = 4;

    /// @notice What one round trip did, for comparing a hooked pool with a hookless one.
    /// @param swaps The swapper's delta for each swap, in round-trip order.
    /// @param net0 Net change in this contract's token0 over the whole round trip, in token0.
    /// @param net1 Net change in this contract's token1 over the whole round trip, in token1.
    struct RoundTrip {
        BalanceDelta[SWAP_COUNT] swaps;
        int256 net0;
        int256 net1;
    }

    /// @notice Property S-01: mint, four swaps and a burn on the LOWTIDE pool give the same deltas as on the
    ///         same pool without a hook, and leave the hook holding nothing.
    /// @dev Exercises `beforeInitialize` (through `createPool`), `beforeAddLiquidity`, `afterAddLiquidity`,
    ///      `beforeSwap` with `beforeSwapReturnDelta`, `afterSwap` with `afterSwapReturnDelta`, and
    ///      `beforeRemoveLiquidity` and `afterRemoveLiquidity` with `afterRemoveLiquidityReturnDelta`.
    function test_S01_neutralRoundTripMatchesHooklessPool() public {
        PoolKey memory plain = key;
        plain.hooks = IHooks(address(0));
        manager.initialize(plain, SQRT_PRICE_1_1);
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetBid = HEALTHY_TARGET;
        cfg.targetAsk = HEALTHY_TARGET;
        _registerPool(cfg);

        RoundTrip memory expected = _roundTrip(plain);
        RoundTrip memory actual = _roundTrip(key);

        for (uint256 i; i < SWAP_COUNT; ++i) {
            assertEq(
                BalanceDelta.unwrap(actual.swaps[i]),
                BalanceDelta.unwrap(expected.swaps[i]),
                "swap delta differs"
            );
        }
        assertEq(actual.net0, expected.net0, "net token0 differs");
        assertEq(actual.net1, expected.net1, "net token1 differs");
        assertEq(token0.balanceOf(address(hook)), 0, "hook holds token0");
        assertEq(token1.balanceOf(address(hook)), 0, "hook holds token1");
        assertEq(manager.balanceOf(address(hook), key.currency0.toId()), 0, "hook holds token0 claims");
        assertEq(manager.balanceOf(address(hook), key.currency1.toId()), 0, "hook holds token1 claims");
    }

    /// @notice Mints a position, swaps exact in and exact out on both sides, then burns the position.
    /// @param poolKey The pool to run on.
    /// @return trip Each swap's delta and the net token changes over the whole sequence.
    function _roundTrip(PoolKey memory poolKey) internal returns (RoundTrip memory trip) {
        uint256 start0 = token0.balanceOf(address(this));
        uint256 start1 = token1.balanceOf(address(this));

        uint256 tokenId = _mintPosition(poolKey, RANGE_LOWER, RANGE_UPPER, POSITION_LIQUIDITY);
        // The mint was this block's first callback, so its open measured an empty book; the swaps run in the next
        // block, whose open sees the position (R-07). Harmless for the hookless pool.
        vm.roll(vm.getBlockNumber() + 1);
        trip.swaps[0] = _swap(poolKey, true, -SWAP_SIZE);
        trip.swaps[1] = _swap(poolKey, true, SWAP_SIZE);
        trip.swaps[2] = _swap(poolKey, false, -SWAP_SIZE);
        trip.swaps[3] = _swap(poolKey, false, SWAP_SIZE);
        _burnPosition(poolKey, tokenId);

        trip.net0 = int256(token0.balanceOf(address(this))) - int256(start0);
        trip.net1 = int256(token1.balanceOf(address(this))) - int256(start1);
    }
}
