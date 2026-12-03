// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {
    BlockRecord,
    EXPIRY_PER_OPEN,
    Entry,
    FLAG_EXACT_ASK,
    OpenState,
    Owed,
    PIPS,
    RATE_SCALE,
    Receipt as DepthReceipt
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title ExitTest
/// @notice Properties R-04, R-05, R-08, X-04 and E-03 on the real PoolManager: aged removals credit their contribution to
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
    /// @notice An exact input larger than any book here, so a swap with a price limit always reaches it.
    int256 internal constant SWEEP_IN = 1e30;
    /// @notice Salt of an aged direct position in the rate-in-force tests.
    bytes32 internal constant AGED_SALT = bytes32(uint256(31));
    /// @notice Salt of a young direct position in the rate-in-force tests.
    bytes32 internal constant YOUNG_SALT = bytes32(uint256(32));
    /// @notice Blocks between an aged withdrawal and a later add in the R-08 test.
    uint256 internal constant READD_DELAY = 10;
    /// @notice Salt of a two-sided direct position on `[-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH)`, which sets `W` on both sides.
    bytes32 internal constant TWO_SIDED_SALT = bytes32(uint256(41));
    /// @notice Salt of a position that adds and removes young in the R-05 tests.
    bytes32 internal constant FLASH_SALT = bytes32(uint256(42));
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

    /// @notice Property R-04, SPEC 14.19: at a band emptied down to rounding dust, the M-04 gap moves the rate by one
    ///         pip. The hook's rate at priced depth 1 floors to one pip below its rate at 0, the cap; at the default
    ///         target a gap of one unit moves the rate by at most one pip anywhere on the ramp.
    /// @dev Expected values are the SPEC 5.3 ramp written out (`_specRate`).
    function test_R04_emptiedBandMovesOnePip() public pure {
        uint24 atZero = RateCurve.rate(0, DEFAULT_TARGET, DEFAULT_THRESHOLD_BPS, DEFAULT_MAX_RATE_PIPS);
        uint24 atOne = RateCurve.rate(1, DEFAULT_TARGET, DEFAULT_THRESHOLD_BPS, DEFAULT_MAX_RATE_PIPS);

        assertEq(atZero, DEFAULT_MAX_RATE_PIPS, "an empty band prices at the cap");
        assertEq(atOne, DEFAULT_MAX_RATE_PIPS - 1, "one unit of dust floors one pip below it");
        assertEq(atZero, _specRate(0), "SPEC 5.3 at 0");
        assertEq(atOne, _specRate(1), "SPEC 5.3 at 1");
        uint256 shortAt = uint256(DEFAULT_TARGET) * (10_000 - DEFAULT_THRESHOLD_BPS) / 10_000;
        uint256[4] memory priced = [uint256(1), shortAt / 2, shortAt - 1, shortAt];
        for (uint256 i; i < priced.length; i++) {
            assertLe(
                _specRate(priced[i] - 1) - _specRate(priced[i]),
                1,
                "a one-unit gap moves the rate by at most one pip"
            );
        }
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

    /// @notice Property R-05: adding and removing liquidity in one block, from a position with no history, leaves
    ///         withheld depth where it was on both sides, and the next open's rate unchanged before decay.
    /// @dev The 6a security review's repro: before SPEC 1.1.23 the add consumed `W` and the same-block young removal
    ///      paid nothing and gave nothing back, so `W` was erased for free. The aged removal is the block's first call.
    function test_R05_flashAddKeepsWithheld() public {
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT)), TWO_SIDED_SALT);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), TWO_SIDED_SALT);
        OpenState memory before = hook.openOf(bookId);
        (uint256 w0Bid, uint256 w0Ask,) = hook.withheldOf(bookId);

        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT)), FLASH_SALT);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, -int256(uint256(LOT)), FLASH_SALT);

        (uint256 w1Bid, uint256 w1Ask,) = hook.withheldOf(bookId);
        assertGt(w0Bid, 0, "premise: bid W set");
        assertGt(w0Ask, 0, "premise: ask W set");
        assertEq(w1Bid, w0Bid, "bid W unchanged");
        assertEq(w1Ask, w0Ask, "ask W unchanged");
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        // Before decay, as R-04 is stated: the next open's depth plus the W the flash left undecayed.
        assertEq(
            _specRate(uint256(hook.openOf(bookId).depthAsk) + w1Ask), before.rateAsk, "the rate is unchanged"
        );
    }

    /// @notice Property R-05: a young exit drawing part of a lot gives back that share of what the lot's add consumed,
    ///         rounded down, on both sides.
    /// @dev Same block throughout, so no decay applies: expected values are SPEC 5.1 written out, `W - u + floor(u *
    ///      x / L)` with `u = min(W, c)`, and the contributions from `BandMeter.contributionAt` (M-04, M-05).
    function test_R05_youngExitGivesBackConsumed() public {
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT)), TWO_SIDED_SALT);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), TWO_SIDED_SALT);
        (uint256 w0Bid, uint256 w0Ask,) = hook.withheldOf(bookId);
        (uint256 cBid, uint256 cAsk) = _twoSided(LOT / 4, hook.openOf(bookId).sqrtPriceX96);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT / 4)), FLASH_SALT);

        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, -int256(uint256(LOT / 12)), FLASH_SALT);

        (uint256 w1Bid, uint256 w1Ask,) = hook.withheldOf(bookId);
        assertGt(w0Bid, cBid, "premise: the add consumes its whole bid contribution");
        assertGt(w0Ask, cAsk, "premise: the add consumes its whole ask contribution");
        // A third of the lot leaves: the share given back is floor(u * (L / 3) / L) with L = LOT / 4.
        assertEq(w1Bid, w0Bid - cBid + cBid * (LOT / 12) / (LOT / 4), "bid: W - u + floor(u * x / L)");
        assertEq(w1Ask, w0Ask - cAsk + cAsk * (LOT / 12) / (LOT / 4), "ask: W - u + floor(u * x / L)");
    }

    /// @notice Property R-08: an add by another position consumes withheld depth by its own contribution on both
    ///         sides, floored at zero, and rebases `W` at the add's block.
    /// @dev An aged withdrawal of half a two-sided lot sets `W` on both sides; in the same block a quarter lot is added
    ///      by a second position, so no decay applies and the expected values are SPEC 5.1 written out, `W - c`. Later,
    ///      half a lot added by a third position floors both sides at zero and rebases `W` at its block.
    function test_R08_readdConsumesWithheld() public {
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT)), TWO_SIDED_SALT);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), TWO_SIDED_SALT);
        (uint256 w0Bid, uint256 w0Ask,) = hook.withheldOf(bookId);
        (uint256 cBid, uint256 cAsk) = _twoSided(LOT / 4, hook.openOf(bookId).sqrtPriceX96);

        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT / 4)), AGED_SALT);

        (uint256 w1Bid, uint256 w1Ask,) = hook.withheldOf(bookId);
        assertGt(w0Bid, cBid, "premise: the quarter lot leaves some bid W");
        assertGt(w0Ask, cAsk, "premise: the quarter lot leaves some ask W");
        assertEq(w1Bid, w0Bid - cBid, "bid: W less the add's contribution");
        assertEq(w1Ask, w0Ask - cAsk, "ask: W less the add's contribution");
        vm.roll(vm.getBlockNumber() + READD_DELAY);
        _modifyAt(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, int256(uint256(LOT / 2)), YOUNG_SALT);
        (uint256 w2Bid, uint256 w2Ask, uint256 b2) = hook.withheldOf(bookId);
        assertEq(w2Bid + w2Ask, 0, "floored at zero on both sides");
        assertEq(b2, vm.getBlockNumber(), "rebased at the add's block");
    }

    /// @notice Property R-08: removing aged liquidity and re-adding it in the same block, from another position, never
    ///         leaves priced depth above its level before the cycle, beyond the M-04 gap.
    /// @dev Before SPEC 1.1.22 the cycle counted the depth twice, once in `D` and once in `W`, and suppressed the rate.
    ///      The removal is the block's first call, so both changes happen at one open price and the contributions match.
    function test_R08_cycleNeverInflatesPriced() public {
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        (, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint256 steps = _walk(eAsk, 0).steps;

        _modify(-int256(uint256(LOT / 2)));
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT / 2)), AGED_SALT);

        OpenState memory before = hook.openOf(bookId);
        (, uint256 w0Ask,) = hook.withheldOf(bookId);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        OpenState memory next = hook.openOf(bookId);
        assertEq(w0Ask, 0, "the re-add consumed the withdrawal's W");
        assertApproxEqAbs(
            // The re-adding position is a third position in the ask band, so the M-04 gap's n grows by one.
            next.pricedAsk,
            before.pricedAsk,
            steps + ASK_BAND_POSITIONS + 1,
            "priced depth within the M-04 gap"
        );
        assertEq(next.rateAsk, before.rateAsk, "the rate is unchanged");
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
        uint256 expected1 = _specForfeitCombined1(olderBlock, fromOlder, youngerBlock, LOT);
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
        uint256 refund1 = _specRefund1(addBlock, LOT);
        uint256 claimsBefore = manager.balanceOf(address(hook), bookKey.currency1.toId());
        uint256 sBefore = hook.openOf(bookId).surchargeAsk;

        _modify(-int256(uint256(LOT)));

        (,, Owed memory owed) = hook.positionOf(bookId, _key());
        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        assertGt(claimed1, 0, "premise: the young amount earned and claimed");
        assertEq(expected1, claimed1, "premise: everything earned was claimed");
        assertEq(owed.owed1, 0, "owed never goes negative");
        assertEq(r.forfeited1, expected1, "the whole forfeit is collected");
        assertEq(
            manager.balanceOf(address(hook), bookKey.currency1.toId()) - claimsBefore,
            expected1 + refund1,
            "taken back: the claimed forfeit, after the refund"
        );
        assertEq(hook.openOf(bookId).surchargeAsk - sBefore, expected1 + refund1, "both join this block's S");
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

    // ------------------------------------------------------------------------------------------------ R-03, X-02

    /// @notice Property R-03: a young exit raises the rest of its block's rate on the side it left: a swap after it pays
    ///         `rate(P - X)`, above the rate the open stored.
    /// @dev The remove-before-swap spoof: a lot added in one block and removed as the next block's first call, before
    ///      any swap, so the open measured it and the rate was suppressed. Expected values are SPEC 5.3 and 6.1 written
    ///      out over the stored open.
    function test_R03_youngExitRaisesRate() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + 1);
        _modify(-int256(uint256(LOT)));
        OpenState memory o = hook.openOf(bookId);
        uint24 raised = _specRate(o.pricedAsk > o.forfeitedAsk ? o.pricedAsk - o.forfeitedAsk : 0);
        uint256 claims = manager.balanceOf(address(hook), bookKey.currency1.toId());

        _swap(bookKey, false, CHARGED_IN);

        uint256 fee = manager.balanceOf(address(hook), bookKey.currency1.toId()) - claims;
        assertGt(o.forfeitedAsk, 0, "premise: the exit left forfeited ask depth");
        assertGt(raised, o.rateAsk, "premise: the lot suppressed the open's ask rate");
        assertEq(fee, _specFeeIn(uint256(-CHARGED_IN), raised), "the swap pays rate(P - X)");
    }

    /// @notice Property X-02: the remove-before-swap spoof never profits. Its refund and forfeit are zero, and its swap
    ///         pays exactly what it would have paid had the lot never been added, so its saving is zero.
    /// @dev The counterfactual is the open's priced depth less the lot's own contribution at the open price, SPEC 4.4;
    ///      the whole lot was present at the open and left, so `X = c`.
    function test_X02_removeBeforeSwapNeverProfits() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + 1);
        _modify(-int256(uint256(LOT)));
        OpenState memory o = hook.openOf(bookId);
        (, uint160 eAsk) = BandEdges._bandEdges(o.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint256 c = BandMeter.contributionAt(
            LOT,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            o.sqrtPriceX96,
            eAsk
        );
        uint256 counterfactual = _specFeeIn(uint256(-CHARGED_IN), _specRate(o.pricedAsk - c));
        uint256 claims = manager.balanceOf(address(hook), bookKey.currency1.toId());

        _swap(bookKey, false, CHARGED_IN);

        uint256 fee = manager.balanceOf(address(hook), bookKey.currency1.toId()) - claims;
        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        uint256 saved = counterfactual > fee ? counterfactual - fee : 0;
        assertGt(_specRate(o.pricedAsk - c), o.rateAsk, "premise: the spoof suppressed the open's rate");
        assertEq(r.refunded1 + r.forfeited1, 0, "premise: the exit paid nothing back");
        assertEq(saved, 0, "and saved nothing: net <= 0");
    }

    /// @notice Property X-02: a spoof split into two lots that exits around its swap never profits. Removing the first lot
    ///         raises the rate; the swap pays it; the second lot's refund nets the first lot's forfeited depth, so it is
    ///         not credited with that raise (SPEC 8.3).
    /// @dev Saved is the spoof's own discount: SPEC 6.1's fee on the swap at the rate without either lot, less the fee
    ///      it paid. Paid back is both lots' refunds and forfeits, the token0 part valued at the open price, rounded
    ///      down. The allowance is one base unit per swap and per lot.
    function test_X02_splitExitAroundSwapNeverProfits() public {
        bytes32 saltA = bytes32(uint256(21));
        bytes32 saltB = bytes32(uint256(22));
        vm.roll(vm.getBlockNumber() + 1);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT / 2)), saltA);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT / 2)), saltB);
        vm.roll(vm.getBlockNumber() + 1);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), saltA);
        OpenState memory o = hook.openOf(bookId);
        (, uint160 eAsk) = BandEdges._bandEdges(o.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint256 c = BandMeter.contributionAt(
            LOT,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            o.sqrtPriceX96,
            eAsk
        );
        uint256 claims = manager.balanceOf(address(hook), bookKey.currency1.toId());
        _swap(bookKey, false, CHARGED_IN);
        uint256 fee = manager.balanceOf(address(hook), bookKey.currency1.toId()) - claims;

        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), saltB);

        uint256 paid = _paidBack(saltA, o.sqrtPriceX96) + _paidBack(saltB, o.sqrtPriceX96);
        uint256 counterfactual =
            _specFeeIn(uint256(-CHARGED_IN), _specRate(o.pricedAsk > c ? o.pricedAsk - c : 0));
        uint256 saved = counterfactual > fee ? counterfactual - fee : 0;
        assertGt(saved, 0, "premise: the second lot suppressed the swap's rate");
        assertLe(saved, paid + 3, "saved <= refunds + forfeits + one unit per swap and per lot");
    }

    // ------------------------------------------------------------------------------------------------ X-01, X-07

    /// @notice Property X-01: a young lot present while the ask is short and surcharged refunds, for each block it was
    ///         present at, `max(individual, share)` of SPEC 8.3, taken in token1 from the withdrawal, joining this
    ///         block's `S_ask` and the receipt's `refunded1`.
    /// @dev Expected values are SPEC 8.3 written out over the hook's ring records (`_specRefund1`), with the
    ///      counterfactual ramp unfloored and the fees actually charged, `F`, read from the ring record.
    function test_X01_refundMatchesSpec() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        uint256 addBlock = vm.getBlockNumber();
        _surchargedBlocks(3);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        uint256 expected1 = _specRefund1(addBlock, LOT);
        uint256 sBefore = hook.openOf(bookId).surchargeAsk;

        _modify(-int256(uint256(LOT)));

        DepthReceipt memory r = hook.receiptOf(bookId, _key());
        assertGt(expected1, 0, "premise: the young lot suppressed part of the ask surcharge");
        assertEq(r.refunded1, expected1, "refund = SPEC 8.3 over the lot's blocks");
        assertEq(r.refunded0, 0, "no bid surcharge, no bid refund");
        assertGe(hook.openOf(bookId).surchargeAsk - sBefore, expected1, "the refund joins S_ask");
    }

    /// @notice Property X-07: the ghost book holds exactly the unexpired lots: an add writes `+x` at its lower tick and
    ///         `-x` at its upper tick and joins `active` when its range holds the pointer's tick; a partial removal
    ///         reverses what it draws.
    function test_X07_ghostTracksLots() public {
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        int128 x = int128(uint128(LOT));

        (,,, uint256 queuedBefore) = hook.ghostOf(bookId);
        _modify(int256(uint256(LOT)));
        (int24 tick, uint128 active,, uint256 queued) = hook.ghostOf(bookId);
        int128 netLower = hook.youngNetAt(bookId, LOWER);
        int128 netUpper = hook.youngNetAt(bookId, BOOK_HALF_WIDTH);
        _modify(-int256(uint256(LOT / 4)));
        (, uint128 activeAfter,,) = hook.ghostOf(bookId);

        assertEq(tick, 0, "premise: the pointer sits at price 1");
        assertEq(netLower, x, "+x at the lower tick");
        assertEq(netUpper, -x, "-x at the upper tick");
        assertEq(active, LOT, "the range holds the pointer's tick");
        assertEq(queued - queuedBefore, 1, "one lot queued");
        assertEq(activeAfter, LOT - LOT / 4, "a removal reverses its draw");
        assertEq(hook.youngNetAt(bookId, LOWER), x - int128(uint128(LOT / 4)), "and its net");
    }

    /// @notice Property X-07: `Yhat` at an open lies in `[exact - steps, exact]`, where `exact` is the young lot's
    ///         exact ask contribution; `cup` and the down-rounded contribution bracket the exact value.
    function test_X07_yhatWithinWalkSteps() public {
        vm.roll(vm.getBlockNumber() + 1);
        _modify(int256(uint256(LOT)));
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        (, uint160 eAsk) = BandEdges._bandEdges(rec.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint160 sl = TickMath.getSqrtPriceAtTick(LOWER);
        uint160 su = TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH);
        uint256 down = BandMeter.contributionAt(LOT, sl, su, rec.sqrtPriceX96, eAsk);
        uint256 steps = _walk(eAsk, 0).steps;

        uint256 yhat = rec.youngAsk;

        assertGt(yhat, 0, "premise: the young lot is in the ask band");
        assertLe(yhat, BandMeter.contributionAtUp(LOT, sl, su, rec.sqrtPriceX96, eAsk), "Yhat <= exact");
        assertGe(yhat + steps + 1, down, "Yhat >= exact - steps");
        assertEq(rec.youngBid, 0, "nothing young on the bid");
    }

    /// @notice Property X-07: an open expires at most `EXPIRY_PER_OPEN` matured lots, leaving the rest in the ghost
    ///         book until `expire` catches up; expiry empties the ghost book of what the lots still hold.
    function test_X07_backlogOverstatesYhat() public {
        vm.roll(vm.getBlockNumber() + 1);
        uint256 lots = EXPIRY_PER_OPEN + 2;
        for (uint256 i; i < lots; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _modify(int256(uint256(LOT / lots)));
        }
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + lots);
        (,, uint256 headBefore,) = hook.ghostOf(bookId);

        _poke();
        (,, uint256 headAfterOpen,) = hook.ghostOf(bookId);
        (, uint128 backlogActive,,) = hook.ghostOf(bookId);
        uint256 expired = hook.expire(bookId, lots);
        (, uint128 activeAfter, uint256 head, uint256 queued) = hook.ghostOf(bookId);

        assertEq(headAfterOpen - headBefore, EXPIRY_PER_OPEN, "the open expires at most EXPIRY_PER_OPEN");
        assertGt(backlogActive, 0, "the backlog is still in the ghost book");
        assertEq(expired, queued - headAfterOpen, "expire catches up the rest");
        assertGe(expired, lots - EXPIRY_PER_OPEN, "including the test's own backlog");
        assertEq(head, queued, "queue current");
        assertEq(activeAfter, 0, "ghost book empty");
        assertEq(hook.youngNetAt(bookId, LOWER), 0, "no young net left");
    }

    /// @notice Property X-07: with a lagging queue, `Yhat` at an open is at least its value once the queue is current:
    ///         matured lots left in the ghost book can only overstate it.
    /// @dev More matured lots than two opens expire, plus one fresh young lot so the ring is active and the open walks
    ///      the ghost book. The same block is opened twice from one state snapshot: once with the backlog, once after
    ///      `expire` catches it up.
    function test_X07_backlogYhatAtLeastCurrent() public {
        uint256 lots = 2 * EXPIRY_PER_OPEN + 3;
        for (uint256 i; i < lots; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _modify(int256(uint256(LOT / lots)));
        }
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + lots);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT / lots)), bytes32(uint256(7)));
        vm.roll(vm.getBlockNumber() + 1);
        uint256 state = vm.snapshotState();
        _poke();
        uint256 lagging = hook.blockRecordOf(bookId, vm.getBlockNumber()).youngAsk;
        (,, uint256 head, uint256 queued) = hook.ghostOf(bookId);
        vm.revertToState(state);

        hook.expire(bookId, type(uint256).max);
        _poke();

        uint256 current = hook.blockRecordOf(bookId, vm.getBlockNumber()).youngAsk;
        assertLt(head, queued - 1, "premise: a backlog remains after the open");
        assertGt(current, 0, "premise: the fresh lot is measured");
        assertGt(lagging, current, "a backlog overstates Yhat, never understates it");
    }

    /// @notice Property X-07: the pointer follows v4's tick convention at an exact tick price: a price that rises to
    ///         exactly a young range's lower tick lands `slot0` on that tick, inside the range; one that falls to it lands
    ///         one tick below, outside.
    function test_X07_pointerAtTickBoundary() public {
        int24 lower = DEFAULT_TICK_SPACING;
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({
                tickLower: lower,
                tickUpper: lower + DEFAULT_TICK_SPACING,
                liquidityDelta: int256(uint256(LOT)),
                salt: SALT
            }),
            ""
        );
        uint160 atLower = TickMath.getSqrtPriceAtTick(lower);
        _swapTo(false, atLower);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        (int24 upTick, uint128 upActive,,) = hook.ghostOf(bookId);
        _swapTo(false, TickMath.getSqrtPriceAtTick(lower + DEFAULT_TICK_SPACING / 2));
        _swapTo(true, atLower);
        vm.roll(vm.getBlockNumber() + 1);

        _poke();

        (int24 downTick, uint128 downActive,,) = hook.ghostOf(bookId);
        assertEq(upTick, lower, "rising to the tick lands on it");
        assertEq(upActive, LOT, "inside [lower, upper)");
        assertEq(downTick, lower - 1, "falling to the tick lands below it");
        assertEq(downActive, 0, "outside the range");
    }

    /// @notice Property X-06: lots placed just outside the band, where the open measures nothing of them, then moved
    ///         into it by the price, are measured at the next open by the ghost walk and, removed young, refund at least
    ///         that block's joint discount `J` together, however they are split.
    /// @dev Three lots one spacing above the ask edge; one block's swap lifts the price two spacings, so the next open's
    ///      band covers them; a surcharged ask swap in that block makes `V`. `J` is SPEC 8.3 written out over the ring
    ///      record of that block; the token0 part of the refunds is valued at its open price, rounded down.
    function test_X06_movedInLotsPayJoint() public {
        int24 sp = DEFAULT_TICK_SPACING;
        int24 lower = 4 * sp;
        uint256 parts = 3;
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        for (uint256 i; i < parts; i++) {
            _modifyAt(lower, lower + sp, int256(uint256(LOT / parts)), bytes32(i + 1));
        }
        vm.roll(vm.getBlockNumber() + 1);
        _swapTo(false, TickMath.getSqrtPriceAtTick(2 * sp));
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, false, CHARGED_IN);
        uint256 q = vm.getBlockNumber();
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        BlockRecord memory rec = hook.blockRecordOf(bookId, q);
        uint256 j = _specDiscount(
            rec.volumeAsk, rec.pricedAsk > rec.youngAsk ? rec.pricedAsk - rec.youngAsk : 0, rec.feesAsk
        );
        uint256 refunds;

        for (uint256 i; i < parts; i++) {
            _modifyAt(lower, lower + sp, -int256(uint256(LOT / parts)), bytes32(i + 1));
            DepthReceipt memory r = hook.receiptOf(
                bookId, V4Position.calculatePositionKey(address(router), lower, lower + sp, bytes32(i + 1))
            );
            refunds += r.refunded1
            + FullMath.mulDiv(
                FullMath.mulDiv(r.refunded0, rec.sqrtPriceX96, 1 << 96), rec.sqrtPriceX96, 1 << 96
            );
        }

        assertGt(rec.youngAsk, 0, "premise: the moved-in lots are measured at the open");
        assertGt(j, 0, "premise: a positive joint discount");
        assertGe(refunds, j, "the split lots refund at least J");
    }

    /// @notice Property E-03 with SPEC 8.5: a shortfall is judged by the rate in force. A young lot keeps the ask's open
    ///         rate at zero; once it exits young, the rate in force is positive, and an aged withdrawal after it in the
    ///         same block is recorded as withdrawn in shortfall.
    /// @dev Expected values are SPEC 4.4's contribution at the open price and SPEC 5.3's ramp over the stored open.
    function test_E03_shortfallUsesRateInForce() public {
        bytes32 agedSalt = bytes32(uint256(31));
        bytes32 youngSalt = bytes32(uint256(32));
        uint128 young = uint128(DEPTH_UNIT / 2);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT)), agedSalt);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(young)), youngSalt);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        OpenState memory atOpen = hook.openOf(bookId);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(young)), youngSalt);
        OpenState memory raised = hook.openOf(bookId);
        (, uint160 eAsk) = BandEdges._bandEdges(atOpen.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint256 expectedAsk = BandMeter.contributionAt(
            LOT / 2,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            atOpen.sqrtPriceX96,
            eAsk
        );

        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(LOT / 2)), agedSalt);

        DepthReceipt memory r = hook.receiptOf(
            bookId, V4Position.calculatePositionKey(address(router), LOWER, BOOK_HALF_WIDTH, agedSalt)
        );
        assertEq(atOpen.rateAsk, 0, "premise: the young lot kept the ask's open rate at zero");
        assertGt(
            _specRate(raised.pricedAsk - raised.forfeitedAsk),
            0,
            "premise: its exit made the rate in force positive"
        );
        assertEq(r.withdrawnInShortfallAsk, expectedAsk, "the aged withdrawal is a shortfall withdrawal");
    }

    /// @notice Property E-03 with SPEC 9: liquidity added after a young exit made the ask's rate in force positive
    ///         counts as added in shortfall, though the open's rate was zero.
    /// @dev Expected values are SPEC 4.4's contribution at the open price.
    function test_E03_addInShortfallUsesRateInForce() public {
        uint128 young = uint128(DEPTH_UNIT / 2);
        vm.roll(vm.getBlockNumber() + 1);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(young)), YOUNG_SALT);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        OpenState memory atOpen = hook.openOf(bookId);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(young)), YOUNG_SALT);
        uint256 expectedAsk = _askContribution(LOT, atOpen.sqrtPriceX96);

        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT)), AGED_SALT);

        DepthReceipt memory r = hook.receiptOf(bookId, _keyOf(AGED_SALT));
        assertEq(atOpen.rateAsk, 0, "premise: the young lot kept the ask's open rate at zero");
        assertEq(r.addedInShortfallAsk, expectedAsk, "the add after the exit is in shortfall");
    }

    /// @notice Property E-03 with SPEC 8.5: a removal that is part young and part aged judges its aged part against the
    ///         rate its own young part raised, exactly as if the two were removed in separate calls.
    /// @dev Expected values are SPEC 4.4's contribution at the open price.
    function test_E03_mixedRemovalUsesOwnRaise() public {
        uint128 young = uint128(DEPTH_UNIT / 2);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(LOT)), AGED_SALT);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        _modifyAt(LOWER, BOOK_HALF_WIDTH, int256(uint256(young)), AGED_SALT);
        vm.roll(vm.getBlockNumber() + 1);
        _poke();
        OpenState memory atOpen = hook.openOf(bookId);
        uint256 expectedAsk = _askContribution(LOT, atOpen.sqrtPriceX96);

        _modifyAt(LOWER, BOOK_HALF_WIDTH, -int256(uint256(young) + LOT), AGED_SALT);

        DepthReceipt memory r = hook.receiptOf(bookId, _keyOf(AGED_SALT));
        assertEq(atOpen.rateAsk, 0, "premise: the young part kept the ask's open rate at zero");
        assertEq(r.withdrawnInShortfallAsk, expectedAsk, "the aged part is judged after its own young exit");
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice The direct position's ask contribution on `[LOWER, BOOK_HALF_WIDTH)` at an open price (SPEC 4.4).
    /// @param liquidity The liquidity.
    /// @param sqrtPriceX96 The open price.
    /// @return The contribution, in token1.
    function _askContribution(uint128 liquidity, uint160 sqrtPriceX96) internal pure returns (uint256) {
        (, uint160 eAsk) = BandEdges._bandEdges(sqrtPriceX96, DEFAULT_BAND_BPS);
        return BandMeter.contributionAt(
            liquidity,
            TickMath.getSqrtPriceAtTick(LOWER),
            TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
            sqrtPriceX96,
            eAsk
        );
    }

    /// @notice Both sides' contributions of a position on `[-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH)` at an open price
    ///         (SPEC 4.4).
    /// @param liquidity The liquidity.
    /// @param sqrtPriceX96 The open price.
    /// @return cBid The bid contribution, in token0.
    /// @return cAsk The ask contribution, in token1.
    function _twoSided(uint128 liquidity, uint160 sqrtPriceX96)
        internal
        pure
        returns (uint256 cBid, uint256 cAsk)
    {
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(sqrtPriceX96, DEFAULT_BAND_BPS);
        uint160 sl = TickMath.getSqrtPriceAtTick(-BOOK_HALF_WIDTH);
        uint160 su = TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH);
        cBid = BandMeter.contributionAt(liquidity, sl, su, sqrtPriceX96, eBid);
        cAsk = BandMeter.contributionAt(liquidity, sl, su, sqrtPriceX96, eAsk);
    }

    /// @notice The v4 key of a direct-router position on `[LOWER, BOOK_HALF_WIDTH)`.
    /// @param salt The position's salt.
    /// @return The key.
    function _keyOf(bytes32 salt) internal view returns (bytes32) {
        return V4Position.calculatePositionKey(address(router), LOWER, BOOK_HALF_WIDTH, salt);
    }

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

    /// @notice What a direct-router position on `[LOWER, BOOK_HALF_WIDTH)` paid back on exit, in token1: its refunds and
    ///         forfeits, the token0 part valued at `p`, rounded down.
    /// @param salt The position's salt.
    /// @param p The price to value token0 at, as sqrtPriceX96.
    /// @return The amount, in token1.
    function _paidBack(bytes32 salt, uint160 p) internal view returns (uint256) {
        DepthReceipt memory r = hook.receiptOf(
            bookId, V4Position.calculatePositionKey(address(router), LOWER, BOOK_HALF_WIDTH, salt)
        );
        uint256 token0 = r.refunded0 + r.forfeited0;
        return r.refunded1 + r.forfeited1 + FullMath.mulDiv(FullMath.mulDiv(token0, p, 1 << 96), p, 1 << 96);
    }

    /// @notice Adds or removes liquidity on any range and salt through the direct router.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param delta The liquidity change.
    /// @param salt The position's salt.
    function _modifyAt(int24 lower, int24 upper, int256 delta, bytes32 salt) internal {
        router.modifyLiquidity(
            bookKey,
            ModifyLiquidityParams({tickLower: lower, tickUpper: upper, liquidityDelta: delta, salt: salt}),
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

    /// @notice Swaps until the price reaches `limit` exactly: an exact-input swap larger than the book between.
    /// @param zeroForOne The direction.
    /// @param limit The price to stop at, as sqrtPriceX96.
    function _swapTo(bool zeroForOne, uint160 limit) internal {
        swapRouter.swap(
            bookKey,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -SWEEP_IN, sqrtPriceLimitX96: limit}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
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

    /// @notice SPEC 8.2 written out for the ask side with the per-block combined amount: at each entry after the older
    ///         add and before the current block, the young amount present at its open (`older` from `olderBlock`, plus
    ///         `younger` from `youngerBlock`) is priced as one amount.
    /// @param olderBlock The older lot's add block.
    /// @param older The amount drawn from the older lot.
    /// @param youngerBlock The younger lot's add block.
    /// @param younger The amount drawn from the younger lot.
    /// @return f Forfeit, in token1.
    function _specForfeitCombined1(uint256 olderBlock, uint128 older, uint256 youngerBlock, uint128 younger)
        internal
        view
        returns (uint256 f)
    {
        uint256 n = hook.entryCount(bookId);
        for (uint256 i; i < n; i++) {
            Entry memory e = hook.entryAt(bookId, i);
            if (e.blockNumber <= olderBlock || e.blockNumber >= vm.getBlockNumber() || e.wAsk == 0) continue;
            uint128 y = older + (e.blockNumber > youngerBlock ? younger : 0);
            (, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, DEFAULT_BAND_BPS);
            uint256 c = BandMeter.contributionAt(
                y,
                TickMath.getSqrtPriceAtTick(LOWER),
                TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH),
                e.sqrtPriceX96,
                eAsk
            );
            f += FullMath.mulDiv(c, e.wAsk, RATE_SCALE);
        }
    }

    /// @notice SPEC 8.3 written out for the ask side: for each ring record after `addBlock` up to the current block,
    ///         `max(individual, share)` on the amount `y`, with the counterfactual ramp unfloored and `F`, the fees charged.
    /// @param addBlock The lot's add block.
    /// @param y The young amount.
    /// @return refund Refund owed, in token1.
    function _specRefund1(uint256 addBlock, uint128 y) internal view returns (uint256 refund) {
        for (uint256 q = addBlock + 1; q <= vm.getBlockNumber(); q++) {
            BlockRecord memory rec = hook.blockRecordOf(bookId, q);
            if (rec.blockNumber != q || rec.flags & FLAG_EXACT_ASK == 0 || rec.volumeAsk == 0) continue;
            (, uint160 eAsk) = BandEdges._bandEdges(rec.sqrtPriceX96, DEFAULT_BAND_BPS);
            uint160 sl = TickMath.getSqrtPriceAtTick(LOWER);
            uint160 su = TickMath.getSqrtPriceAtTick(BOOK_HALF_WIDTH);
            uint256 c = BandMeter.contributionAt(y, sl, su, rec.sqrtPriceX96, eAsk);
            uint256 cup = BandMeter.contributionAtUp(y, sl, su, rec.sqrtPriceX96, eAsk);
            uint256 absent = rec.forfeitedAsk + c;
            uint256 individual = _specDiscount(
                rec.volumeAsk, rec.pricedAsk > absent ? rec.pricedAsk - absent : 0, rec.feesAsk
            );
            uint256 share;
            if (rec.youngAsk != 0) {
                uint256 j = _specDiscount(
                    rec.volumeAsk,
                    rec.pricedAsk > rec.youngAsk ? rec.pricedAsk - rec.youngAsk : 0,
                    rec.feesAsk
                );
                share = (j * cup + rec.youngAsk - 1) / rec.youngAsk;
            }
            refund += individual > share ? individual : share;
        }
    }

    /// @notice `max(0, floor(V * rate_u(P') / PIPS) - F)` at the default config, the SPEC 5.3 ramp unfloored (SPEC 8.3).
    /// @param volume Surcharged volume, in token1.
    /// @param pPrime Counterfactual priced depth, in token1.
    /// @param fees Fees actually charged on the side in the block, `F`.
    /// @return The discount, in token1.
    function _specDiscount(uint256 volume, uint256 pPrime, uint256 fees) internal pure returns (uint256) {
        uint256 den = uint256(DEFAULT_TARGET) * (10_000 - DEFAULT_THRESHOLD_BPS);
        if (pPrime * 10_000 >= den) return 0;
        uint256 counterfactual =
            FullMath.mulDiv(volume, DEFAULT_MAX_RATE_PIPS * (den - pPrime * 10_000), den * PIPS);
        return counterfactual > fees ? counterfactual - fees : 0;
    }

    /// @notice SPEC 6.1 written out: `ceil(A * r / (PIPS + r))`, waived when it would consume the whole input.
    /// @param a Gross input `A`, in the input currency.
    /// @param r Rate, in pips.
    /// @return The fee, in the input currency.
    function _specFeeIn(uint256 a, uint256 r) internal pure returns (uint256) {
        if (r == 0) return 0;
        uint256 fee = (a * r + PIPS + r - 1) / (PIPS + r);
        return fee >= a ? 0 : fee;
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
