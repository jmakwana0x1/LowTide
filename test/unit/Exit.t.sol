// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {Entry, OpenState, Owed, RATE_SCALE, Receipt as DepthReceipt} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title ExitTest
/// @notice Properties R-04, R-05, X-04 and E-03 on the real PoolManager: aged removals credit their contribution to
///         `W`, young removals forfeit exactly what they earned (from `owed`, or from the withdrawal once claimed), and
///         the receipt records shortfall withdrawals (SPEC 5.1, 8.1, 8.2, 8.5, 9).
/// @dev Positions here are added through a direct router (`PoolModifyLiquidityTest`), so removals can be partial and
///      a position can hold several lots. The book is `thinAsk`, so ask swaps are surcharged. Expected forfeits are
///      SPEC 8.2 written out over the hook's entries, with contributions from `BandMeter.contributionAt` (M-04, M-05).
contract ExitTest is Books {
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    /// @notice Salt of the direct position.
    bytes32 internal constant SALT = bytes32(uint256(11));
    /// @notice Liquidity of one direct add, in liquidity units: small enough that the thin ask stays short.
    uint128 internal constant LOT = 4e23;
    /// @notice A surcharged ask swap, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice A bid probe that opens a block without a charge, in token0.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice Lower tick of the direct position: price 1, so it holds token1 only and contributes to the ask band.
    int24 internal constant LOWER = 0;
    /// @notice Salt of the poke position, a small out-of-band position whose zero-delta pokes open blocks.
    bytes32 internal constant POKE_SALT = bytes32(uint256(99));
    /// @notice Lower tick of the poke position: far below any band at price 1, so it contributes nothing.
    int24 internal constant POKE_LOWER = -BOOK_HALF_WIDTH;
    /// @notice Liquidity of the poke position, in liquidity units.
    uint128 internal constant POKE_LIQUIDITY = 1e18;
    /// @notice Positions with liquidity in the ask band at price 1: `thinAsk`'s ask position and the direct position
    ///         (the bid position ends at tick 0 and the poke position sits far below), the `n` of the M-04 gap.
    uint256 internal constant ASK_BAND_POSITIONS = 2;
    /// @notice Most surcharged blocks a forfeit fuzz builds.
    uint256 internal constant MAX_BLOCKS = 6;

    /// @notice The direct liquidity router.
    PoolModifyLiquidityTest internal router;

    /// @notice Registers the default 2% pool on `thinAsk`, rolls past the young window, and sets up the router.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        router = new PoolModifyLiquidityTest(manager);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({
                tickLower: POKE_LOWER,
                tickUpper: POKE_LOWER + DEFAULT_TICK_SPACING,
                liquidityDelta: int256(uint256(POKE_LIQUIDITY)),
                salt: POKE_SALT
            }),
            ""
        );
    }

    // ------------------------------------------------------------------------------------------------ R-04, R-05

    /// @notice Property R-04: an aged withdrawal, as the block's first call, leaves the rate unchanged and priced depth
    ///         unchanged within the M-04 gap at the next open, before decay.
    /// @dev The withdrawal is the block's first call and the next block opens with a zero-delta poke, so the price
    ///      never moves between the two opens.
    function test_R04_agedWithdrawalNeutral() public {
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        (, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint256 steps = _walk(eAsk, 0).steps;

        _modify(-int256(uint256(LOT / 2)));

        OpenState memory before = hook.openOf(bookId);
        (, uint256 w0Ask,) = hook.withheldOf(bookId);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        OpenState memory next = hook.openOf(bookId);
        uint256 undecayed = uint256(next.depthAsk) + w0Ask;
        assertGt(w0Ask, 0, "premise: the aged withdrawal is withheld");
        assertApproxEqAbs(
            undecayed,
            before.pricedAsk,
            steps + ASK_BAND_POSITIONS,
            "priced depth within the M-04 gap (steps + n)"
        );
        assertEq(_specRate(undecayed), before.rateAsk, "the rate is unchanged");
    }

    /// @notice Property R-05: a young withdrawal adds nothing to `W`, and priced depth returns to its level before the
    ///         liquidity arrived.
    /// @dev The add's own open measured the book before the lot arrived; every later open is a liquidity call, so the
    ///      price never moves.
    function test_R05_youngWithdrawalNeutral() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        OpenState memory before = hook.openOf(bookId);
        vm.roll(vm.getBlockNumber() + 1);

        _modify(-int256(uint256(LOT)));

        (uint256 w0Bid, uint256 w0Ask,) = hook.withheldOf(bookId);
        assertEq(w0Bid + w0Ask, 0, "a young withdrawal never adds to W");
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        assertEq(hook.openOf(bookId).pricedAsk, before.pricedAsk, "priced depth returns to its level");
    }

    // ------------------------------------------------------------------------------------------------ X-04

    /// @notice Property X-04: a young removal forfeits exactly what its amount earned, lots matched youngest first: with
    ///         two lots, removing more than the younger lot forfeits the younger lot whole and the rest from the older.
    /// @dev Domain: 1 to 6 surcharged blocks between the two adds and after them; removal of the whole younger lot plus
    ///      0 to all of the older. The removal block is opened first with a poke, so the last surcharged block's entry
    ///      exists when the expectation is computed.
    function testFuzz_X04_forfeitExact(uint256 seed) public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        uint256 olderBlock = vm.getBlockNumber();
        _surchargedBlocks(bound(seed, 1, MAX_BLOCKS));
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        uint256 youngerBlock = vm.getBlockNumber();
        _surchargedBlocks(bound(seed >> 8, 1, MAX_BLOCKS));
        uint128 fromOlder = uint128(bound(seed >> 16, 0, LOT));
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        uint256 expected1 = _specForfeit1(youngerBlock, LOT) + _specForfeit1(olderBlock, fromOlder);
        DepthReceipt memory before = hook.receiptOf(bookId, _key());

        _modify(-int256(uint256(LOT + fromOlder)));

        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        assertEq(r.forfeited0 - before.forfeited0, 0, "no bid entries");
        assertEq(
            r.forfeited1 - before.forfeited1,
            expected1,
            "forfeit = what the young amount earned, youngest first"
        );
    }

    /// @notice Property X-04 with SPEC 8.2: once the owner has claimed a young amount's earnings, its forfeit is taken
    ///         from the withdrawal instead: the LP receives that much less, the hook's claims rise by it, and it joins
    ///         this block's `S`.
    function test_X04_claimedForfeitTakenFromWithdrawal() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        uint256 addBlock = vm.getBlockNumber();
        _surchargedBlocks(3);
        vm.roll(vm.getBlockNumber() + 1);
        _probe();
        vm.prank(address(router));
        (, uint256 claimed1) = hook.claim(bookId, _key(), address(router), type(uint256).max);
        uint256 expected1 = _specForfeit1(addBlock, LOT);
        uint256 claimsBefore = manager.balanceOf(address(hook), bookKey.currency1.toId());
        uint256 sBefore = hook.openOf(bookId).surchargeAsk;

        _modify(-int256(uint256(LOT)));

        (,, Owed memory owed) = hook.positionOf(bookId, _key());
        assertGt(claimed1, 0, "premise: the young amount earned and claimed");
        assertEq(expected1, claimed1, "premise: everything earned was claimed");
        assertEq(owed.owed1, 0, "owed never goes negative");
        assertEq(
            manager.balanceOf(address(hook), bookKey.currency1.toId()) - claimsBefore, expected1, "taken back"
        );
        assertEq(hook.openOf(bookId).surchargeAsk - sBefore, expected1, "joins this block's S");
    }

    /// @notice Property D-01 with SPEC 8.2: a young amount removed in block `b` was present at `b`'s open, so its ask
    ///         contribution at `p_b` joins the forfeited depth, and `b`'s entry divides `S` by `D - X`: its share of `S`
    ///         is paid to the rest rather than stranded in the hook.
    /// @dev The removal block holds a surcharged swap and the forfeit, so `S_ask(b)` is positive; a poke in the next
    ///      block closes `b` into its entry. Expected values are SPEC 3 step 1 and 8.2 written out.
    function test_D01_youngExitShareRedistributed() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        _surchargedBlocks(2);
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, false, CHARGED_IN);
        OpenState memory o = hook.openOf(bookId);
        (, uint160 eAsk) = BandEdges._bandEdges(o.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint256 expectedX = BandMeter.contributionAt(
            LOT,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            o.sqrtPriceX96,
            eAsk
        );

        _modify(-int256(uint256(LOT)));
        OpenState memory closing = hook.openOf(bookId);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();

        Entry memory e = hook.entryAt(bookId, hook.entryCount(bookId) - 1);
        assertGt(expectedX, 0, "premise: the young lot was in the ask band");
        assertEq(closing.forfeitedAsk, expectedX, "X_ask(b) = c(x) at p_b");
        assertEq(e.blockNumber, o.blockNumber, "the entry is block b's");
        assertEq(
            e.wAsk,
            FullMath.mulDiv(closing.surchargeAsk, RATE_SCALE, closing.depthAsk - expectedX),
            "w_ask(b) = floor(S * 2^96 / (D - X))"
        );
    }

    // ------------------------------------------------------------------------------------------------ E-03

    /// @notice Property E-03: removing aged liquidity while the ask rate is positive adds its ask contribution at the
    ///         open price to `withdrawnInShortfallAsk`; the bid, whose rate is zero, records nothing.
    function test_E03_shortfallWithdrawalRecorded() public {
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _probe();
        OpenState memory o = hook.openOf(bookId);
        (, uint160 eAsk) = BandEdges._bandEdges(o.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint128 y = LOT / 4;
        uint256 expectedAsk = BandMeter.contributionAt(
            y,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            o.sqrtPriceX96,
            eAsk
        );

        _modify(-int256(uint256(y)));

        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        assertGt(o.rateAsk, 0, "premise: the ask is short");
        assertEq(o.rateBid, 0, "premise: the bid is not");
        assertEq(r.withdrawnInShortfallAsk, expectedAsk, "ask contribution recorded");
        assertEq(r.withdrawnInShortfallBid, 0, "nothing on the healthy bid");
    }

    /// @notice Property E-03, the other direction: removing young liquidity while the ask rate is positive records no
    ///         shortfall withdrawal; a young exit is priced by its forfeit, not counted as withdrawn depth.
    function test_E03_youngShortfallWithdrawalNotRecorded() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + 1);
        _probe();
        OpenState memory o = hook.openOf(bookId);

        _modify(-int256(uint256(LOT / 4)));

        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        assertGt(o.rateAsk, 0, "premise: the ask is short");
        assertEq(r.withdrawnInShortfallAsk, 0, "a young removal records nothing");
        assertEq(r.withdrawnInShortfallBid, 0, "nor on the bid");
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Adds or removes liquidity on the direct position `[LOWER, BOOK_HALF_WIDTH)`.
    /// @param delta The liquidity change.
    function _modify(int256 delta) internal {
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({
                tickLower: LOWER, tickUpper: BOOK_HALF_WIDTH, liquidityDelta: delta, salt: SALT
            }),
            ""
        );
    }

    /// @notice The direct position's v4 key.
    /// @return The key.
    function _key() internal view returns (bytes32) {
        return V4Position.calculatePositionKey(address(router), LOWER, BOOK_HALF_WIDTH, SALT);
    }

    /// @notice A zero-delta poke of the out-of-band poke position: opens the block without moving the price or the
    ///         band, and closes the previous block into its entry.
    function _poke() internal {
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({
                tickLower: POKE_LOWER,
                tickUpper: POKE_LOWER + DEFAULT_TICK_SPACING,
                liquidityDelta: 0,
                salt: POKE_SALT
            }),
            ""
        );
    }

    /// @notice A bid probe in the current block.
    function _probe() internal {
        _swap(bookKey, true, PROBE_IN);
    }

    /// @notice `n` blocks, each with a surcharged ask swap.
    /// @param n Blocks.
    function _surchargedBlocks(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _swap(bookKey, false, CHARGED_IN);
        }
    }

    /// @notice SPEC 8.2 written out for the ask side: what `amount` added at `addBlock` earned from every entry after
    ///         `addBlock` and before the current block.
    /// @param addBlock The lot's add block.
    /// @param amount The young amount.
    /// @return f Forfeit, in token1.
    function _specForfeit1(uint256 addBlock, uint128 amount) internal view returns (uint256 f) {
        uint256 n = hook.entryCount(bookId);
        for (uint256 i; i < n; i++) {
            Entry memory e = hook.entryAt(bookId, i);
            if (e.blockNumber <= addBlock || e.blockNumber >= vm.getBlockNumber() || e.wAsk == 0) continue;
            (, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, DEFAULT_BAND_BPS);
            uint256 c = BandMeter.contributionAt(
                amount,
                TickMath.getSqrtPriceAtTick(LOWER),
                TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
                e.sqrtPriceX96,
                eAsk
            );
            f += FullMath.mulDiv(c, e.wAsk, RATE_SCALE);
        }
    }

    /// @notice SPEC 5.3 written out at the default config: `floor(maxRatePips * num / den)` when `num > 0`.
    /// @param priced Priced depth, in token1.
    /// @return Rate, in pips.
    function _specRate(uint256 priced) internal pure returns (uint24) {
        uint256 den = uint256(DEFAULT_TARGET) * (10_000 - DEFAULT_THRESHOLD_BPS);
        if (priced * 10_000 >= den) return 0;
        return uint24(DEFAULT_MAX_RATE_PIPS * (den - priced * 10_000) / den);
    }
}
