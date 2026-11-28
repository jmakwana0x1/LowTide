// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {MAX_WALK_STEPS, PoolConfig, Side} from "../../src/types/LowtideTypes.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LowtideFixture} from "./LowtideFixture.sol";

/// @title Books
/// @notice Named and random tick books built from real PositionManager positions, plus the helpers that measure
///         them three ways: `BandMeter`, the PoolManager's own swap, and the Python reference (TESTING 2).
/// @dev Every position is recorded, so closed-form contributions can be summed over the whole book (M-04) and
///      the book can be serialized for `reference/ffi_walk.py`.
abstract contract Books is LowtideFixture {
    using StateLibrary for IPoolManager;

    /// @notice Liquidity whose 2% ask depth at price 1 is about `DEFAULT_TARGET` (0.995 of it), in liquidity units.
    /// @dev Ask depth is `L * (sqrt(1.02) - 1)`, about `L * 0.00995`; bid depth `L * (1/sqrt(0.98) - 1)`, about
    ///      `L * 0.01015`. The named books are multiples of this unit.
    uint128 internal constant DEPTH_UNIT = 1e25;

    /// @notice Half-width of the named books' ranges, in ticks: about plus or minus 45%, far outside any band.
    int24 internal constant BOOK_HALF_WIDTH = 6000;

    /// @notice Dust liquidity per tick spacing in `floodedBand`.
    uint128 internal constant DUST = 1e9;

    /// @notice First tick of the liquidity beyond the band in `emptyBand`: beyond a 10% band at price 1.
    int24 internal constant BEYOND_BAND = 1200;

    /// @notice Price draw range for dust-only books, in ticks: nearly the whole usable range.
    int24 internal constant DUST_PRICE_TICK_RANGE = 880_000;

    /// @notice Price draw range for random books, in ticks. Keeps the tokens a 1e21-liquidity book needs
    ///         (about `L * 1.0001^(|tick| / 2)`) under the fixture's `TEST_SUPPLY`.
    int24 internal constant BOOK_PRICE_TICK_RANGE = 300_000;

    /// @notice LP fee tiers the hookless differential pools use, in pips.
    uint24[5] internal FEE_TIERS = [uint24(0), 100, 500, 3000, 10_000];

    /// @notice A recorded position.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param liquidity Liquidity.
    /// @param tokenId PositionManager token id.
    struct Position {
        int24 lower;
        int24 upper;
        uint128 liquidity;
        uint256 tokenId;
    }

    /// @notice The pool the current book lives on.
    PoolKey internal bookKey;
    /// @notice Id of `bookKey`.
    PoolId internal bookId;
    /// @notice Every live position in the current book.
    Position[] internal positions;

    // ------------------------------------------------------------------------------------------------ pools

    /// @notice Registers a pool on LOWTIDE through `createPool` and makes it the current book.
    /// @param bandBps Half-width of the band, in basis points.
    /// @param tickSpacing Tick spacing; must register for `bandBps`.
    /// @param sqrtPriceX96 Initial price, as sqrtPriceX96.
    function _newRegisteredPool(uint16 bandBps, int24 tickSpacing, uint160 sqrtPriceX96) internal {
        bookKey = PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token1)),
            fee: DEFAULT_LP_FEE,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(hook))
        });
        PoolConfig memory cfg = _defaultConfig();
        cfg.bandBps = bandBps;
        hook.createPool(bookKey, sqrtPriceX96, cfg);
        bookId = bookKey.toId();
        delete positions;
    }

    /// @notice Initializes a pool with no hook and makes it the current book.
    /// @dev The meter reads any pool; M-01 compares it with a hookless pool so that no hook delta can enter
    ///      the PoolManager's charge. Each call uses a fresh token pair, so a test can build many hookless pools
    ///      with the same fee, spacing and price without reusing a key.
    /// @param fee Static LP fee, in pips.
    /// @param tickSpacing Tick spacing.
    /// @param sqrtPriceX96 Initial price, as sqrtPriceX96.
    function _newHooklessPool(uint24 fee, int24 tickSpacing, uint160 sqrtPriceX96) internal {
        (MockERC20 a, MockERC20 b) = _freshPair();
        bookKey = PoolKey({
            currency0: Currency.wrap(address(a)),
            currency1: Currency.wrap(address(b)),
            fee: fee,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(0))
        });
        manager.initialize(bookKey, sqrtPriceX96);
        bookId = bookKey.toId();
        delete positions;
    }

    /// @notice Deploys, funds and approves a new sorted token pair for a hookless pool.
    /// @return lower The token with the lower address (currency0).
    /// @return higher The token with the higher address (currency1).
    function _freshPair() internal returns (MockERC20 lower, MockERC20 higher) {
        MockERC20 a = new MockERC20("Book A", "BKA", 18);
        MockERC20 b = new MockERC20("Book B", "BKB", 18);
        (lower, higher) = address(a) < address(b) ? (a, b) : (b, a);
        _fundBookToken(lower);
        _fundBookToken(higher);
    }

    /// @notice Mints `TEST_SUPPLY` and approves Permit2, the PositionManager (through Permit2) and the router.
    /// @param token The token.
    function _fundBookToken(MockERC20 token) internal {
        token.mint(address(this), TEST_SUPPLY);
        token.approve(address(permit2), type(uint256).max);
        token.approve(address(swapRouter), type(uint256).max);
        permit2.approve(address(token), address(posm), type(uint160).max, type(uint48).max);
    }

    /// @notice The smallest tick spacing that registers for a band, from `BandEdges.stepBound`.
    /// @param bandBps Half-width of the band, in basis points.
    /// @return spacing The smallest spacing with `stepBound(bandBps, spacing) <= MAX_WALK_STEPS`.
    function _minSpacing(uint16 bandBps) internal pure returns (int24 spacing) {
        uint256 r = BandEdges.stepBound(bandBps, 1) - 3;
        spacing = int24(int256(r / (MAX_WALK_STEPS - 2)));
        if (spacing == 0) spacing = 1;
        while (BandEdges.stepBound(bandBps, spacing) > MAX_WALK_STEPS) spacing++;
    }

    /// @notice A spacing that registers for `bandBps`: within eight of the smallest half the time, else anywhere
    ///         up to v4-core's maximum.
    /// @param bandBps Half-width of the band, in basis points.
    /// @param seed Entropy.
    /// @return Tick spacing with `stepBound(bandBps, spacing) <= MAX_WALK_STEPS`.
    function _drawSpacing(uint16 bandBps, uint256 seed) internal pure returns (int24) {
        int24 lo = _minSpacing(bandBps);
        uint256 hi = seed % 2 == 0 ? uint256(int256(lo)) + 8 : uint256(int256(TickMath.MAX_TICK_SPACING));
        return int24(int256(bound(seed >> 1, uint256(int256(lo)), hi)));
    }

    /// @notice An open price within `range` ticks of zero, off the tick grid.
    /// @param seed Entropy.
    /// @param range Half-width of the draw, in ticks.
    /// @return p Price, as sqrtPriceX96, strictly inside one tick interval.
    function _drawPrice(uint256 seed, int24 range) internal pure returns (uint160 p) {
        int24 t = int24(int256(bound(seed, 0, uint256(int256(2 * range))))) - range;
        uint160 lo = TickMath.getSqrtPriceAtTick(t);
        uint160 hi = TickMath.getSqrtPriceAtTick(t + 1);
        p = uint160(bound(seed >> 32, lo, hi - 1));
    }

    /// @notice Bitmap-word width, in compressed ticks: one word of `TickBitmap` covers 256 spacings.
    int24 internal constant WORD_SPACINGS = 256;

    /// @notice An open price for a random book: half the draws sit within half a band of a bitmap-word edge,
    ///         so walks cross word edges as well as initialized ticks (M-01 coverage).
    /// @dev The band spans about `R = stepBound(bandBps, 1) - 3` ticks on its wider side, so an edge within
    ///      `R / 2` ticks of the price lies inside the band on one side.
    /// @param seed Entropy.
    /// @param sp Tick spacing.
    /// @param bandBps Half-width of the band, in basis points.
    /// @return p Price, as sqrtPriceX96, off the tick grid and within `BOOK_PRICE_TICK_RANGE` ticks of zero.
    function _drawBookPrice(uint256 seed, int24 sp, uint16 bandBps) internal pure returns (uint160 p) {
        if (seed % 2 != 0) return _drawPrice(seed, BOOK_PRICE_TICK_RANGE);
        int256 word = int256(WORD_SPACINGS) * sp;
        int256 kMax = int256(BOOK_PRICE_TICK_RANGE) / word;
        int256 k = int256(bound(seed >> 8, 0, uint256(2 * kMax))) - kMax;
        int256 near = int256(BandEdges.stepBound(bandBps, 1) - 3) / 2;
        int256 t = k * word + int256(bound(seed >> 72, 0, uint256(2 * near))) - near;
        if (t > BOOK_PRICE_TICK_RANGE) t = BOOK_PRICE_TICK_RANGE;
        if (t < -BOOK_PRICE_TICK_RANGE) t = -BOOK_PRICE_TICK_RANGE;
        uint160 lo = TickMath.getSqrtPriceAtTick(int24(t));
        uint160 hi = TickMath.getSqrtPriceAtTick(int24(t) + 1);
        p = uint160(bound(seed >> 136, lo, hi - 1));
    }

    // ------------------------------------------------------------------------------------------------ positions

    /// @notice Mints a position on the current book through the PositionManager and records it.
    /// @dev Ticks are aligned down to the spacing and clamped to the usable range; an empty range widens by one
    ///      spacing.
    /// @param lower Lower tick, before alignment.
    /// @param upper Upper tick, before alignment.
    /// @param liquidity Liquidity to add.
    function _addPosition(int24 lower, int24 upper, uint128 liquidity) internal {
        int24 sp = bookKey.tickSpacing;
        lower = _align(lower, sp);
        upper = _align(upper, sp);
        if (upper <= lower) {
            if (lower + sp <= TickMath.maxUsableTick(sp)) upper = lower + sp;
            else lower = upper - sp;
        }
        uint256 tokenId = _mintPosition(bookKey, lower, upper, liquidity);
        positions.push(Position({lower: lower, upper: upper, liquidity: liquidity, tokenId: tokenId}));
    }

    /// @notice Burns the recorded position at `index` and forgets it.
    /// @param index Index into `positions`.
    function _removePosition(uint256 index) internal {
        _burnPosition(bookKey, positions[index].tokenId);
        positions[index] = positions[positions.length - 1];
        positions.pop();
    }

    /// @notice Rounds a tick down to a multiple of the spacing and into the usable range.
    /// @param t Tick.
    /// @param sp Tick spacing.
    /// @return Aligned tick.
    function _align(int24 t, int24 sp) internal pure returns (int24) {
        int24 minT = TickMath.minUsableTick(sp);
        int24 maxT = TickMath.maxUsableTick(sp);
        int24 a = t / sp * sp;
        if (a > t) a -= sp;
        if (a < minT) a = minT;
        if (a > maxT) a = maxT;
        return a;
    }

    // ------------------------------------------------------------------------------------------------ named books

    /// @notice Book `balanced`: both sides about twice the default target (TESTING 2).
    function _balanced() internal {
        _addPosition(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, 2 * DEPTH_UNIT);
    }

    /// @notice Book `thinAsk`: bid about twice the target, ask about 60% of it (TESTING 2).
    function _thinAsk() internal {
        _addPosition(-BOOK_HALF_WIDTH, 0, 2 * DEPTH_UNIT);
        _addPosition(0, BOOK_HALF_WIDTH, DEPTH_UNIT * 6 / 10);
    }

    /// @notice Book `thinBid`: ask about twice the target, bid about 60% of it (TESTING 2).
    function _thinBid() internal {
        _addPosition(-BOOK_HALF_WIDTH, 0, DEPTH_UNIT * 6 / 10);
        _addPosition(0, BOOK_HALF_WIDTH, 2 * DEPTH_UNIT);
    }

    /// @notice Book `floodedBand`: dust on every tick spacing from below the bid edge to above the ask edge, so
    ///         every spacing multiple in the band is initialized (TESTING 2, M-03).
    /// @param bandBps Half-width of the band, in basis points.
    function _floodedBand(uint16 bandBps) internal {
        (uint160 p, int24 tick,,) = manager.getSlot0(bookId);
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(p, bandBps);
        int24 sp = bookKey.tickSpacing;
        int24 lo = _align(TickMath.getTickAtSqrtPrice(eBid), sp) - sp;
        int24 hi = _align(eAsk >= TickMath.MAX_SQRT_PRICE ? tick : TickMath.getTickAtSqrtPrice(eAsk), sp) + sp;
        if (lo < TickMath.minUsableTick(sp)) lo = TickMath.minUsableTick(sp);
        if (hi > TickMath.maxUsableTick(sp)) hi = TickMath.maxUsableTick(sp);
        for (int24 t = lo; t < hi; t += sp) {
            _addPosition(t, t + sp, DUST);
        }
    }

    /// @notice Book `emptyBand`: no liquidity in the band on `side`, plenty beyond it and on the other side.
    /// @param side The side left empty.
    function _emptyBand(Side side) internal {
        if (side == Side.ASK) {
            _addPosition(-BOOK_HALF_WIDTH, 0, 2 * DEPTH_UNIT);
            _addPosition(BEYOND_BAND, BOOK_HALF_WIDTH, 2 * DEPTH_UNIT);
        } else {
            _addPosition(-BOOK_HALF_WIDTH, -BEYOND_BAND, 2 * DEPTH_UNIT);
            _addPosition(0, BOOK_HALF_WIDTH, 2 * DEPTH_UNIT);
        }
    }

    /// @notice A random book of `n` positions within `span` ticks of the price, with gaps between them.
    /// @dev Ported from KEEL `PoolHarness._randomBook` (commit c9a5533). Liquidity from 1e15 to 1e21.
    /// @param seed Entropy.
    /// @param n Number of positions.
    /// @param span Half-width of the scatter, in ticks.
    function _randomBook(uint256 seed, uint256 n, int24 span) internal {
        (, int24 tick,,) = manager.getSlot0(bookId);
        for (uint256 i; i < n; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            int24 a = tick + int24(int256(r % uint24(2 * span))) - span;
            int24 w = int24(int256((r >> 32) % uint24(span))) + 1;
            uint128 liq = uint128(1e15 + (r >> 64) % 1e21);
            _addPosition(a, a + w, liq);
        }
    }

    // ------------------------------------------------------------------------------------------------ measuring

    /// @notice The band edges around the current price.
    /// @param bandBps Half-width of the band, in basis points.
    /// @return eBid Bid edge, as sqrtPriceX96.
    /// @return eAsk Ask edge, as sqrtPriceX96.
    function _edges(uint16 bandBps) internal view returns (uint160 eBid, uint160 eAsk) {
        (uint160 p,,,) = manager.getSlot0(bookId);
        (eBid, eAsk) = BandEdges._bandEdges(p, bandBps);
    }

    /// @notice Walks the current book from its price to `target`.
    /// @param target Price to walk to, as sqrtPriceX96.
    /// @param depthTarget Early-stop depth; 0 walks to the target.
    /// @return m The walk record.
    function _walk(uint160 target, uint256 depthTarget) internal view returns (BandMeter.Walk memory m) {
        m = BandMeter.walk(
            manager,
            bookId,
            BandMeter.spotParams(manager, bookId, bookKey.tickSpacing, bookKey.fee, target, depthTarget)
        );
    }

    /// @notice Sum of every recorded position's closed-form contribution between the price and `target`.
    /// @param target Band edge, as sqrtPriceX96.
    /// @return sum Sum of contributions, in the side's input currency.
    /// @return n Positions whose range overlaps the walked interval (a nonzero real-valued contribution).
    function _sumContributions(uint160 target) internal view returns (uint256 sum, uint256 n) {
        (uint160 p,,,) = manager.getSlot0(bookId);
        for (uint256 i; i < positions.length; i++) {
            uint160 sl = TickMath.getSqrtPriceAtTick(positions[i].lower);
            uint160 su = TickMath.getSqrtPriceAtTick(positions[i].upper);
            sum += BandMeter.contributionAt(positions[i].liquidity, sl, su, p, target);
            (uint160 lo, uint160 hi) = target > p ? (p, target) : (target, p);
            if (su > lo && sl < hi) n++;
        }
    }

    /// @notice What the PoolManager charges to move the current book's price to `target`: an exact-input swap
    ///         with an unbounded amount and the limit at the target.
    /// @dev Ported from KEEL `PoolHarness._poolGrossIn` (commit c9a5533). Moves the pool's price.
    /// @param target Price limit, as sqrtPriceX96.
    /// @return Gross input, fee included, in the input currency.
    function _poolGrossIn(uint160 target) internal returns (uint256) {
        (uint160 p,,,) = manager.getSlot0(bookId);
        bool zeroForOne = target < p;
        BalanceDelta d = swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(uint256(type(uint128).max)),
                sqrtPriceLimitX96: target
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        int128 a = zeroForOne ? d.amount0() : d.amount1();
        return uint256(uint128(-a));
    }

    // ------------------------------------------------------------------------------------------------ reference

    /// @notice The current book in `reference/ffi_walk.py`'s format, read back from the PoolManager.
    /// @param target Price the reference walks to, as sqrtPriceX96.
    /// @return s "sqrt,tick,L,spacing,fee,target" then ";tick:gross:net" per initialized tick.
    function _bookArg(uint160 target) internal view returns (string memory s) {
        (uint160 p, int24 tick,,) = manager.getSlot0(bookId);
        s = string.concat(
            vm.toString(uint256(p)),
            ",",
            vm.toString(int256(tick)),
            ",",
            vm.toString(uint256(manager.getLiquidity(bookId))),
            ",",
            vm.toString(int256(bookKey.tickSpacing)),
            ",",
            vm.toString(uint256(bookKey.fee)),
            ",",
            vm.toString(uint256(target))
        );
        for (uint256 i; i < positions.length; i++) {
            s = _appendTick(s, positions[i].lower, i, true);
            s = _appendTick(s, positions[i].upper, i, false);
        }
    }

    /// @notice The recorded positions in `reference/ffi_contribution.py` mode `g` format.
    /// @return s "L:lower:upper" per position, joined by ";".
    function _positionsArg() internal view returns (string memory s) {
        for (uint256 i; i < positions.length; i++) {
            s = string.concat(
                s,
                i == 0 ? "" : ";",
                vm.toString(uint256(positions[i].liquidity)),
                ":",
                vm.toString(int256(positions[i].lower)),
                ":",
                vm.toString(int256(positions[i].upper))
            );
        }
    }

    /// @notice Runs a reference entrypoint with `python3 -I` and returns its ABI-encoded stdout.
    /// @param script Path under `reference/`.
    /// @param mode First argument, or empty for none.
    /// @param arg Last argument.
    /// @return out The decoded bytes.
    function _ffi(string memory script, string memory mode, string memory arg)
        internal
        returns (bytes memory out)
    {
        bool hasMode = bytes(mode).length != 0;
        string[] memory cmd = new string[](hasMode ? 5 : 4);
        cmd[0] = "python3";
        cmd[1] = "-I";
        cmd[2] = script;
        if (hasMode) cmd[3] = mode;
        cmd[cmd.length - 1] = arg;
        out = vm.ffi(cmd);
    }

    /// @notice Appends one initialized tick unless an earlier position already listed it.
    function _appendTick(string memory s, int24 t, uint256 i, bool isLower)
        private
        view
        returns (string memory)
    {
        for (uint256 j; j < i; j++) {
            if (positions[j].lower == t || positions[j].upper == t) return s;
        }
        if (!isLower && positions[i].lower == t) return s;
        (uint128 gross, int128 net) = manager.getTickLiquidity(bookId, t);
        if (gross == 0) return s;
        return string.concat(
            s, ";", vm.toString(int256(t)), ":", vm.toString(uint256(gross)), ":", vm.toString(int256(net))
        );
    }
}
