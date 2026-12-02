// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LowtideHook} from "../src/LowtideHook.sol";
import {ReceiptGatedIncentives} from "../src/periphery/ReceiptGatedIncentives.sol";
import {PoolConfig} from "../src/types/LowtideTypes.sol";
import {DemoRouter} from "./DemoRouter.sol";
import {UnichainSepolia} from "./UnichainSepolia.sol";

/// @title DemoSteps
/// @notice The six demo steps of the LOWTIDE presentation as plain contract calls, shared by `Demo.s.sol`, which
///         broadcasts one step per run on Unichain Sepolia, and `test/fork/UnichainSepolia.t.sol`, which runs all six
///         on a fork and asserts each step's claim (R-04, C-01, C-03, D-03, X-01, E-04).
/// @dev Uses no cheatcodes: the script logs what a step did and the fork test asserts it. Every token, position and
///      incentive belongs to `_actor()`, the broadcasting wallet in the script and the test contract on the fork.
///      The book is calibrated so that at price 1:1 both sides are above target, and a buy past the base book leaves
///      the ask band thin: base liquidity sits within 300 ticks of the price, LP A is wide and thin, LP B is ask-only.
abstract contract DemoSteps {
    using PoolIdLibrary for PoolKey;

    /// @notice Demo token supply minted to the actor, per token.
    uint256 internal constant SUPPLY = 1e30;
    /// @notice Tokens handed to the demo router for the JIT step, per token.
    uint256 internal constant ROUTER_FUNDS = 1e27;
    /// @notice The incentive budget, in token0.
    uint256 internal constant BUDGET = 1e27;
    /// @notice LP fee of the demo pool, in pips.
    uint24 internal constant LP_FEE = 3000;
    /// @notice Tick spacing of the demo pool.
    int24 internal constant SPACING = 60;
    /// @notice Price 1:1, as sqrtPriceX96.
    uint160 internal constant PRICE_1_1 = 79_228_162_514_264_337_593_543_950_336;
    /// @notice Curator target per side, in each side's currency.
    uint128 internal constant TARGET = 100_000e18;
    /// @notice Half-width of the base book, in ticks: it covers the 2% band at price 1:1 and no further.
    int24 internal constant BASE_HALF = 300;
    /// @notice Half-width of LP A's wide range, in ticks.
    int24 internal constant WIDE_HALF = 6000;
    /// @notice Liquidity of the base book.
    uint128 internal constant BASE_LIQUIDITY = 2e25;
    /// @notice Liquidity of LP A: wide and thin.
    uint128 internal constant LP_A_LIQUIDITY = 4e24;
    /// @notice Liquidity of LP B: ask-only, from the price up.
    uint128 internal constant LP_B_LIQUIDITY = 2e24;
    /// @notice Tick the step 3 buy pushes the price to: past the base book, so the ask band holds only A and B.
    int24 internal constant PUSHED_TICK = 720;
    /// @notice A buy large enough to reach `PUSHED_TICK`, in token1.
    int256 internal constant PUSH_IN = -1e27;
    /// @notice A buy on the short ask, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice A small buy that opens a block, in token1.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice The JIT position's range and liquidity (step 4).
    int24 internal constant JIT_LOWER = 600;
    /// @notice Upper tick of the JIT position.
    int24 internal constant JIT_UPPER = 960;
    /// @notice Liquidity of the JIT position.
    uint128 internal constant JIT_LIQUIDITY = 1e24;
    /// @notice The spoof's range and liquidity (step 5): young depth placed in the short ask band.
    int24 internal constant SPOOF_LOWER = 720;
    /// @notice Upper tick of the spoof.
    int24 internal constant SPOOF_UPPER = 1200;
    /// @notice Liquidity of the spoof.
    uint128 internal constant SPOOF_LIQUIDITY = 5e24;
    /// @notice Salt of the spoof position on the modify router.
    bytes32 internal constant SPOOF_SALT = keccak256("LOWTIDE demo spoof");
    /// @notice Blocks an incentive window lasts.
    uint256 internal constant WINDOW = 20;
    /// @notice How long a PositionManager action stays valid after the script simulates it, in seconds: a broadcast
    ///         lands after the simulated block, so a deadline of `block.timestamp` would already have passed.
    uint256 internal constant DEADLINE_SLACK = 1 hours;
    /// @notice Settle with no entry limit.
    uint256 internal constant ALL = type(uint256).max;

    /// @notice The deployed hook.
    LowtideHook internal hook;
    /// @notice The demo pool.
    PoolKey internal key;
    /// @notice The incentive program on the demo pool.
    ReceiptGatedIncentives internal incentives;
    /// @notice The same-block router.
    DemoRouter internal demoRouter;
    /// @notice PositionManager token ids of the base book, LP A and LP B.
    uint256 internal tokenIdBase;
    /// @notice LP A's token id.
    uint256 internal tokenIdA;
    /// @notice LP B's token id.
    uint256 internal tokenIdB;

    /// @notice Who holds the demo's tokens and positions: the broadcasting wallet, or the fork test itself.
    /// @return The actor.
    function _actor() internal view virtual returns (address);

    // ------------------------------------------------------------------------------------------------ setup

    /// @notice Deploys two demo tokens, approves the v4 routers and Permit2, deploys the demo router and the incentive
    ///         program, and registers the demo pool on the hook at price 1:1 with the SPEC 2.1 defaults.
    /// @param hook_ The deployed hook.
    function _createPool(LowtideHook hook_) internal {
        hook = hook_;
        MockERC20 a = new MockERC20("LOWTIDE Demo A", "LTDA", 18);
        MockERC20 b = new MockERC20("LOWTIDE Demo B", "LTDB", 18);
        (MockERC20 t0, MockERC20 t1) = address(a) < address(b) ? (a, b) : (b, a);
        demoRouter = new DemoRouter(
            PoolModifyLiquidityTest(UnichainSepolia.MODIFY_ROUTER), PoolSwapTest(UnichainSepolia.SWAP_ROUTER)
        );
        _fund(t0);
        _fund(t1);
        key = PoolKey({
            currency0: Currency.wrap(address(t0)),
            currency1: Currency.wrap(address(t1)),
            fee: LP_FEE,
            tickSpacing: SPACING,
            hooks: IHooks(address(hook))
        });
        hook.createPool(key, PRICE_1_1, _config());
        incentives = new ReceiptGatedIncentives(hook, key.toId(), address(t0), 1e18, 1e18, WINDOW);
        t0.approve(address(incentives), BUDGET);
        incentives.fund(BUDGET);
    }

    /// @notice Mints a demo token to the actor and the demo router, and approves Permit2, the PositionManager and
    ///         both v4 test routers.
    /// @param t The token.
    function _fund(MockERC20 t) internal {
        t.mint(_actor(), SUPPLY);
        t.mint(address(demoRouter), ROUTER_FUNDS);
        demoRouter.approveRouters(IERC20(address(t)));
        t.approve(UnichainSepolia.PERMIT2, type(uint256).max);
        t.approve(UnichainSepolia.SWAP_ROUTER, type(uint256).max);
        t.approve(UnichainSepolia.MODIFY_ROUTER, type(uint256).max);
        IAllowanceTransfer(UnichainSepolia.PERMIT2)
            .approve(address(t), UnichainSepolia.POSITION_MANAGER, type(uint160).max, type(uint48).max);
    }

    /// @notice The SPEC 2.1 defaults: a 2% band, 25% threshold, 1% maximum rate, 60-block half-life, k = 128.
    /// @return cfg The config.
    function _config() internal pure returns (PoolConfig memory cfg) {
        cfg = PoolConfig({
            bandBps: 200,
            thresholdBps: 2500,
            maxRatePips: 10_000,
            halfLifeBlocks: 60,
            minStayBlocks: 128,
            targetBid: TARGET,
            targetAsk: TARGET,
            curator: address(0)
        });
    }

    // ------------------------------------------------------------------------------------------------ steps

    /// @notice Step 1, baseline: the base book, LP A and LP B add liquidity, and LP A and LP B start incentive windows.
    ///         Both sides open above target; the positions then age past 128 blocks.
    function _step1Baseline() internal {
        tokenIdBase = _mint(-BASE_HALF, BASE_HALF, BASE_LIQUIDITY);
        tokenIdA = _mint(-WIDE_HALF, WIDE_HALF, LP_A_LIQUIDITY);
        tokenIdB = _mint(0, WIDE_HALF, LP_B_LIQUIDITY);
        incentives.register(_keyOf(-WIDE_HALF, WIDE_HALF, tokenIdA), ALL);
        incentives.register(_keyOf(0, WIDE_HALF, tokenIdB), ALL);
    }

    /// @notice Step 2, a withdrawal does not switch the surcharge on: LP B removes half its aged liquidity as its
    ///         block's first call (R-04).
    function _step2Withdraw() internal {
        _decrease(tokenIdB, LP_B_LIQUIDITY / 2);
    }

    /// @notice Step 2, the next block: a small buy, which opens the block and pays nothing.
    function _step2Probe() internal {
        _swap(false, PROBE_IN, 0);
    }

    /// @notice Step 3, a swap does: a large buy pushes the price past the base book into the thin ask.
    function _step3Push() internal {
        _swap(false, PUSH_IN, TickMath.getSqrtPriceAtTick(PUSHED_TICK));
    }

    /// @notice Step 3, the next block: it opens short on the ask side, and a buy pays the surcharge (C-01, C-03).
    function _step3Charged() internal {
        _swap(false, CHARGED_IN, 0);
    }

    /// @notice Step 4, JIT earns nothing: add, buy and remove in one transaction (D-03).
    function _step4Jit() internal {
        demoRouter.jit(
            key,
            ModifyLiquidityParams({
                tickLower: JIT_LOWER,
                tickUpper: JIT_UPPER,
                liquidityDelta: int256(uint256(JIT_LIQUIDITY)),
                salt: bytes32(0)
            }),
            SwapParams({
                zeroForOne: false, amountSpecified: CHARGED_IN, sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            })
        );
    }

    /// @notice Step 5, block N: the spoof adds young depth to the short ask band.
    function _step5Add() internal {
        _modifySpoof(int256(uint256(SPOOF_LIQUIDITY)));
    }

    /// @notice Step 5, block N + 1: a buy prices against the spoofed depth.
    function _step5Swap() internal {
        _swap(false, CHARGED_IN, 0);
    }

    /// @notice Step 5, block N + 2: the spoof leaves young and refunds the discount it created (X-01).
    function _step5Remove() internal {
        _modifySpoof(-int256(uint256(SPOOF_LIQUIDITY)));
    }

    /// @notice Step 6, the receipt is a primitive: LP B withdraws more while the ask side is short (E-03).
    function _step6Withdraw() internal {
        _decrease(tokenIdB, LP_B_LIQUIDITY / 4);
    }

    /// @notice Step 6, the next block: settle both positions and claim both windows; LP A is paid, LP B is not (E-04).
    /// @return paidA Paid to LP A, in token0.
    /// @return paidB Paid to LP B, in token0.
    function _step6Claim() internal returns (uint256 paidA, uint256 paidB) {
        bytes32 a = _keyOf(-WIDE_HALF, WIDE_HALF, tokenIdA);
        bytes32 b = _keyOf(0, WIDE_HALF, tokenIdB);
        hook.settle(key.toId(), a, ALL);
        hook.settle(key.toId(), b, ALL);
        paidA = incentives.claimIncentive(a, ALL);
        paidB = incentives.claimIncentive(b, ALL);
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Mints a PositionManager position to the actor.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param liquidity Liquidity.
    /// @return tokenId Its token id.
    function _mint(int24 lower, int24 upper, uint128 liquidity) internal returns (uint256 tokenId) {
        IPositionManager posm = IPositionManager(UnichainSepolia.POSITION_MANAGER);
        tokenId = posm.nextTokenId();
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            key, lower, upper, uint256(liquidity), type(uint128).max, type(uint128).max, _actor(), ""
        );
        params[1] = abi.encode(key.currency0, key.currency1);
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp + DEADLINE_SLACK);
    }

    /// @notice Removes liquidity from a PositionManager position and takes both tokens to the actor.
    /// @param tokenId The position.
    /// @param liquidity Liquidity to remove.
    function _decrease(uint256 tokenId, uint128 liquidity) internal {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint256(liquidity), uint128(0), uint128(0), "");
        params[1] = abi.encode(key.currency0, key.currency1, _actor());
        bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        IPositionManager(UnichainSepolia.POSITION_MANAGER)
            .modifyLiquidities(abi.encode(actions, params), block.timestamp + DEADLINE_SLACK);
    }

    /// @notice Adds or removes the spoof position through the modify router.
    /// @param delta Liquidity delta.
    function _modifySpoof(int256 delta) internal {
        PoolModifyLiquidityTest(UnichainSepolia.MODIFY_ROUTER)
            .modifyLiquidity(
                key,
                ModifyLiquidityParams({
                    tickLower: SPOOF_LOWER, tickUpper: SPOOF_UPPER, liquidityDelta: delta, salt: SPOOF_SALT
                }),
                ""
            );
    }

    /// @notice Swaps through the swap router.
    /// @param zeroForOne Direction; false is a buy of token0 with token1, which consumes the ask side.
    /// @param amountSpecified Negative for exact input.
    /// @param limit The price limit; zero for no limit.
    function _swap(bool zeroForOne, int256 amountSpecified, uint160 limit) internal {
        if (limit == 0) limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        PoolSwapTest(UnichainSepolia.SWAP_ROUTER)
            .swap(
                key,
                SwapParams({
                    zeroForOne: zeroForOne, amountSpecified: amountSpecified, sqrtPriceLimitX96: limit
                }),
                PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
                ""
            );
    }

    /// @notice The v4 position key of a PositionManager position.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param tokenId Its token id, which is its salt.
    /// @return The position key.
    function _keyOf(int24 lower, int24 upper, uint256 tokenId) internal pure returns (bytes32) {
        return
            V4Position.calculatePositionKey(UnichainSepolia.POSITION_MANAGER, lower, upper, bytes32(tokenId));
    }

    /// @notice The demo pool's id.
    /// @return The pool id.
    function _poolId() internal view returns (PoolId) {
        return key.toId();
    }

    /// @notice The PoolManager.
    /// @return The PoolManager.
    function _manager() internal pure returns (IPoolManager) {
        return IPoolManager(UnichainSepolia.POOL_MANAGER);
    }
}
