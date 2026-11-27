// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Storage layout (Phase 0). Later phases add their slot groups here, one line each, in the order they land.
//   _configs   mapping(PoolId => PoolConfig), 3 slots per pool   SPEC 2.1, 2.3. Written once by `createPool`.

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {ILowtide} from "./interfaces/ILowtide.sol";
import {BandEdges} from "./libraries/BandEdges.sol";
import {
    ConfigField,
    MAX_BAND_BPS,
    MAX_HALF_LIFE_BLOCKS,
    MAX_MAX_RATE_PIPS,
    MAX_MIN_STAY_BLOCKS,
    MAX_THRESHOLD_BPS,
    MAX_WALK_STEPS,
    MIN_BAND_BPS,
    MIN_HALF_LIFE_BLOCKS,
    MIN_MAX_RATE_PIPS,
    MIN_MIN_STAY_BLOCKS,
    PoolConfig
} from "./types/LowtideTypes.sol";

/// @title LowtideHook
/// @notice Uniswap v4 hook that prices and pays for executable depth within a band around the block-open price.
/// @dev Phase 0 scaffold: the SPEC 11 permission table, pool binding through `createPool` (SPEC 2.3), and
///      callbacks that return neutral values. The open, collection, distribution and exit pricing arrive in
///      Phases 2 to 5 behind the same entrypoints.
contract LowtideHook is BaseHook, ILowtide {
    /// @notice Config of each registered pool, fixed at `createPool` (SPEC 2.1).
    /// @dev A registered pool always has `targetBid > 0` (SPEC 2.3 step 2), so a zero target means "not
    ///      registered". Never written outside `createPool`.
    mapping(PoolId poolId => PoolConfig cfg) internal _configs;

    /// @notice Deploys the hook against a PoolManager.
    /// @dev BaseHook validates that this contract's address carries exactly the `getHookPermissions` flags
    ///      (property S-01), so a deployment at an unmined address reverts here.
    /// @param manager The v4 PoolManager this hook serves.
    constructor(IPoolManager manager) BaseHook(manager) {}

    /// @inheritdoc ILowtide
    /// @dev SPEC 2.3, checks in order: the key names this hook, the fee is static, every SPEC 2.1 bound holds,
    ///      the tick spacing is one v4 accepts, and a full walk fits in `MAX_WALK_STEPS`. The config is stored
    ///      before `initialize`, so `_beforeInitialize` finds it; a revert inside `initialize` (for example an
    ///      already initialized key) unwinds the store, so a pool's config is written exactly once.
    function createPool(PoolKey calldata key, uint160 sqrtPriceX96, PoolConfig calldata cfg) external {
        if (address(key.hooks) != address(this)) revert NotRegistered();
        if (LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeRejected();
        _validateConfig(cfg);
        _validateSpacing(key.tickSpacing, cfg.bandBps);

        PoolId poolId = key.toId();
        PoolConfig memory stored = cfg;
        // SPEC 2.1: the curator defaults to the caller. It holds no privileges in v1, so this is a record only.
        if (stored.curator == address(0)) stored.curator = msg.sender;
        _configs[poolId] = stored;
        // forge-lint: disable-next-line(reentrancy-events) false positive: no external call precedes this line.
        emit PoolRegistered(poolId, stored.curator, stored);

        // External call last. The PoolManager calls back into `_beforeInitialize`, which accepts it because
        // the sender is this contract and the config now exists.
        // The returned start tick follows from sqrtPriceX96 and Phase 0 has no use for it.
        // forge-lint: disable-next-line(unused-return)
        poolManager.initialize(key, sqrtPriceX96);
    }

    /// @inheritdoc ILowtide
    function configOf(PoolId poolId) external view returns (PoolConfig memory cfg) {
        cfg = _configs[poolId];
    }

    /// @notice The SPEC 11 permission table.
    /// @dev Property S-01: the deployed address must carry exactly these flags. Donations change neither price
    ///      nor liquidity, so neither donate callback is set; no liquidity add ever returns a delta.
    /// @return permissions The flags this hook implements.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory permissions) {
        permissions = Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: true,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: true,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: true
        });
    }

    /// @notice Admits a pool initialization only when it comes from `createPool` for a registered config.
    /// @dev SPEC 2.3, property S-02. Rejects the direct path first. The `NotRegistered` branch cannot be
    ///      reached from outside, because `createPool` stores the config before it calls `initialize`; it stays
    ///      as defense in depth.
    /// @param sender The caller of `PoolManager.initialize`.
    /// @param key The pool key being initialized.
    /// @return The `beforeInitialize` selector.
    function _beforeInitialize(address sender, PoolKey calldata key, uint160)
        internal
        view
        override
        returns (bytes4)
    {
        if (sender != address(this)) revert DirectInitialize();
        if (_configs[key.toId()].targetBid == 0) revert NotRegistered();
        return this.beforeInitialize.selector;
    }

    /// @notice Runs before liquidity is added. Neutral in Phase 0.
    /// @dev Phase 2 runs `_openBlock` here (SPEC 3).
    /// @return The `beforeAddLiquidity` selector.
    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        return this.beforeAddLiquidity.selector;
    }

    /// @notice Runs after liquidity is added. Neutral in Phase 0: no delta, ever (SPEC 11).
    /// @dev Phases 4 and 5 record segments, lots and receipts here (SPEC 7.2, 8.1, 9).
    /// @return The `afterAddLiquidity` selector.
    /// @return A zero delta; `afterAddLiquidityReturnDelta` is not set.
    function _afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal pure override returns (bytes4, BalanceDelta) {
        return (this.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    /// @notice Runs before liquidity is removed. Neutral in Phase 0.
    /// @dev Phase 2 runs `_openBlock` here (SPEC 3).
    /// @return The `beforeRemoveLiquidity` selector.
    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        return this.beforeRemoveLiquidity.selector;
    }

    /// @notice Runs after liquidity is removed. Neutral in Phase 0: a zero delta.
    /// @dev Phase 5 prices young exits and takes refunds through the returned delta (SPEC 8).
    /// @return The `afterRemoveLiquidity` selector.
    /// @return A zero delta: no refund is taken in Phase 0.
    function _afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal pure override returns (bytes4, BalanceDelta) {
        return (this.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    /// @notice Runs before a swap. Neutral in Phase 0: no delta and no LP fee override.
    /// @dev Phase 2 runs `_openBlock` here; Phase 3 charges the exact-input surcharge (SPEC 3, 6.1).
    /// @return The `beforeSwap` selector.
    /// @return A zero delta: no surcharge in Phase 0.
    /// @return Zero: LOWTIDE never overrides the LP fee (SPEC 2.3 step 1).
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    /// @notice Runs after a swap. Neutral in Phase 0: a zero unspecified delta.
    /// @dev Phase 3 charges the exact-output surcharge and records volume here (SPEC 6.2, 6.3).
    /// @return The `afterSwap` selector.
    /// @return Zero: no surcharge in Phase 0.
    function _afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        pure
        override
        returns (bytes4, int128)
    {
        return (this.afterSwap.selector, 0);
    }

    /// @notice Rejects a config with any field outside its SPEC 2.1 bounds, naming the first in table order.
    /// @dev SPEC 2.3 step 2. `thresholdBps` has no lower bound to check: zero is allowed and it is unsigned.
    /// @param cfg The config passed to `createPool`.
    function _validateConfig(PoolConfig calldata cfg) internal pure {
        if (cfg.bandBps < MIN_BAND_BPS || cfg.bandBps > MAX_BAND_BPS) {
            revert ConfigOutOfBounds(ConfigField.BAND_BPS);
        }
        if (cfg.thresholdBps > MAX_THRESHOLD_BPS) revert ConfigOutOfBounds(ConfigField.THRESHOLD_BPS);
        if (cfg.maxRatePips < MIN_MAX_RATE_PIPS || cfg.maxRatePips > MAX_MAX_RATE_PIPS) {
            revert ConfigOutOfBounds(ConfigField.MAX_RATE_PIPS);
        }
        if (cfg.halfLifeBlocks < MIN_HALF_LIFE_BLOCKS || cfg.halfLifeBlocks > MAX_HALF_LIFE_BLOCKS) {
            revert ConfigOutOfBounds(ConfigField.HALF_LIFE_BLOCKS);
        }
        if (cfg.minStayBlocks < MIN_MIN_STAY_BLOCKS || cfg.minStayBlocks > MAX_MIN_STAY_BLOCKS) {
            revert ConfigOutOfBounds(ConfigField.MIN_STAY_BLOCKS);
        }
        if (cfg.targetBid == 0) revert ConfigOutOfBounds(ConfigField.TARGET_BID);
        if (cfg.targetAsk == 0) revert ConfigOutOfBounds(ConfigField.TARGET_ASK);
    }

    /// @notice Rejects a tick spacing v4 would refuse, then one at which a full walk of the band may not fit.
    /// @dev SPEC 2.3 step 3. The spacing check comes first and reuses v4-core's own errors, so `stepBound`
    ///      never divides by zero or by a negative spacing. With it, the meter's capped branch is unreachable on
    ///      every registered pool (property M-03).
    /// @param tickSpacing The key's tick spacing, in ticks.
    /// @param bandBps The band half-width, in basis points, already within SPEC 2.1 bounds.
    function _validateSpacing(int24 tickSpacing, uint16 bandBps) internal pure {
        if (tickSpacing < TickMath.MIN_TICK_SPACING) revert IPoolManager.TickSpacingTooSmall(tickSpacing);
        if (tickSpacing > TickMath.MAX_TICK_SPACING) revert IPoolManager.TickSpacingTooLarge(tickSpacing);
        uint256 steps = BandEdges.stepBound(bandBps, tickSpacing);
        if (steps > MAX_WALK_STEPS) revert BandTooWideForSpacing(steps, MAX_WALK_STEPS);
    }
}
