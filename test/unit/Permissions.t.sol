// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {LowtideHook} from "../../src/LowtideHook.sol";
import {LowtideFixture} from "../utils/LowtideFixture.sol";

/// @title PermissionsTest
/// @notice Properties S-01 (the permission table) and the callback half of S-02 (only the PoolManager calls in).
contract PermissionsTest is LowtideFixture {
    /// @notice Number of permission bits in a v4 hook address (`Hooks.ALL_HOOK_MASK` is 14 bits).
    uint256 internal constant HOOK_FLAG_BITS = 14;

    /// @notice An address that is not the PoolManager.
    address internal constant STRANGER = address(0xBEEF);

    /// @notice Property S-01: the mined address validates against the permission table, and the table is SPEC 11.
    /// @dev Checks every field of `getHookPermissions` against SPEC 11 row by row, then runs v4-core's own
    ///      `validateHookPermissions` on the deployed address.
    function test_S01_permissionsValidate() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();

        assertTrue(p.beforeInitialize, "beforeInitialize");
        assertFalse(p.afterInitialize, "afterInitialize");
        assertTrue(p.beforeAddLiquidity, "beforeAddLiquidity");
        assertTrue(p.afterAddLiquidity, "afterAddLiquidity");
        assertTrue(p.beforeRemoveLiquidity, "beforeRemoveLiquidity");
        assertTrue(p.afterRemoveLiquidity, "afterRemoveLiquidity");
        assertTrue(p.beforeSwap, "beforeSwap");
        assertTrue(p.afterSwap, "afterSwap");
        assertFalse(p.beforeDonate, "beforeDonate");
        assertFalse(p.afterDonate, "afterDonate");
        assertTrue(p.beforeSwapReturnDelta, "beforeSwapReturnDelta");
        assertTrue(p.afterSwapReturnDelta, "afterSwapReturnDelta");
        assertFalse(p.afterAddLiquidityReturnDelta, "afterAddLiquidityReturnDelta");
        assertTrue(p.afterRemoveLiquidityReturnDelta, "afterRemoveLiquidityReturnDelta");
        Hooks.validateHookPermissions(IHooks(address(hook)), p);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, LOWTIDE_FLAGS, "address flags");
    }

    /// @notice Property S-01: flipping any single permission bit of the address breaks deployment.
    /// @dev For each of the 14 bits, mines an address with exactly that bit flipped relative to SPEC 11 (a set
    ///      flag removed or an unset flag added) and expects the BaseHook constructor to reject it.
    function test_S01_eachFlagRequired() public {
        for (uint256 bit; bit < HOOK_FLAG_BITS; ++bit) {
            uint160 flags = LOWTIDE_FLAGS ^ uint160(1 << bit);
            (address mined, bytes32 salt) = _mineHookAddress(flags);

            vm.expectRevert(abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, mined));
            new LowtideHook{salt: salt}(manager, address(posm));
        }
    }

    /// @notice Property S-02: every hook callback, enabled or not, reverts `NotPoolManager` for any other caller.
    /// @dev Calls all ten callbacks from `STRANGER` with a registered key and zero parameters.
    function test_S02_onlyPoolManager() public {
        _registerPool(_defaultConfig());
        ModifyLiquidityParams memory lp;
        SwapParams memory sp;
        BalanceDelta zero;
        bytes memory notPoolManager = abi.encodeWithSelector(BaseHook.NotPoolManager.selector);
        vm.startPrank(STRANGER);

        vm.expectRevert(notPoolManager);
        hook.beforeInitialize(STRANGER, key, SQRT_PRICE_1_1);
        vm.expectRevert(notPoolManager);
        hook.afterInitialize(STRANGER, key, SQRT_PRICE_1_1, 0);
        vm.expectRevert(notPoolManager);
        hook.beforeAddLiquidity(STRANGER, key, lp, "");
        vm.expectRevert(notPoolManager);
        hook.afterAddLiquidity(STRANGER, key, lp, zero, zero, "");
        vm.expectRevert(notPoolManager);
        hook.beforeRemoveLiquidity(STRANGER, key, lp, "");
        vm.expectRevert(notPoolManager);
        hook.afterRemoveLiquidity(STRANGER, key, lp, zero, zero, "");
        vm.expectRevert(notPoolManager);
        hook.beforeSwap(STRANGER, key, sp, "");
        vm.expectRevert(notPoolManager);
        hook.afterSwap(STRANGER, key, sp, zero, "");
        vm.expectRevert(notPoolManager);
        hook.beforeDonate(STRANGER, key, 0, 0, "");
        vm.expectRevert(notPoolManager);
        hook.afterDonate(STRANGER, key, 0, 0, "");

        vm.stopPrank();
    }
}
