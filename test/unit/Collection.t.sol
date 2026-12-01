// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Vm} from "forge-std/Vm.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BlockRecord, OpenState, PIPS, PoolConfig, Side} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title CollectionTest
/// @notice Properties C-01 to C-04 on the real PoolManager: the surcharge is charged only on the short side,
///         exactly, through the swap return deltas, and held as hook-owned ERC-6909 claims (SPEC 6).
/// @dev Amounts are checked on real balances: the swapper's and the PoolManager's token balances, the pool's own
///      input from its `Swap` event, and the hook's ERC-6909 balance on the PoolManager. Expected fees come from
///      `_specFeeIn` and `_specFeeOut`, SPEC 6.1 and 6.2 written out (as `reference/spec_examples.py` does),
///      independent of `RateCurve`. The book is `thinAsk`, so the ask side (`oneForZero`, token1 in) is short and
///      the bid side healthy.
contract CollectionTest is Books {
    using CurrencyLibrary for Currency;

    /// @notice Largest swap drawn, in the input token: well inside the thin ask band's depth, so every swap fills.
    uint256 internal constant MAX_SWAP = 1e22;
    /// @notice Smallest swap drawn by the amount fuzzes, in the input token.
    uint256 internal constant MIN_SWAP = 1e6;
    /// @notice Largest gross input of the dust fuzz, in base units: at any rate up to 50,000 pips only `A = 1` has
    ///         `ceil(A * r / (PIPS + r)) >= A`, so the domain holds both waived and charged swaps.
    uint256 internal constant MAX_DUST = 4;
    /// @notice LP fee of the second pool (dust and bid-side tests), in pips: a second key on the same tokens, beside
    ///         the default pool.
    uint24 internal constant SECOND_POOL_FEE = 500;
    /// @notice Price-limit band of the swap-to-price test, in basis points: the widest registrable band.
    uint16 internal constant LIMIT_BPS = 1000;
    /// @notice A swap-to-price `amountSpecified` magnitude: far above anything that fills before a 10% limit, and
    ///         above the fee base cap, so the hook charges on `2^128 - 1`.
    uint256 internal constant SWAP_TO_PRICE_IN = 1 << 200;
    /// @notice A healthy-side probe swap, in the input token.
    int256 internal constant PROBE_IN = -1e18;

    /// @notice What one swap did, measured from balances and events.
    /// @param paid Input token the swapper paid, in the input currency.
    /// @param received Output token the swapper received, in the output currency.
    /// @param poolIn Input the pool's swap took, from its `Swap` event, in the input currency.
    /// @param claims Rise of the hook's ERC-6909 balance in the input currency.
    /// @param managerIn Rise of the PoolManager's input-token balance.
    struct Measured {
        uint256 paid;
        uint256 received;
        uint256 poolIn;
        uint256 claims;
        uint256 managerIn;
    }

    /// @notice Registers the default 2% pool on `thinAsk` and rolls past the setup's young window, so the ring is
    ///         inactive and the next block's open walks `EARLY_STOP`.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
    }

    // ------------------------------------------------------------------------------------------------ C-02

    /// @notice Property C-02, exact input: the swapper pays exactly `A`, the pool's swap takes `A - fee`, and the
    ///         hook's claims rise by exactly `fee = ceil(A * r / (PIPS + r))`.
    /// @dev Domain: `A` in [1e6, 1e22] of token1 on the short ask side.
    function testFuzz_C02_exactInAmounts(uint256 amount) public {
        uint256 a = bound(amount, MIN_SWAP, MAX_SWAP);

        Measured memory m = _measureSwap(false, -int256(a));

        OpenState memory o = hook.openOf(bookId);
        uint256 fee = _specFeeIn(a, o.rateAsk);
        assertGt(o.rateAsk, 0, "premise: the ask is short");
        assertEq(m.paid, a, "exact-input swapper pays A");
        assertEq(m.poolIn, a - fee, "the pool's swap takes A - fee");
        assertEq(m.claims, fee, "hook claims rise by the fee");
        assertEq(m.managerIn, a, "the PoolManager holds A: the pool's input plus the claims' backing");
        assertEq(o.surchargeAsk, fee, "S_ask gains the fee");
    }

    /// @notice Property C-02, exact output: the swapper receives exactly `amountSpecified` and pays `N + fee`, where
    ///         `N` is the pool's input and `fee = ceil(N * r / PIPS)`; the hook's claims rise by exactly `fee`.
    /// @dev Domain: output in [1e6, 1e22] of token0 on the short ask side.
    function testFuzz_C02_exactOutAmounts(uint256 amount) public {
        uint256 out = bound(amount, MIN_SWAP, MAX_SWAP);

        Measured memory m = _measureSwap(false, int256(out));

        OpenState memory o = hook.openOf(bookId);
        uint256 fee = _specFeeOut(m.poolIn, o.rateAsk);
        assertGt(fee, 0, "premise: a short side charges exact output");
        assertEq(m.received, out, "exact-output swapper receives amountSpecified");
        assertEq(m.paid, m.poolIn + fee, "exact-output swapper pays N + fee");
        assertEq(m.claims, fee, "hook claims rise by the fee");
        assertEq(o.surchargeAsk, fee, "S_ask gains the fee");
    }

    /// @notice Property C-03, SPEC 6.3: a surcharged swap emits `Surcharged` with the router as sender, the pool's
    ///         net input and the fee.
    function test_C03_surchargedEventFields() public {
        uint256 a = MAX_SWAP;
        vm.recordLogs();

        _swap(bookKey, false, -int256(a));

        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 fee = _specFeeIn(a, hook.openOf(bookId).rateAsk);
        (uint256 n, uint256 found) = (0, 0);
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics[0] != ILowtide.Surcharged.selector) {
                continue;
            }
            found++;
            assertEq(logs[i].topics[1], PoolId.unwrap(bookId), "pool id");
            assertEq(
                address(uint160(uint256(logs[i].topics[2]))), address(swapRouter), "sender is the router"
            );
            (Side side, uint256 net, uint256 charged) = abi.decode(logs[i].data, (Side, uint256, uint256));
            assertEq(uint8(side), uint8(Side.ASK), "side");
            n = net;
            assertEq(charged, fee, "fee");
        }
        assertEq(found, 1, "one Surcharged per surcharged swap");
        assertEq(n, a - fee, "net input N");
    }

    /// @notice Property C-02 on the bid side: an exact-input `zeroForOne` swapper pays exactly `A`, the pool's swap
    ///         takes `A - fee`, and the hook's token0 claims rise by exactly the fee.
    /// @dev Domain: `A` in [1e6, 1e22] of token0 on a `thinBid` book.
    function testFuzz_C02_bidExactInAmounts(uint256 amount) public {
        uint256 a = bound(amount, MIN_SWAP, MAX_SWAP);
        _newSecondPool(DEFAULT_MAX_RATE_PIPS, Side.BID);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);

        Measured memory m = _measureSwap(true, -int256(a));

        uint256 fee = _specFeeIn(a, hook.openOf(bookId).rateBid);
        assertEq(m.paid, a, "exact-input swapper pays A");
        assertEq(m.poolIn, a - fee, "the pool's swap takes A - fee");
        assertEq(m.claims, fee, "hook claims rise by the fee");
    }

    // ------------------------------------------------------------------------------------------------ C-04

    /// @notice Property C-04: when the exact-input fee would consume the whole input it is waived, and the swap
    ///         succeeds with the swapper paying exactly `A`.
    /// @dev Domain: `A` in [1, 4] on a pool whose ask band is empty, so its rate is `maxRatePips`, drawn over the
    ///      whole SPEC 2.1 range [1, 50,000]. At every rate in that range only `A = 1` is waived.
    function testFuzz_C04_dustWaived(uint256 amount, uint24 maxRate) public {
        uint256 a = bound(amount, 1, MAX_DUST);
        _newSecondPool(uint24(bound(maxRate, 1, 50_000)), Side.ASK);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);

        Measured memory m = _measureSwap(false, -int256(a));

        uint24 r = hook.openOf(bookId).rateAsk;
        uint256 fee = _specFeeIn(a, r);
        assertGt(r, 0, "premise: an empty ask band prices at the maximum rate");
        assertEq(m.paid, a, "the swap succeeds and the swapper pays A");
        assertEq(m.claims, fee, "claims rise by the fee, zero when waived");
        if (a == 1) assertEq(fee, 0, "a one-unit input is always waived");
    }

    // ------------------------------------------------------------------------------------------------ C-01

    /// @notice Property C-01 on the bid side: on a `thinBid` book an exact-input `zeroForOne` swap pays the SPEC 6.1
    ///         fee in token0, booked in `S_bid`, and nothing in token1.
    function test_C01_bidSideCharged() public {
        _newSecondPool(DEFAULT_MAX_RATE_PIPS, Side.BID);
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        uint256 claims1 = _claims(bookKey.currency1);

        Measured memory m = _measureSwap(true, -int256(MAX_SWAP));

        OpenState memory o = hook.openOf(bookId);
        uint256 fee = _specFeeIn(MAX_SWAP, o.rateBid);
        assertGt(o.rateBid, 0, "premise: the bid is short");
        assertEq(o.rateAsk, 0, "premise: the ask is healthy");
        assertEq(m.claims, fee, "token0 claims rise by the bid fee");
        assertEq(o.surchargeBid, fee, "S_bid gains the fee");
        assertEq(_claims(bookKey.currency1), claims1, "no token1 claims");
        assertEq(o.surchargeAsk, 0, "S_ask stays zero");
    }

    /// @notice Property C-01: swaps on the healthy bid side, exact input and exact output, pay nothing.
    function test_C01_healthySideNeverCharged() public {
        Measured memory exactIn = _measureSwap(true, PROBE_IN);
        Measured memory exactOut = _measureSwap(true, -PROBE_IN);

        OpenState memory o = hook.openOf(bookId);
        assertEq(o.rateBid, 0, "premise: the bid is healthy");
        assertEq(exactIn.claims + exactOut.claims, 0, "no claims on the healthy side");
        assertEq(exactIn.poolIn, exactIn.paid, "exact input reaches the pool in full");
        assertEq(exactOut.poolIn, exactOut.paid, "exact output pays only the pool");
        assertEq(o.surchargeBid, 0, "S_bid stays zero");
    }

    // ------------------------------------------------------------------------------------------------ C-03

    /// @notice Property C-03: the exact-input fee carried from `beforeSwap` to `afterSwap` in transient storage is
    ///         cleared after use, so a later healthy swap in the same transaction is neither charged nor booked.
    /// @dev A Foundry test function is one transaction, so both swaps share transient storage.
    function test_C03_transientFeeClearedBetweenSwaps() public {
        uint256 claims1 = _claims(bookKey.currency1);
        _swap(bookKey, false, -int256(MAX_SWAP));
        assertGt(_claims(bookKey.currency1), claims1, "premise: the first swap is surcharged");
        uint256 claims0 = _claims(bookKey.currency0);
        vm.recordLogs();

        _swap(bookKey, true, PROBE_IN);

        assertEq(_claims(bookKey.currency0), claims0, "no claims on the healthy swap");
        assertEq(hook.openOf(bookId).surchargeBid, 0, "S_bid stays zero");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertFalse(
                logs[i].emitter == address(hook) && logs[i].topics[0] == ILowtide.Surcharged.selector,
                "no Surcharged on the healthy swap"
            );
        }
    }

    /// @notice Property C-03, SPEC 6.3: while the ring is active, the ring record's `V_s` gains each swap's net
    ///         input on its side, surcharged or not, and `F_s` gains exactly each fee.
    function test_C03_ringVolumeRecordsNetInput() public {
        _addPosition(-BOOK_HALF_WIDTH, BOOK_HALF_WIDTH, DUST);
        vm.roll(vm.getBlockNumber() + 1);

        Measured memory ask = _measureSwap(false, -int256(MAX_SWAP));
        Measured memory bid = _measureSwap(true, PROBE_IN);

        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        assertEq(rec.blockNumber, vm.getBlockNumber(), "premise: the ring is active");
        assertEq(rec.volumeAsk, ask.poolIn, "V_ask is the surcharged swap's net input");
        assertEq(rec.volumeBid, bid.poolIn, "V_bid is the healthy swap's net input");
        assertGt(ask.claims, 0, "premise: the ask swap was surcharged");
        assertEq(rec.feesAsk, ask.claims, "F_ask is the fee the hook's claims rose by");
        assertEq(rec.feesBid, 0, "F_bid stays zero: the healthy swap paid nothing");
    }

    // ------------------------------------------------------------------------------------------------ C-05

    /// @notice Property C-05's exception, SPEC 6.1 and 14.10: a swap-to-price call (a huge exact input stopped by its
    ///         price limit) on the short side owes the fee on `A` capped at `2^128 - 1`, which it cannot settle, so it
    ///         reverts; the same move as exact output settles and pays only on what fills.
    /// @dev The revert is the router's settlement of an unpayable fee, not a hook revert: the hook returns a fee below
    ///      `2^127`, as the cap guarantees.
    function test_C05_swapToPriceOnShortSideOwesFullFee() public {
        (, uint160 limit) = _edges(LIMIT_BPS);
        SwapParams memory toPrice = SwapParams({
            zeroForOne: false, amountSpecified: -int256(SWAP_TO_PRICE_IN), sqrtPriceLimitX96: limit
        });
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        vm.expectRevert();
        swapRouter.swap(bookKey, toPrice, settings, "");

        toPrice.amountSpecified = int256(MAX_SWAP);
        Measured memory m = _measureSwapWith(toPrice);
        assertEq(
            m.claims, _specFeeOut(m.poolIn, hook.openOf(bookId).rateAsk), "exact output pays on the fill"
        );
        assertEq(m.paid, m.poolIn + m.claims, "and settles");
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Swaps through `PoolSwapTest` with no price limit beyond the protocol bounds and measures it.
    /// @param zeroForOne True for a bid-side swap (token0 in).
    /// @param amountSpecified Negative for exact input, positive for exact output.
    /// @return m Balances and the pool's input.
    function _measureSwap(bool zeroForOne, int256 amountSpecified) internal returns (Measured memory m) {
        m = _measureSwapWith(
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            })
        );
    }

    /// @notice Swaps through `PoolSwapTest` with explicit parameters and measures it.
    /// @param params The swap.
    /// @return m Balances and the pool's input.
    function _measureSwapWith(SwapParams memory params) internal returns (Measured memory m) {
        bool zeroForOne = params.zeroForOne;
        (Currency cin, Currency cout) =
            zeroForOne ? (bookKey.currency0, bookKey.currency1) : (bookKey.currency1, bookKey.currency0);
        uint256 inBefore = cin.balanceOf(address(this));
        uint256 outBefore = cout.balanceOf(address(this));
        uint256 managerBefore = cin.balanceOf(address(manager));
        uint256 claimsBefore = _claims(cin);
        vm.recordLogs();

        swapRouter.swap(
            bookKey, params, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), ""
        );

        m.poolIn = _poolInput(vm.getRecordedLogs(), zeroForOne);
        m.paid = inBefore - cin.balanceOf(address(this));
        m.received = cout.balanceOf(address(this)) - outBefore;
        m.claims = _claims(cin) - claimsBefore;
        m.managerIn = cin.balanceOf(address(manager)) - managerBefore;
    }

    /// @notice The input the pool's own swap took, from the PoolManager's `Swap` event (swapper-side signs).
    /// @param logs The recorded logs of one swap.
    /// @param zeroForOne The swap's direction.
    /// @return The pool's input, in the input currency.
    function _poolInput(Vm.Log[] memory logs, bool zeroForOne) internal view returns (uint256) {
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(manager) || logs[i].topics[0] != IPoolManager.Swap.selector) {
                continue;
            }
            (int128 amount0, int128 amount1,,,,) =
                abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            int128 input = zeroForOne ? amount0 : amount1;
            return uint256(uint128(-input));
        }
        assertTrue(false, "no Swap event");
        return 0;
    }

    /// @notice The hook's ERC-6909 balance of `currency` on the PoolManager.
    /// @param currency The currency.
    /// @return Claims held, in that currency.
    function _claims(Currency currency) internal view returns (uint256) {
        return manager.balanceOf(address(hook), currency.toId());
    }

    /// @notice Registers a second key on the same tokens with maximum rate `maxRate`: an empty ask band for the dust
    ///         tests (`Side.ASK`, rate at its maximum) or a `thinBid` book for the bid-side tests (`Side.BID`).
    /// @param maxRate Maximum rate, in pips.
    /// @param book Which book to build.
    function _newSecondPool(uint24 maxRate, Side book) internal {
        bookKey = PoolKey({
            currency0: bookKey.currency0,
            currency1: bookKey.currency1,
            fee: SECOND_POOL_FEE,
            tickSpacing: DEFAULT_TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        PoolConfig memory cfg = _defaultConfig();
        cfg.maxRatePips = maxRate;
        hook.createPool(bookKey, SQRT_PRICE_1_1, cfg);
        bookId = bookKey.toId();
        delete positions;
        if (book == Side.ASK) _emptyBand(Side.ASK);
        else _thinBid();
    }

    /// @notice SPEC 6.1 written out: `ceil(A * r / (PIPS + r))`, waived to zero when it would consume all of `A`.
    /// @param a Gross input `A`, in the input currency.
    /// @param r Rate, in pips.
    /// @return Fee, in the input currency.
    function _specFeeIn(uint256 a, uint256 r) internal pure returns (uint256) {
        if (r == 0) return 0;
        uint256 fee = (a * r + PIPS + r - 1) / (PIPS + r);
        return fee >= a ? 0 : fee;
    }

    /// @notice SPEC 6.2 written out: `ceil(N * r / PIPS)`.
    /// @param n Net input `N`, in the input currency.
    /// @param r Rate, in pips.
    /// @return Fee, in the input currency.
    function _specFeeOut(uint256 n, uint256 r) internal pure returns (uint256) {
        return (n * r + PIPS - 1) / PIPS;
    }
}
