// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Test} from "forge-std/Test.sol";

import {DemoSteps} from "../../script/DemoSteps.sol";
import {UnichainSepolia} from "../../script/UnichainSepolia.sol";
import {LowtideHook} from "../../src/LowtideHook.sol";
import {OpenState, Receipt as DepthReceipt} from "../../src/types/LowtideTypes.sol";

/// @title UnichainSepoliaForkTest
/// @notice The six demo steps on a fork of Unichain Sepolia against the real v4 PoolManager, PositionManager, Permit2
///         and test routers, asserting each step's claim: R-04, C-01 and C-03, D-03, X-01, E-04.
/// @dev Network access, so it lives in `test/fork/` and is skipped by `make test`. With `LOWTIDE_HOOK` set it runs
///      against the live hook; otherwise it deploys a fresh hook on the fork at a mined address. Blocks are rolled
///      where the demo waits (128 blocks for ageing). Run: `forge test --match-path test/fork/UnichainSepolia.t.sol`.
contract UnichainSepoliaForkTest is Test, DemoSteps {
    using CurrencyLibrary for Currency;
    using PoolIdLibrary for PoolKey;

    /// @notice The SPEC 11 permission bitmap.
    uint160 internal constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    /// @notice Blocks the demo waits for positions to age: past `minStayBlocks = 128`.
    uint256 internal constant AGE = 130;

    /// @notice Forks Unichain Sepolia, deploys or loads the hook, sets up the demo pool and runs step 1, then ages it.
    function setUp() public {
        vm.createSelectFork("unichain_sepolia");
        address live = vm.envOr("LOWTIDE_HOOK", address(0));
        LowtideHook h;
        if (live != address(0)) {
            h = LowtideHook(live);
        } else {
            (address mined, bytes32 salt) = HookMiner.find(
                address(this),
                FLAGS,
                type(LowtideHook).creationCode,
                abi.encode(UnichainSepolia.POOL_MANAGER, UnichainSepolia.POSITION_MANAGER)
            );
            h = new LowtideHook{salt: salt}(
                IPoolManager(UnichainSepolia.POOL_MANAGER), UnichainSepolia.POSITION_MANAGER
            );
            assertEq(address(h), mined, "premise: hook at the mined address");
        }
        _createPool(h);
        _step1Baseline();
        _next(AGE);
    }

    /// @notice Demo step 1: the baseline opens with both sides above target, so neither side is charged.
    function test_R01_demoBaselineHealthy() public {
        _step2Probe();

        OpenState memory o = hook.openOf(_poolId());
        assertEq(o.rateBid, 0, "bid above target");
        assertEq(o.rateAsk, 0, "ask above target");
        assertGt(o.pricedAsk, TARGET, "ask priced depth above target");
    }

    /// @notice Demo step 2, property R-04: LP B's aged withdrawal leaves the next open's ask rate at zero and is
    ///         withheld, and the next buy pays no surcharge.
    function test_R04_demoWithdrawalDoesNotSwitchOn() public {
        _step2Withdraw();
        (, uint256 wAsk,) = hook.withheldOf(_poolId());
        _next(1);
        uint256 claims = _claims1();

        _step2Probe();

        assertGt(wAsk, 0, "the withdrawal is withheld");
        assertEq(hook.openOf(_poolId()).rateAsk, 0, "the ask rate stays zero");
        assertEq(_claims1(), claims, "the buy paid nothing");
    }

    /// @notice Demo step 3, properties C-01 and C-03: after a buy pushes the price past the base book, the next block
    ///         opens short on the ask, and a buy pays the surcharge into the hook's ERC-6909 claims.
    function test_C01_demoShortAskPays() public {
        _toShortAsk();
        uint256 claims = _claims1();

        _step3Charged();

        assertGt(hook.openOf(_poolId()).rateAsk, 0, "the ask opens short");
        assertGt(_claims1(), claims, "the buy paid the surcharge in token1 claims");
    }

    /// @notice Demo step 4, property D-03: liquidity added and removed in one transaction earns nothing.
    function test_D03_demoJitEarnsNothing() public {
        _toShortAsk();

        _step4Jit();

        _next(1);
        _step2Probe();
        bytes32 jitKey =
            V4Position.calculatePositionKey(UnichainSepolia.MODIFY_ROUTER, JIT_LOWER, JIT_UPPER, 0);
        (uint256 e0, uint256 e1) = hook.settle(_poolId(), jitKey, ALL);
        assertEq(e0 + e1, 0, "JIT earned nothing");
    }

    /// @notice Demo step 5, property X-01: a spoof added at block N, priced against at N + 1, and removed at N + 2
    ///         pays a refund.
    function test_X01_demoSpoofRefunds() public {
        _toShortAsk();
        _step5Add();
        _next(1);
        _step5Swap();
        _next(1);

        _step5Remove();

        bytes32 spoofKey = V4Position.calculatePositionKey(
            UnichainSepolia.MODIFY_ROUTER, SPOOF_LOWER, SPOOF_UPPER, SPOOF_SALT
        );
        DepthReceipt memory r = hook.receiptOf(_poolId(), spoofKey);
        assertGt(r.refunded0 + r.refunded1, 0, "the spoof refunded its discount");
        assertEq(r.youngExits, 1, "and is recorded as a young exit");
    }

    /// @notice Demo step 6, property E-04: LP A, which supplied depth while the ask was short, is paid; LP B, which
    ///         withdrew during the shortfall, is paid nothing.
    function test_E04_demoIncentivesGated() public {
        _toShortAsk();
        _step3Charged();
        _next(1);
        _step6Withdraw();
        _next(WINDOW);

        (uint256 paidA, uint256 paidB) = _step6Claim();

        assertGt(paidA, 0, "LP A is paid");
        assertEq(paidB, 0, "LP B is not");
        assertGt(
            hook.receiptOf(_poolId(), _keyOf(0, WIDE_HALF, tokenIdB)).withdrawnInShortfallAsk,
            0,
            "premise: LP B withdrew during the shortfall"
        );
    }

    /// @notice Steps 2 and 3 up to the short ask: the withdrawal, a probe, and the push, each in its own block.
    function _toShortAsk() internal {
        _step2Withdraw();
        _next(1);
        _step2Probe();
        _next(1);
        _step3Push();
        _next(1);
    }

    /// @notice Rolls the fork forward, as the demo waits between broadcasts.
    /// @param blocks Blocks.
    function _next(uint256 blocks) internal {
        vm.roll(vm.getBlockNumber() + blocks);
        vm.warp(vm.getBlockTimestamp() + blocks);
    }

    /// @notice The hook's ERC-6909 claims in token1.
    /// @return The claims.
    function _claims1() internal view returns (uint256) {
        return _manager().balanceOf(address(hook), key.currency1.toId());
    }

    /// @inheritdoc DemoSteps
    function _actor() internal view override returns (address) {
        return address(this);
    }
}
