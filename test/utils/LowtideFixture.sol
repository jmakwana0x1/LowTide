// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IWETH9} from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LowtideHook} from "../../src/LowtideHook.sol";
import {PoolConfig} from "../../src/types/LowtideTypes.sol";

/// @title LowtideFixture
/// @notice Real v4 PoolManager and PositionManager, two tokens, and the hook at a mined address with exactly the
///         SPEC 11 flags. Every test that needs a pool registers it through `createPool` only.
/// @dev The flags come from `LOWTIDE_FLAGS`, written from the SPEC 11 table, not from the hook's own
///      `getHookPermissions`, so a wrong permission set fails at deployment (property S-01).
abstract contract LowtideFixture is Test {
    /// @notice The SPEC 11 permission table as an address bitmap: the flags the hook address must carry.
    uint160 internal constant LOWTIDE_FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;

    /// @notice Initial price 1:1, as sqrtPriceX96 (2^96).
    uint160 internal constant SQRT_PRICE_1_1 = 79_228_162_514_264_337_593_543_950_336;

    /// @notice Static LP fee of the default pool, in pips (0.30%).
    uint24 internal constant DEFAULT_LP_FEE = 3000;
    /// @notice Tick spacing of the default pool, in ticks. `stepBound(200, 60)` is 6 steps.
    int24 internal constant DEFAULT_TICK_SPACING = 60;

    /// @notice SPEC 2.1 default band half-width, in basis points.
    uint16 internal constant DEFAULT_BAND_BPS = 200;
    /// @notice SPEC 2.1 default threshold, in basis points.
    uint16 internal constant DEFAULT_THRESHOLD_BPS = 2500;
    /// @notice SPEC 2.1 default maximum rate, in pips.
    uint24 internal constant DEFAULT_MAX_RATE_PIPS = 10_000;
    /// @notice SPEC 2.1 default half-life of withheld depth, in blocks.
    uint32 internal constant DEFAULT_HALF_LIFE_BLOCKS = 60;
    /// @notice SPEC 2.1 default minimum stay, in blocks.
    uint16 internal constant DEFAULT_MIN_STAY_BLOCKS = 128;
    /// @notice Depth target per side for the default pool, in token units (Appendix B uses 100,000).
    uint128 internal constant DEFAULT_TARGET = 100_000e18;

    /// @notice Gas limit the PositionManager gives `unsubscribe` notifications, in gas (v4-periphery default).
    uint256 internal constant UNSUBSCRIBE_GAS_LIMIT = 300_000;

    /// @notice Token supply minted to this contract for each test token, in token units.
    uint256 internal constant TEST_SUPPLY = 1e30;

    /// @notice The v4 PoolManager, owned by this contract.
    IPoolManager internal manager;
    /// @notice Canonical Permit2, etched at its mainnet address; the PositionManager pulls tokens through it.
    IAllowanceTransfer internal permit2;
    /// @notice The v4 PositionManager; every test position is minted through it (SPEC 7.4 identity).
    PositionManager internal posm;
    /// @notice v4-core's swap router, the one the demo uses (ADR-014).
    PoolSwapTest internal swapRouter;
    /// @notice currency0 of every test pool.
    MockERC20 internal token0;
    /// @notice currency1 of every test pool.
    MockERC20 internal token1;
    /// @notice The hook under test, at an address mined for `LOWTIDE_FLAGS`.
    LowtideHook internal hook;
    /// @notice An unregistered key for the hook with the default fee and spacing.
    PoolKey internal key;
    /// @notice `key.toId()`.
    PoolId internal poolId;

    /// @notice Deploys the v4 stack, the tokens and the hook at a mined address.
    function setUp() public virtual {
        manager = new PoolManager(address(this));
        permit2 = IAllowanceTransfer(new DeployPermit2().deployPermit2());
        posm = new PositionManager(
            manager, permit2, UNSUBSCRIBE_GAS_LIMIT, IPositionDescriptor(address(0)), IWETH9(address(0))
        );
        swapRouter = new PoolSwapTest(manager);
        (token0, token1) = _deploySortedTokens();
        _fundAndApprove(token0);
        _fundAndApprove(token1);
        hook = _deployHook(LOWTIDE_FLAGS);
        key = PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token1)),
            fee: DEFAULT_LP_FEE,
            tickSpacing: DEFAULT_TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        poolId = key.toId();
    }

    /// @notice Mines a CREATE2 salt whose address carries exactly `flags` and deploys the hook there.
    /// @dev Reverts in the BaseHook constructor (`Hooks.HookAddressNotValid`) when `flags` disagree with the
    ///      hook's `getHookPermissions`, which is what property S-01 relies on.
    /// @param flags The 14-bit permission bitmap the address must carry.
    /// @return deployed The hook, at the mined address.
    function _deployHook(uint160 flags) internal returns (LowtideHook deployed) {
        (address mined, bytes32 salt) = _mineHookAddress(flags);
        deployed = new LowtideHook{salt: salt}(manager, address(posm));
        assertEq(address(deployed), mined, "hook landed at an unmined address");
    }

    /// @notice Mines the hook address for `flags` with v4-periphery `HookMiner`, deploying from this contract.
    /// @param flags The 14-bit permission bitmap the address must carry.
    /// @return mined The address `new LowtideHook{salt: salt}(manager, address(posm))` deploys to.
    /// @return salt The CREATE2 salt.
    function _mineHookAddress(uint160 flags) internal view returns (address mined, bytes32 salt) {
        (mined, salt) = HookMiner.find(
            address(this), flags, type(LowtideHook).creationCode, abi.encode(address(manager), address(posm))
        );
    }

    /// @notice Registers the default key through `createPool` with `cfg`, at price 1:1.
    /// @param cfg The pool config.
    function _registerPool(PoolConfig memory cfg) internal {
        hook.createPool(key, SQRT_PRICE_1_1, cfg);
    }

    /// @notice The SPEC 2.1 default config, with both targets at `DEFAULT_TARGET` and no curator (the caller).
    /// @return cfg The default config.
    function _defaultConfig() internal pure returns (PoolConfig memory cfg) {
        cfg = PoolConfig({
            bandBps: DEFAULT_BAND_BPS,
            thresholdBps: DEFAULT_THRESHOLD_BPS,
            maxRatePips: DEFAULT_MAX_RATE_PIPS,
            halfLifeBlocks: DEFAULT_HALF_LIFE_BLOCKS,
            minStayBlocks: DEFAULT_MIN_STAY_BLOCKS,
            targetBid: DEFAULT_TARGET,
            targetAsk: DEFAULT_TARGET,
            curator: address(0)
        });
    }

    /// @notice Mints a position to this contract through the PositionManager, paying both tokens.
    /// @param poolKey The pool.
    /// @param tickLower Lower tick of the range, in ticks.
    /// @param tickUpper Upper tick of the range, in ticks.
    /// @param liquidity Liquidity to add, in liquidity units.
    /// @return tokenId The PositionManager token id, which is also the position's salt.
    function _mintPosition(PoolKey memory poolKey, int24 tickLower, int24 tickUpper, uint256 liquidity)
        internal
        returns (uint256 tokenId)
    {
        tokenId = posm.nextTokenId();
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            poolKey, tickLower, tickUpper, liquidity, type(uint128).max, type(uint128).max, address(this), ""
        );
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1);
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
    }

    /// @notice Removes all liquidity of a position, burns it, and takes both tokens back to this contract.
    /// @param poolKey The pool the position is in.
    /// @param tokenId The PositionManager token id.
    function _burnPosition(PoolKey memory poolKey, uint256 tokenId) internal {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), "");
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1, address(this));
        bytes memory actions = abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
    }

    /// @notice Swaps through `PoolSwapTest` with no price limit beyond the protocol bounds.
    /// @param poolKey The pool.
    /// @param zeroForOne True for a bid-side swap (token0 in), false for an ask-side swap (token1 in).
    /// @param amountSpecified Negative for exact input, positive for exact output, in the specified token.
    /// @return delta The swapper's balance delta, as the router reports it.
    function _swap(PoolKey memory poolKey, bool zeroForOne, int256 amountSpecified)
        internal
        returns (BalanceDelta delta)
    {
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: amountSpecified,
            sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        delta = swapRouter.swap(
            poolKey, params, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), ""
        );
    }

    /// @notice Mints `TEST_SUPPLY` of a token to this contract and approves Permit2, the PositionManager (through
    ///         Permit2) and the swap router to spend it.
    /// @param token The test token.
    function _fundAndApprove(MockERC20 token) private {
        token.mint(address(this), TEST_SUPPLY);
        token.approve(address(permit2), type(uint256).max);
        token.approve(address(swapRouter), type(uint256).max);
        permit2.approve(address(token), address(posm), type(uint160).max, type(uint48).max);
    }

    /// @notice Deploys two 18-decimal test tokens and returns them sorted by address, as v4 requires.
    /// @return lower The token with the lower address (currency0).
    /// @return higher The token with the higher address (currency1).
    function _deploySortedTokens() private returns (MockERC20 lower, MockERC20 higher) {
        MockERC20 a = new MockERC20("Token A", "TKA", 18);
        MockERC20 b = new MockERC20("Token B", "TKB", 18);
        (lower, higher) = address(a) < address(b) ? (a, b) : (b, a);
    }
}
