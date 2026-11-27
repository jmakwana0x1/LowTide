// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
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
    PoolConfig,
    RING_SIZE
} from "../../src/types/LowtideTypes.sol";
import {LowtideFixture} from "../utils/LowtideFixture.sol";

/// @title RegistrationTest
/// @notice Property S-02, registration half: only `createPool` binds a pool, and only when every SPEC 2.3 check
///         passes, each failing with its named error.
contract RegistrationTest is LowtideFixture {
    using StateLibrary for IPoolManager;

    /// @notice A curator address distinct from the test contract.
    address internal constant CURATOR = address(0xC0FFEE);
    /// @notice A hook address other than LOWTIDE's.
    address internal constant FOREIGN_HOOK = address(0xF00D);

    /// @notice Largest tick spacing at which a 2% band does not register: `stepBound(200, 6)` is 37 (SPEC 2.3).
    int24 internal constant SPACING_TOO_FINE = 6;
    /// @notice Steps a 2% walk can need at spacing 6: tick(sqrt(0.98)) = -203, R = 204, 204 / 6 + 3 = 37.
    uint256 internal constant STEPS_AT_SPACING_TOO_FINE = 37;
    /// @notice Smallest tick spacing that registers at 2%: 204 / 7 + 3 = 32 = MAX_WALK_STEPS (SPEC 2.3).
    int24 internal constant FINEST_SPACING_AT_TWO_PERCENT = 7;

    /// @notice Property S-02: calling `initialize` on the PoolManager directly reverts with `DirectInitialize`.
    /// @dev The PoolManager wraps the hook's revert in `WrappedError` with `HookCallFailed` details.
    function test_S02_directInitializeReverts() public {
        bytes memory expected = abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            IHooks.beforeInitialize.selector,
            abi.encodeWithSelector(ILowtide.DirectInitialize.selector),
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );

        vm.expectRevert(expected);
        manager.initialize(key, SQRT_PRICE_1_1);
    }

    /// @notice Property S-02: `createPool` stores the config, records the caller as curator, emits
    ///         `PoolRegistered` and initializes the pool at the given price.
    function test_S02_createPoolBindsPool() public {
        PoolConfig memory cfg = _defaultConfig();
        PoolConfig memory expected = _defaultConfig();
        expected.curator = address(this);

        vm.expectEmit(true, true, false, true, address(hook));
        emit ILowtide.PoolRegistered(poolId, address(this), expected);
        _registerPool(cfg);

        _assertConfigEq(hook.configOf(poolId), expected);
        (uint160 sqrtPriceX96,,,) = manager.getSlot0(poolId);
        assertEq(sqrtPriceX96, SQRT_PRICE_1_1, "pool initialized at the given price");
    }

    /// @notice Property S-02: a named curator is recorded as given, not replaced by the caller.
    function test_S02_createPoolKeepsNamedCurator() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.curator = CURATOR;

        _registerPool(cfg);

        assertEq(hook.configOf(poolId).curator, CURATOR, "curator");
    }

    /// @notice Property S-02: a key that names another hook is rejected with `NotRegistered`.
    function test_S02_createPoolRejectsForeignHook() public {
        PoolKey memory foreign = key;
        foreign.hooks = IHooks(FOREIGN_HOOK);

        vm.expectRevert(ILowtide.NotRegistered.selector);
        hook.createPool(foreign, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Property S-02: a key with the dynamic-fee flag is rejected with `DynamicFeeRejected`.
    function test_S02_createPoolRejectsDynamicFee() public {
        PoolKey memory dynamic = key;
        dynamic.fee = LPFeeLibrary.DYNAMIC_FEE_FLAG;

        vm.expectRevert(ILowtide.DynamicFeeRejected.selector);
        hook.createPool(dynamic, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Property S-02: `bandBps` below 50 is rejected.
    function test_S02_createPoolRejectsBandBelowMin() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.bandBps = MIN_BAND_BPS - 1;
        _expectOutOfBounds(cfg, ConfigField.BAND_BPS);
    }

    /// @notice Property S-02: `bandBps` above 1,000 is rejected.
    function test_S02_createPoolRejectsBandAboveMax() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.bandBps = MAX_BAND_BPS + 1;
        _expectOutOfBounds(cfg, ConfigField.BAND_BPS);
    }

    /// @notice Property S-02: `thresholdBps` above 9,000 is rejected.
    function test_S02_createPoolRejectsThresholdAboveMax() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.thresholdBps = MAX_THRESHOLD_BPS + 1;
        _expectOutOfBounds(cfg, ConfigField.THRESHOLD_BPS);
    }

    /// @notice Property S-02: `maxRatePips` of zero is rejected.
    function test_S02_createPoolRejectsMaxRateBelowMin() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.maxRatePips = MIN_MAX_RATE_PIPS - 1;
        _expectOutOfBounds(cfg, ConfigField.MAX_RATE_PIPS);
    }

    /// @notice Property S-02: `maxRatePips` above 50,000 is rejected.
    function test_S02_createPoolRejectsMaxRateAboveMax() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.maxRatePips = MAX_MAX_RATE_PIPS + 1;
        _expectOutOfBounds(cfg, ConfigField.MAX_RATE_PIPS);
    }

    /// @notice Property S-02: `halfLifeBlocks` of zero is rejected.
    function test_S02_createPoolRejectsHalfLifeBelowMin() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.halfLifeBlocks = MIN_HALF_LIFE_BLOCKS - 1;
        _expectOutOfBounds(cfg, ConfigField.HALF_LIFE_BLOCKS);
    }

    /// @notice Property S-02: `halfLifeBlocks` above 2^24 is rejected.
    function test_S02_createPoolRejectsHalfLifeAboveMax() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.halfLifeBlocks = MAX_HALF_LIFE_BLOCKS + 1;
        _expectOutOfBounds(cfg, ConfigField.HALF_LIFE_BLOCKS);
    }

    /// @notice Property S-02: `minStayBlocks` of zero is rejected.
    function test_S02_createPoolRejectsMinStayBelowMin() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.minStayBlocks = MIN_MIN_STAY_BLOCKS - 1;
        _expectOutOfBounds(cfg, ConfigField.MIN_STAY_BLOCKS);
    }

    /// @notice Property S-02: `minStayBlocks` above 256 is rejected.
    function test_S02_createPoolRejectsMinStayAboveMax() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.minStayBlocks = MAX_MIN_STAY_BLOCKS + 1;
        _expectOutOfBounds(cfg, ConfigField.MIN_STAY_BLOCKS);
    }

    /// @notice Property S-02: a zero bid target is rejected.
    function test_S02_createPoolRejectsZeroTargetBid() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetBid = 0;
        _expectOutOfBounds(cfg, ConfigField.TARGET_BID);
    }

    /// @notice Property S-02: a zero ask target is rejected.
    function test_S02_createPoolRejectsZeroTargetAsk() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetAsk = 0;
        _expectOutOfBounds(cfg, ConfigField.TARGET_ASK);
    }

    /// @notice Property S-02: with several bad fields, the error names the first in SPEC 2.1 order.
    function test_S02_createPoolNamesFirstBadField() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetAsk = 0;
        cfg.maxRatePips = 0;
        _expectOutOfBounds(cfg, ConfigField.MAX_RATE_PIPS);
    }

    /// @notice Property S-02: every field at its lower bound registers.
    /// @dev `bandBps` 50 needs `stepBound(50, s) <= 32`; at the default spacing of 60 it is 3 steps.
    function test_S02_createPoolAcceptsLowerBounds() public {
        PoolConfig memory cfg = PoolConfig({
            bandBps: MIN_BAND_BPS,
            thresholdBps: 0,
            maxRatePips: MIN_MAX_RATE_PIPS,
            halfLifeBlocks: MIN_HALF_LIFE_BLOCKS,
            minStayBlocks: MIN_MIN_STAY_BLOCKS,
            targetBid: 1,
            targetAsk: 1,
            curator: address(0)
        });

        _registerPool(cfg);

        assertEq(hook.configOf(poolId).targetBid, 1, "registered");
    }

    /// @notice Property S-02: every field at its upper bound registers.
    /// @dev `bandBps` 1,000 at spacing 60: tick(sqrt(0.9)) = -1054, R = 1055, 1055 / 60 + 3 = 20 steps.
    function test_S02_createPoolAcceptsUpperBounds() public {
        PoolConfig memory cfg = PoolConfig({
            bandBps: MAX_BAND_BPS,
            thresholdBps: MAX_THRESHOLD_BPS,
            maxRatePips: MAX_MAX_RATE_PIPS,
            halfLifeBlocks: MAX_HALF_LIFE_BLOCKS,
            minStayBlocks: MAX_MIN_STAY_BLOCKS,
            targetBid: type(uint128).max,
            targetAsk: type(uint128).max,
            curator: CURATOR
        });

        _registerPool(cfg);

        assertEq(hook.configOf(poolId).targetBid, type(uint128).max, "registered");
    }

    /// @notice Property S-02: a tick spacing of zero fails with v4-core's own error before `stepBound` divides.
    function test_S02_createPoolRejectsZeroTickSpacing() public {
        PoolKey memory zero = key;
        zero.tickSpacing = 0;

        vm.expectRevert(abi.encodeWithSelector(IPoolManager.TickSpacingTooSmall.selector, int24(0)));
        hook.createPool(zero, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Property S-02: a tick spacing above v4-core's maximum fails with v4-core's own error.
    function test_S02_createPoolRejectsTickSpacingAboveMax() public {
        PoolKey memory wide = key;
        wide.tickSpacing = int24(type(int16).max) + 1;

        vm.expectRevert(abi.encodeWithSelector(IPoolManager.TickSpacingTooLarge.selector, wide.tickSpacing));
        hook.createPool(wide, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Property S-02: a 2% band at spacing 6 could need 37 steps, so it is rejected with
    ///         `BandTooWideForSpacing(37, 32)`.
    function test_S02_createPoolRejectsBandTooWideForSpacing() public {
        PoolKey memory fine = key;
        fine.tickSpacing = SPACING_TOO_FINE;

        vm.expectRevert(
            abi.encodeWithSelector(
                ILowtide.BandTooWideForSpacing.selector, STEPS_AT_SPACING_TOO_FINE, MAX_WALK_STEPS
            )
        );
        hook.createPool(fine, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Property S-02: a 2% band registers at spacing 7, where `stepBound` is exactly `MAX_WALK_STEPS`.
    function test_S02_createPoolAcceptsFinestSpacing() public {
        PoolKey memory finest = key;
        finest.tickSpacing = FINEST_SPACING_AT_TWO_PERCENT;

        hook.createPool(finest, SQRT_PRICE_1_1, _defaultConfig());

        assertEq(hook.configOf(finest.toId()).bandBps, DEFAULT_BAND_BPS, "registered");
    }

    /// @notice Property S-02: a second `createPool` for the same key reverts in the PoolManager and leaves the
    ///         first config in place.
    function test_S02_createPoolTwiceKeepsFirstConfig() public {
        _registerPool(_defaultConfig());
        PoolConfig memory second = _defaultConfig();
        second.curator = CURATOR;

        vm.expectRevert(Pool.PoolAlreadyInitialized.selector);
        _registerPool(second);

        assertEq(hook.configOf(poolId).curator, address(this), "first config kept");
    }

    /// @notice Property S-02: `createPool` never accepts a `minStayBlocks` longer than the ring of block records.
    /// @dev SPEC 2.2: `RING_SIZE` must be at least the largest `minStayBlocks`, so exit pricing can always see
    ///      every block a young lot lived through.
    function test_S02_createPoolRejectsMinStayBeyondRing() public {
        PoolConfig memory cfg = _defaultConfig();
        cfg.minStayBlocks = uint16(RING_SIZE + 1);
        _expectOutOfBounds(cfg, ConfigField.MIN_STAY_BLOCKS);
    }

    /// @notice Property S-02: step 1 runs before step 2, so a dynamic fee with a bad config fails on the fee.
    function test_S02_createPoolChecksFeeBeforeConfig() public {
        PoolKey memory dynamic = key;
        dynamic.fee = LPFeeLibrary.DYNAMIC_FEE_FLAG;
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetBid = 0;

        vm.expectRevert(ILowtide.DynamicFeeRejected.selector);
        hook.createPool(dynamic, SQRT_PRICE_1_1, cfg);
    }

    /// @notice Property S-02: step 2 runs before step 3, so a bad config at a too-fine spacing fails on the
    ///         config.
    function test_S02_createPoolChecksConfigBeforeSpacing() public {
        PoolKey memory fine = key;
        fine.tickSpacing = SPACING_TOO_FINE;
        PoolConfig memory cfg = _defaultConfig();
        cfg.targetAsk = 0;

        vm.expectRevert(abi.encodeWithSelector(ILowtide.ConfigOutOfBounds.selector, ConfigField.TARGET_ASK));
        hook.createPool(fine, SQRT_PRICE_1_1, cfg);
    }

    /// @notice Property S-02: `beforeInitialize` from the PoolManager with the hook as sender but no stored
    ///         config reverts `NotRegistered`.
    /// @dev Unreachable through `createPool`, which stores the config first; this calls the callback as the
    ///      PoolManager would, to prove the defense-in-depth branch holds.
    function test_S02_beforeInitializeRejectsUnregisteredPool() public {
        vm.prank(address(manager));

        vm.expectRevert(ILowtide.NotRegistered.selector);
        hook.beforeInitialize(address(hook), key, SQRT_PRICE_1_1);
    }

    /// @notice Expects `createPool` with `cfg` on the default key to revert `ConfigOutOfBounds(field)`.
    /// @param cfg The config under test.
    /// @param field The field the error must name.
    function _expectOutOfBounds(PoolConfig memory cfg, ConfigField field) internal {
        vm.expectRevert(abi.encodeWithSelector(ILowtide.ConfigOutOfBounds.selector, field));
        _registerPool(cfg);
    }

    /// @notice Asserts two configs are equal field by field.
    /// @param actual The config read back from the hook.
    /// @param expected The config the test expects.
    function _assertConfigEq(PoolConfig memory actual, PoolConfig memory expected) internal pure {
        assertEq(actual.bandBps, expected.bandBps, "bandBps");
        assertEq(actual.thresholdBps, expected.thresholdBps, "thresholdBps");
        assertEq(actual.maxRatePips, expected.maxRatePips, "maxRatePips");
        assertEq(actual.halfLifeBlocks, expected.halfLifeBlocks, "halfLifeBlocks");
        assertEq(actual.minStayBlocks, expected.minStayBlocks, "minStayBlocks");
        assertEq(actual.targetBid, expected.targetBid, "targetBid");
        assertEq(actual.targetAsk, expected.targetAsk, "targetAsk");
        assertEq(actual.curator, expected.curator, "curator");
    }
}
