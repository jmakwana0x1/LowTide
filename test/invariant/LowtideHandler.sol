// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {
    BlockRecord,
    EXPIRY_PER_OPEN,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_RAISED_ASK,
    FLAG_RAISED_BID,
    OpenState,
    Owed,
    PIPS,
    POINTER_WORDS_PER_OPEN,
    Receipt as DepthReceipt
} from "../../src/types/LowtideTypes.sol";
import {BlockClock} from "../utils/BlockClock.sol";
import {Books} from "../utils/Books.sol";
import {ReferenceLedger} from "../utils/ReferenceLedger.sol";

/// @title LowtideHandler
/// @notice The LOWTIDE handler: traders swapping exact input and exact output on both sides, a clock, aged LPs that
///         add and remove without young-exit pricing, same-block JIT liquidity, settlers and claimers (P3, P4). It
///         records every fee from the hook's ERC-6909 balance and checks it against SPEC 6, classifies every swap
///         revert, and checks every settlement and claim against the `ReferenceLedger` oracle (C-01, C-03, C-05,
///         D-01 to D-03, D-05, D-07).
/// @dev The book starts as `thinAsk`, so the ask side is short until LPs refill it. Swaps stop at a 10% band edge
///      so the price stays where positions can be funded, and `MAX_SWAP` keeps exact inputs near what fills, so the
///      swap-to-price exception of C-05 is never drawn. The revert classifier is an allowlist: only the pool's own
///      price-limit and zero-amount errors are tolerated; every other swap revert, wrapped or not, counts as a hook
///      revert and fails `invariant_C05_noHookReverts`.
contract LowtideHandler is Books, ReferenceLedger {
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    /// @notice Band edge swaps stop at, in basis points: the widest registrable band.
    uint16 internal constant SWAP_LIMIT_BPS = 1000;
    /// @notice Largest swap drawn, in the specified token.
    uint256 internal constant MAX_SWAP = 1e23;
    /// @notice Most live positions the handler keeps.
    uint256 internal constant MAX_POSITIONS = 16;
    /// @notice Half-width of the range draw around the price, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 40;
    /// @notice Most blocks one `roll` advances.
    uint256 internal constant MAX_ROLL = 3;
    /// @notice Size of the constructor's seed swap on the thin ask, in token1: surcharged, inside the young window.
    int256 internal constant SEED_SWAP = 1e21;
    /// @notice Most positions the oracle tracks over a run, live or removed, so every oracle sum stays bounded.
    uint256 internal constant MAX_TRACKED = 48;
    /// @notice Tracked slots kept for `addPosition`: JIT stops short of them, so no run can fill the oracle with JIT
    ///         positions and leave the add action with no room (the D-07 and vacuity checks need adds). Separately,
    ///         `addPosition` and `jit` stop `MAX_SPOOF_PARTS` short of both caps, so `spoofer` always fits once (X-02).
    uint256 internal constant ADD_RESERVE = 16;
    /// @notice Most positions one spoof is split across (X-06).
    uint256 internal constant MAX_SPOOF_PARTS = 3;
    /// @notice Least liquidity of one spoof part, in liquidity units.
    uint256 internal constant MIN_SPOOF_PART = 1e23;
    /// @notice Largest spoofer swap, in token1: a tenth of the target.
    uint256 internal constant MAX_SPOOF_SWAP = 1e22;
    /// @notice Largest settlement page a settler draws, in entries.
    uint256 internal constant MAX_PAGE = 4;
    /// @notice Width of a JIT position, in tick spacings: inside the 2% ask band at any price.
    int24 internal constant JIT_SPACINGS = 3;
    /// @notice 2^96, the `D / 2^96` term of the SPEC 7.5 dust bound.
    uint256 internal constant Q96 = 1 << 96;

    /// @notice A block's walk steps and in-band position counts per side, captured before its first hook call, for
    ///         the SPEC 7.5 dust bound.
    /// @param stepsBid Steps of the full bid walk, `k_e`.
    /// @param stepsAsk Steps of the full ask walk.
    /// @param nBid Tracked positions with liquidity in the bid band, `n_e`.
    /// @param nAsk Tracked positions with liquidity in the ask band.
    struct OpenStats {
        uint256 stepsBid;
        uint256 stepsAsk;
        uint256 nBid;
        uint256 nAsk;
    }

    /// @notice Stats captured for the block about to open.
    OpenStats internal pendingStats;
    /// @notice Block `pendingStats` belongs to.
    uint256 internal pendingStatsBlock;
    /// @notice Stats of the block whose open was last observed.
    OpenStats internal currentStats;
    /// @notice The open last observed, whose flags and depths decide the carry at its close.
    OpenState internal lastOpen;

    /// @notice Fees observed in token0 (bid side), from the hook's ERC-6909 balance.
    uint256 public ghost_fees0;
    /// @notice Fees observed in token1 (ask side), from the hook's ERC-6909 balance.
    uint256 public ghost_fees1;
    /// @notice `S_bid` of every block before the current open, as last observed.
    uint256 public ghost_closedS0;
    /// @notice `S_ask` of every block before the current open, as last observed.
    uint256 public ghost_closedS1;
    /// @notice Block of the open last observed.
    uint256 public ghost_trackedBlock;
    /// @notice `S_bid` of the open last observed.
    uint256 public ghost_lastS0;
    /// @notice `S_ask` of the open last observed.
    uint256 public ghost_lastS1;
    /// @notice Swaps charged on a side whose rate is zero; C-01 needs zero.
    uint256 public ghost_wrongCharges;
    /// @notice Swaps on a positive-rate side, not waived, that paid nothing; C-01 needs zero.
    uint256 public ghost_missedCharges;
    /// @notice Swaps whose fee differs from SPEC 6.1 or 6.2; C-03 needs zero.
    uint256 public ghost_feeMismatches;
    /// @notice Swaps in a ring-active block whose ring `V` did not rise by exactly the pool's net input; C-03 needs
    ///         zero.
    uint256 public ghost_volumeMismatches;
    /// @notice Swaps checked against the ring record's `V`, so the `V` check is not vacuous.
    uint256 public ghost_volumeChecks;
    /// @notice Swap reverts other than the pool's own price-limit and zero-amount errors; C-05 needs zero.
    uint256 public ghost_hookReverts;
    /// @notice Revert data of the last swap revert counted in `ghost_hookReverts`, for the C-05 failure message.
    bytes public ghost_lastHookRevert;
    /// @notice Swap reverts the pool raises itself: price limits and zero amounts.
    uint256 public ghost_poolReverts;
    /// @notice Successful surcharged swaps.
    uint256 public ghost_charged;
    /// @notice Successful swaps.
    uint256 public ghost_swaps;
    /// @notice Successful adds of any kind, JIT included, for the vacuity check.
    uint256 public ghost_adds;
    /// @notice Successful removals.
    uint256 public ghost_removes;
    /// @notice Block advances made by any action, for the vacuity check.
    uint256 public ghost_rolls;
    /// @notice Claimed in token0, over the run.
    uint256 public ghost_claimed0;
    /// @notice Claimed in token1, over the run.
    uint256 public ghost_claimed1;
    /// @notice SPEC 7.5 dust bound accumulated over closed bid blocks, in token0.
    uint256 public ghost_dustBound0;
    /// @notice SPEC 7.5 dust bound accumulated over closed ask blocks, in token1.
    uint256 public ghost_dustBound1;
    /// @notice Settlements whose credit differs from the oracle; D-05 needs zero.
    uint256 public ghost_settleMismatches;
    /// @notice Claims whose payout differs from owed plus the oracle's earnings; D-05 needs zero.
    uint256 public ghost_claimMismatches;
    /// @notice `settle` or `claim` calls that reverted; D-05 and D-07 need zero.
    uint256 public ghost_ledgerReverts;
    /// @notice Earnings settled to JIT positions; D-03 needs zero.
    uint256 public ghost_jitEarnings;
    /// @notice Liquidity changes that reverted; D-07 needs zero.
    uint256 public ghost_lpFailures;
    /// @notice Successful settlements.
    uint256 public ghost_settles;
    /// @notice Successful claims.
    uint256 public ghost_claims;
    /// @notice JIT rounds.
    uint256 public ghost_jits;
    /// @notice Taken from withdrawals by young removals (refunds and already-claimed forfeits), in token0: collected
    ///         (SPEC 8.2, 8.3).
    uint256 public ghost_taken0;
    /// @notice Taken from withdrawals by young removals, in token1.
    uint256 public ghost_taken1;
    /// @notice Refunds and forfeits redistributed into `S` by removals, in token0 (`ExitPriced`).
    uint256 public ghost_pot0;
    /// @notice Refunds and forfeits redistributed into `S` by removals, in token1.
    uint256 public ghost_pot1;
    /// @notice Aged removals that forfeited or had anything taken; X-03 needs zero.
    uint256 public ghost_agedCharges;
    /// @notice Receipt fields that decreased between observations; E-01 needs zero.
    uint256 public ghost_receiptDecreases;
    /// @notice Settlements whose supplied depth differs from the oracle; E-02 needs zero.
    uint256 public ghost_suppliedMismatches;
    /// @notice Aged first-call withdrawals that changed a side's rate; R-04 needs zero.
    uint256 public ghost_r04Violations;
    /// @notice Aged first-call withdrawals checked for R-04.
    uint256 public ghost_r04Checks;
    /// @notice Young removals priced.
    uint256 public ghost_youngExits;
    /// @notice The revert data of the last failed add or removal, for D-07's message.
    bytes public ghost_lastLpRevert;
    /// @notice Claimed per position in token0, for X-04.
    mapping(bytes32 key => uint256 amount) public claimedOf0;
    /// @notice Claimed per position in token1, for X-04.
    mapping(bytes32 key => uint256 amount) public claimedOf1;
    /// @notice The last removal's token0 refund, from `ExitPriced`.
    uint256 internal lastExitRefund0;
    /// @notice The last removal's token1 refund, from `ExitPriced`.
    uint256 internal lastExitRefund1;
    /// @notice The last removal's token0 refund plus forfeit, from `ExitPriced`.
    uint256 internal lastExitPot0;
    /// @notice The last removal's token1 refund plus forfeit, from `ExitPriced`.
    uint256 internal lastExitPot1;
    /// @notice Swaps that paid a rate below the open's stored rate; R-03 needs zero.
    uint256 public ghost_rateFalls;
    /// @notice Swaps in a ring-active block whose ring `F` did not rise by exactly the fee; C-03 needs zero.
    uint256 public ghost_ringFeeMismatches;
    /// @notice Keeper calls to `expire` and `advancePointer`.
    uint256 public ghost_keeperCalls;
    /// @notice Whether this run's seeded spoof has run.
    bool internal spoofSeeded;
    /// @notice Spoofs run.
    uint256 public ghost_spoofs;
    /// @notice Spoofs whose saving exceeded what they paid back plus the rounding allowance; X-02 needs zero.
    uint256 public ghost_spoofProfits;
    /// @notice The last profiting spoof's saved, paid, gross, parts, `P`, `Yhat` and `V`, for X-02's message.
    bytes public ghost_lastSpoof;
    /// @notice Split spoofs whose refunds fell short of the joint share of the whole spoof; X-06 needs zero.
    uint256 public ghost_jointShortfalls;
    /// @notice Each tracked position's lot's index in the hook's expiry queue, for X-07.
    mapping(bytes32 key => uint256 index) public queueIndexOf;
    /// @notice Each tracked position's receipt as last observed, for E-01.
    mapping(bytes32 key => DepthReceipt receipt) internal lastReceipt;
    /// @notice Reads the block number fresh on every engine (`_now`).
    BlockClock internal clock;

    constructor() {
        clock = new BlockClock();
        setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        for (uint256 i; i < positions.length; i++) {
            _trackLive(i, false);
        }
        _observeOpen();
        // Seed one surcharged swap in a ring-active block, through the same checks as any trade, so every run starts
        // with nonzero custody, S and V: a run whose LPs refill the ask before any swap would otherwise check C-03
        // only against zeros.
        vm.roll(_now() + 1);
        _trade(false, -SEED_SWAP);
    }

    // ------------------------------------------------------------------------------------------------ traders

    /// @notice An exact-input swap of 1 to 1e23 on either side: bid when `side` is odd.
    /// @dev The side is a `uint256` seed rather than a `bool`, so no fuzzed calldata fails ABI decoding before the
    ///      handler runs.
    function swapExactIn(uint256 side, uint256 amount) external {
        _seedSpoof();
        _trade(side & 1 == 1, -int256(bound(amount, 1, MAX_SWAP)));
    }

    /// @notice An exact-output swap of 1 to 1e23 on either side: bid when `side` is odd.
    function swapExactOut(uint256 side, uint256 amount) external {
        _seedSpoof();
        _trade(side & 1 == 1, int256(bound(amount, 1, MAX_SWAP)));
    }

    // ------------------------------------------------------------------------------------------------ LPs

    /// @notice An aged LP adds a position near the price with liquidity from 1e15 to 1e25.
    function addPosition(uint256 seed) external {
        _seedSpoof();
        if (
            positions.length >= MAX_POSITIONS - MAX_SPOOF_PARTS
                || tracked.length >= MAX_TRACKED - MAX_SPOOF_PARTS
        ) {
            return;
        }
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 sp = bookKey.tickSpacing;
        int24 lower = tick + int24(int256(bound(seed, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp
            - RANGE_SPACINGS * sp;
        int24 width = int24(int256(bound(seed >> 32, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
        _captureOpenStats();
        try this.lpAdd(lower, lower + width, uint128(bound(seed >> 64, 1e15, 1e25)), false) {
            ghost_adds++;
        } catch {
            ghost_lpFailures++;
        }
        _observeOpen();
    }

    /// @notice An LP removes one live position, whatever entries it has left unsettled (D-07).
    function removePosition(uint256 index) external {
        _seedSpoof();
        if (positions.length == 0) return;
        _captureOpenStats();
        _removeTracked(bound(index, 0, positions.length - 1));
        _observeOpen();
        _checkReceipts();
    }

    /// @notice A spoofer, alone or split across up to `MAX_SPOOF_PARTS` positions, adds young liquidity just above the
    ///         price on the short ask at the end of one block, and at the top of the next swaps then withdraws,
    ///         withdraws then swaps, or withdraws one part, swaps, and withdraws the rest (SPEC 5.3, 8.3, 8.4, X-02,
    ///         X-06).
    /// @dev X-02: the discount on its own executed volume, the SPEC 6.2 fee at the counterfactual rate `r(P - c)` less
    ///      the same at the charged rate (`_spoofTerms`), never exceeds what its removals pay back (refunds plus forfeits, in token1: its range holds token1 only)
    ///      plus one base unit per swap and per part. X-06: when the ghost book is nonempty, its parts' refunds sum to at
    ///      least the joint share of the whole spoof, `J * (cup - 1) / Yhat`, less one unit per part. The block's volume
    ///      is the spoofer's own swap, at most `MAX_SPOOF_SWAP`, so a refund owed is at most 1% of it, below every part's
    ///      principal (`MIN_SPOOF_PART` over three spacings holds about 9e20 token1): nothing is waived.
    /// @param seed Size and volume.
    /// @param split Parts, bounded to `[1, MAX_SPOOF_PARTS]`.
    function spoofer(uint256 seed, uint256 split) external {
        uint256 n = bound(split, 1, MAX_SPOOF_PARTS);
        // The other liquidity actions stop MAX_SPOOF_PARTS short of both caps, so a spoof always fits once.
        if (positions.length + n > MAX_POSITIONS || tracked.length + n > MAX_TRACKED) return;
        vm.roll(_now() + 1);
        ghost_rolls++;
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 sp = bookKey.tickSpacing;
        int24 lower = _align(tick, sp) + sp;
        uint128 each = uint128(bound(seed, MIN_SPOOF_PART, 3 * MIN_SPOOF_PART));
        _captureOpenStats();
        uint256 first = positions.length;
        for (uint256 i; i < n; i++) {
            try this.lpAdd(lower, lower + JIT_SPACINGS * sp, each, false) {
                ghost_adds++;
            } catch {
                ghost_lpFailures++;
            }
        }
        _observeOpen();
        if (positions.length != first + n) return;
        vm.roll(_now() + 1);
        ghost_rolls++;
        uint256 gross = bound(seed >> 128, 1e18, MAX_SPOOF_SWAP);
        // A third of the spoofs swap first; a third remove first, as the block's first call, so the refund sees no
        // volume and the swap must pay the rate without the removed depth (SPEC 5.3); a third split their exit around
        // the swap, so the later part's refund must net the earlier part's forfeited depth (SPEC 8.3).
        uint256 mode = (seed >> 200) % 3;
        uint256[4] memory back;
        if (mode != 0) {
            // The removal is the block's first hook call, so the dust bound's walk statistics are captured before it.
            _captureOpenStats();
            back = _removeSpoof(mode == 1 ? n : 1);
        }
        _trade(false, -int256(gross));
        uint256 rest = mode == 0 ? n : mode == 2 ? n - 1 : 0;
        if (rest != 0) {
            uint256[4] memory later = _removeSpoof(rest);
            for (uint256 k; k < 4; k++) {
                back[k] += later[k];
            }
        }
        BlockRecord memory rec = hook.blockRecordOf(bookId, _now());
        (uint256 saved, uint256 joint) = _spoofTerms(rec, lower, each * uint128(n));
        // The spoofer's swap can cross its range, so part of what it pays back is taken in token0; it is valued in
        // token1 at the block's open price, rounded down, against the check.
        uint256 paid = back[1] + _toToken1(back[0], rec.sqrtPriceX96);
        uint256 refunds = back[3] + _toToken1(back[2], rec.sqrtPriceX96);
        _observeOpen();
        ghost_spoofs++;
        if (saved > paid + 1 + n) {
            ghost_spoofProfits++;
            ghost_lastSpoof = abi.encode(saved, paid, gross, n, rec.pricedAsk, rec.youngAsk, rec.volumeAsk);
        }
        // X-06 compares shares of the block's volume; parts that left before any volume owe shares of none.
        if (mode == 0 && refunds + n < joint) ghost_jointShortfalls++;
    }

    /// @notice Removes the last `n` positions, a spoof's parts, and sums what they paid back.
    /// @param n The spoof's parts.
    /// @return back Refunds plus forfeits in token0 and token1, then refunds alone in token0 and token1.
    function _removeSpoof(uint256 n) internal returns (uint256[4] memory back) {
        for (uint256 i; i < n; i++) {
            _removeTracked(positions.length - 1);
            back[0] += lastExitPot0;
            back[1] += lastExitPot1;
            back[2] += lastExitRefund0;
            back[3] += lastExitRefund1;
        }
    }

    /// @notice Runs one two-part spoof at the start of every run, whichever action the run calls first, so X-02 and X-06
    ///         are exercised in every run rather than only when the fuzzer happens to choose `spoofer`.
    /// @dev Coverage-guided runs can skip an action entirely; a seeded spoof keeps the per-run vacuity check honest.
    function _seedSpoof() internal {
        if (spoofSeeded) return;
        spoofSeeded = true;
        this.spoofer(uint256(keccak256(abi.encode(_now(), "spoof"))), 2);
    }

    /// @notice X-02's saving and X-06's joint share for one spoof, from the ring record of the block it swapped in.
    /// @dev The saving is SPEC 8.4's "discount on its own volume": the SPEC 6.2 fee on the net input that executed, `N`,
    ///      at the counterfactual rate `r(P - c)` less the fees actually charged, `F`. The spoofer's swap is the block's
    ///      first and only, so `N` is the ring record's `V` and `F` its fee. An exact-input swap stopped by its limit also pays the surcharge on
    ///      its unfilled input (SPEC 14.10); that overcharge falls on the swapper with or without a spoof and is not a
    ///      discount on volume, so it is left out.
    /// @param rec The ring record of the swap's block.
    /// @param lower The spoof's lower tick; it spans `JIT_SPACINGS` spacings.
    /// @param total The spoof's whole liquidity.
    /// @return saved The discount on the spoofer's executed volume, in token1; zero when the ask was not exact.
    /// @return joint `floor(J * (cup - 1) / Yhat)`, the joint share of the whole spoof, in token1; zero without `Yhat`.
    function _spoofTerms(BlockRecord memory rec, int24 lower, uint128 total)
        internal
        view
        returns (uint256 saved, uint256 joint)
    {
        if (rec.blockNumber != _now() || rec.flags & FLAG_EXACT_ASK == 0) return (0, 0);
        (, uint160 eAsk) = BandEdges._bandEdges(rec.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint160 sl = TickMath.getSqrtPriceAtTick(lower);
        uint160 su = TickMath.getSqrtPriceAtTick(lower + JIT_SPACINGS * bookKey.tickSpacing);
        uint256 c = BandMeter.contributionAt(total, sl, su, rec.sqrtPriceX96, eAsk);
        uint256 counterfactual =
            _specFeeOut(rec.volumeAsk, _specRate(rec.pricedAsk > c ? rec.pricedAsk - c : 0, DEFAULT_TARGET));
        // The spoofer's swap is the block's only one, so the fees charged on the ask are its own.
        saved = counterfactual > rec.feesAsk ? counterfactual - rec.feesAsk : 0;
        if (rec.youngAsk == 0) return (saved, 0);
        uint256 cup = BandMeter.contributionAtUp(total, sl, su, rec.sqrtPriceX96, eAsk);
        uint256 j = _specDiscount(
            rec.volumeAsk, rec.pricedAsk > rec.youngAsk ? rec.pricedAsk - rec.youngAsk : 0, rec.feesAsk
        );
        joint = cup == 0 ? 0 : j * (cup - 1) / rec.youngAsk;
    }

    /// @notice An amount of token0 valued in token1 at a price, rounded down: `floor(floor(a * p / 2^96) * p / 2^96)`.
    /// @param amount The token0 amount.
    /// @param sqrtPriceX96 The price, as sqrtPriceX96.
    /// @return The token1 value.
    function _toToken1(uint256 amount, uint160 sqrtPriceX96) internal pure returns (uint256) {
        if (amount == 0) return 0;
        return FullMath.mulDiv(FullMath.mulDiv(amount, sqrtPriceX96, Q96), sqrtPriceX96, Q96);
    }

    /// @notice `max(0, floor(V * rate_u(P') / PIPS) - F)` at the default config, the SPEC 5.3 ramp unfloored (SPEC 8.3).
    /// @param volume Surcharged volume, in the side's input currency.
    /// @param pPrime Counterfactual priced depth, in the same currency.
    /// @param fees Fees actually charged on the side in the block, `F`.
    /// @return The discount, in the same currency.
    function _specDiscount(uint256 volume, uint256 pPrime, uint256 fees) internal pure returns (uint256) {
        uint256 den = uint256(DEFAULT_TARGET) * (10_000 - DEFAULT_THRESHOLD_BPS);
        if (pPrime * 10_000 >= den) return 0;
        uint256 counterfactual =
            FullMath.mulDiv(volume, DEFAULT_MAX_RATE_PIPS * (den - pPrime * 10_000), den * PIPS);
        return counterfactual > fees ? counterfactual - fees : 0;
    }

    /// @notice An aged withdrawal as a block's first call, so the price at the removal is the open price: the rate of
    ///         each side at the next open, before decay, is one that priced depth within the M-04 gap of this open's
    ///         can give (R-04, SPEC 5.1, 14.19).
    function agedWithdrawer(uint256 seed) external {
        _seedSpoof();
        if (positions.length == 0) return;
        uint256 index = seed % positions.length;
        bytes32 key = _positionKey(positions[index]);
        vm.roll(_now() + 1);
        ghost_rolls++;
        if (_now() - _addBlockOf(key) < DEFAULT_MIN_STAY_BLOCKS) return;
        _captureOpenStats();
        _removeTracked(index);
        _observeOpen();
        OpenState memory o = hook.openOf(bookId);
        (uint256 w0Bid, uint256 w0Ask,) = hook.withheldOf(bookId);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint256 dBid = _walk(eBid, 0).depth;
        uint256 dAsk = _walk(eAsk, 0).depth;
        // R-04 (SPEC 5.1, 14.19): priced depth at the next open, before decay, lies within the M-04 gap g of this
        // open's, so its rate lies within [rate(P + g), rate(P - g)]. g is the open's walk steps plus the positions in
        // its band, captured before the withdrawal.
        uint256 gBid = pendingStats.stepsBid + pendingStats.nBid;
        uint256 gAsk = pendingStats.stepsAsk + pendingStats.nAsk;
        if (
            o.flags & FLAG_EXACT_BID != 0
                && !_withinGap(_specRate(dBid + w0Bid, DEFAULT_TARGET), o.pricedBid, gBid)
        ) {
            ghost_r04Violations++;
        }
        if (
            o.flags & FLAG_EXACT_ASK != 0
                && !_withinGap(_specRate(dAsk + w0Ask, DEFAULT_TARGET), o.pricedAsk, gAsk)
        ) {
            ghost_r04Violations++;
        }
        ghost_r04Checks++;
        _checkReceipts();
    }

    /// @notice Whether a rate is one that priced depth within the M-04 gap of `priced` can give (R-04, SPEC 5.1).
    /// @param rateNext The rate at the next open, before decay, in pips.
    /// @param priced This open's priced depth, in the side's currency.
    /// @param gap The M-04 gap: the open's walk steps plus the positions in its band.
    /// @return True when `rate(priced + gap) <= rateNext <= rate(priced - gap)`.
    function _withinGap(uint256 rateNext, uint256 priced, uint256 gap) internal pure returns (bool) {
        uint256 lowest = _specRate(priced + gap, DEFAULT_TARGET);
        uint256 highest = _specRate(priced > gap ? priced - gap : 0, DEFAULT_TARGET);
        return rateNext >= lowest && rateNext <= highest;
    }

    /// @notice JIT liquidity: adds a narrow position inside the ask band, swaps through it and removes it, all in the
    ///         current block, so it is never present at an open (D-03).
    function jit(uint256 seed) external {
        _seedSpoof();
        if (
            positions.length >= MAX_POSITIONS - MAX_SPOOF_PARTS
                || tracked.length >= MAX_TRACKED - ADD_RESERVE - MAX_SPOOF_PARTS
        ) return;
        (, int24 tick,,) = manager.getSlot0(bookId);
        int24 lower = _align(tick, bookKey.tickSpacing);
        _captureOpenStats();
        try this.lpAdd(
            lower, lower + JIT_SPACINGS * bookKey.tickSpacing, uint128(bound(seed, 1e18, 1e24)), true
        ) {
            ghost_adds++;
            _trade(false, -int256(bound(seed >> 128, 1e18, 1e22)));
            _removeTracked(positions.length - 1);
            ghost_jits++;
        } catch {
            ghost_lpFailures++;
        }
        _observeOpen();
    }

    // ------------------------------------------------------------------------------------------------ ledger

    /// @notice A settler settles one tracked position, live or removed, by a page of 1 to 4 entries, and checks the
    ///         credit against the oracle over exactly the entries the cursor passed (D-05, D-06).
    function settler(uint256 seed, uint256 page) external {
        _seedSpoof();
        if (tracked.length == 0) return;
        Tracked memory t = tracked[seed % tracked.length];
        (, uint256 cursorBefore,) = hook.positionOf(bookId, t.key);
        DepthReceipt memory before = hook.receiptOf(bookId, t.key);
        // E-01 across every action since the last observation: nothing may have lowered a field.
        if (_decreased(lastReceipt[t.key], before)) ghost_receiptDecreases++;
        lastReceipt[t.key] = before;
        try hook.settle(bookId, t.key, bound(page, 1, MAX_PAGE)) returns (uint256 e0, uint256 e1) {
            (, uint256 cursorAfter,) = hook.positionOf(bookId, t.key);
            (uint256 o0, uint256 o1) =
                _oracleEarnings(hook, bookId, t, cursorBefore, cursorAfter, DEFAULT_BAND_BPS);
            if (o0 != e0 || o1 != e1) ghost_settleMismatches++;
            if (t.jit) ghost_jitEarnings += e0 + e1;
            _checkSupplied(t, cursorBefore, cursorAfter);
            ghost_settles++;
        } catch {
            ghost_ledgerReverts++;
        }
    }

    /// @notice A claimer claims one live position as its NFT owner (the handler minted it) and checks the payout is
    ///         what it was owed plus the oracle's earnings over the entries the claim settled (D-05).
    function claimer(uint256 seed) external {
        _seedSpoof();
        if (positions.length == 0) return;
        bytes32 key = _positionKey(positions[seed % positions.length]);
        (, uint256 cursorBefore, Owed memory owedBefore) = hook.positionOf(bookId, key);
        try hook.claim(bookId, key, address(this), type(uint256).max) returns (uint256 a0, uint256 a1) {
            (, uint256 cursorAfter,) = hook.positionOf(bookId, key);
            (uint256 o0, uint256 o1) =
                _oracleEarnings(hook, bookId, _trackedOf(key), cursorBefore, cursorAfter, DEFAULT_BAND_BPS);
            if (a0 != owedBefore.owed0 + o0 || a1 != owedBefore.owed1 + o1) ghost_claimMismatches++;
            if (_trackedOf(key).jit) ghost_jitEarnings += a0 + a1;
            ghost_claimed0 += a0;
            ghost_claimed1 += a1;
            claimedOf0[key] += a0;
            claimedOf1[key] += a1;
            ghost_claims++;
        } catch {
            ghost_ledgerReverts++;
        }
    }

    /// @notice Removes a live position, measuring what the hook takes from the withdrawal and the forfeits it
    ///         redistributes; a young removal forfeits its history in the oracle, an aged one must cost nothing (X-03).
    /// @param index Index into `positions`.
    function _removeTracked(uint256 index) internal {
        bytes32 key = _positionKey(positions[index]);
        uint256 addBlock = _addBlockOf(key);
        bool young = _now() - addBlock < DEFAULT_MIN_STAY_BLOCKS;
        uint256 c0 = manager.balanceOf(address(hook), bookKey.currency0.toId());
        uint256 c1 = manager.balanceOf(address(hook), bookKey.currency1.toId());
        DepthReceipt memory before = hook.receiptOf(bookId, key);
        try this.lpRemove(index) {
            uint256 t0 = manager.balanceOf(address(hook), bookKey.currency0.toId()) - c0;
            uint256 t1 = manager.balanceOf(address(hook), bookKey.currency1.toId()) - c1;
            DepthReceipt memory after_ = hook.receiptOf(bookId, key);
            // The receipt's cumulative refunded and forfeited fields grow by exactly this removal's ExitPriced amounts
            // (SPEC 9), which every engine can read; recorded logs are Foundry only.
            (lastExitRefund0, lastExitRefund1) =
            (after_.refunded0 - before.refunded0, after_.refunded1 - before.refunded1);
            uint256 p0 = lastExitRefund0 + after_.forfeited0 - before.forfeited0;
            uint256 p1 = lastExitRefund1 + after_.forfeited1 - before.forfeited1;
            (lastExitPot0, lastExitPot1) = (p0, p1);
            (ghost_taken0, ghost_taken1, ghost_pot0, ghost_pot1) =
            (ghost_taken0 + t0, ghost_taken1 + t1, ghost_pot0 + p0, ghost_pot1 + p1);
            if (young) {
                _forfeitHistory(key, addBlock);
                ghost_youngExits++;
            } else if (t0 + t1 + p0 + p1 != 0) {
                ghost_agedCharges++;
            }
            ghost_removes++;
        } catch (bytes memory reason) {
            ghost_lpFailures++;
            ghost_lastLpRevert = reason;
        }
    }

    /// @notice E-02: a settlement's supplied depth equals the oracle's over the entries its cursor passed.
    /// @param t The position.
    /// @param fromIndex First entry settled.
    /// @param toIndex Cursor after, exclusive.
    function _checkSupplied(Tracked memory t, uint256 fromIndex, uint256 toIndex) internal {
        DepthReceipt memory r = hook.receiptOf(bookId, t.key);
        DepthReceipt memory before = lastReceipt[t.key];
        lastReceipt[t.key] = r;
        // E-01 across the settlement itself; a decrease is counted there, and the supplied check is skipped.
        if (_decreased(before, r)) {
            ghost_receiptDecreases++;
            return;
        }
        (uint256 sBid, uint256 sAsk) = _oracleSupplied(hook, bookId, t, fromIndex, toIndex, DEFAULT_BAND_BPS);
        if (r.suppliedBid - before.suppliedBid != sBid || r.suppliedAsk - before.suppliedAsk != sAsk) {
            ghost_suppliedMismatches++;
        }
    }

    /// @notice E-01: no tracked receipt field ever decreases.
    function _checkReceipts() internal {
        for (uint256 i; i < tracked.length; i++) {
            bytes32 key = tracked[i].key;
            DepthReceipt memory r = hook.receiptOf(bookId, key);
            if (_decreased(lastReceipt[key], r)) ghost_receiptDecreases++;
            lastReceipt[key] = r;
        }
    }

    /// @notice Whether any field of `b` is below the same field of `a`.
    /// @param a The earlier receipt.
    /// @param b The later receipt.
    /// @return True when some field decreased.
    function _decreased(DepthReceipt memory a, DepthReceipt memory b) internal pure returns (bool) {
        return b.firstBlock < a.firstBlock || b.lastChangeBlock < a.lastChangeBlock
            || b.entriesPresent < a.entriesPresent || b.youngExits < a.youngExits || b.earned0 < a.earned0
            || b.earned1 < a.earned1 || b.suppliedBid < a.suppliedBid || b.suppliedAsk < a.suppliedAsk
            || b.addedInShortfallBid < a.addedInShortfallBid || b.addedInShortfallAsk < a.addedInShortfallAsk
            || b.withdrawnInShortfallBid < a.withdrawnInShortfallBid
            || b.withdrawnInShortfallAsk < a.withdrawnInShortfallAsk || b.refunded0 < a.refunded0
            || b.refunded1 < a.refunded1 || b.forfeited0 < a.forfeited0 || b.forfeited1 < a.forfeited1;
    }

    /// @notice X-04: positions whose `owed` plus what they claimed exceeds their gross earnings.
    /// @return n The count; X-04 needs zero.
    function owedOverEarned() external view returns (uint256 n) {
        for (uint256 i; i < tracked.length; i++) {
            bytes32 key = tracked[i].key;
            (,, Owed memory owed) = hook.positionOf(bookId, key);
            DepthReceipt memory r = hook.receiptOf(bookId, key);
            if (owed.owed0 + claimedOf0[key] > r.earned0 || owed.owed1 + claimedOf1[key] > r.earned1) n++;
        }
    }

    /// @notice SPEC 5.3 at the default config.
    /// @param priced Priced depth.
    /// @param target Target.
    /// @return Rate, in pips.
    function _specRate(uint256 priced, uint256 target) internal pure returns (uint24) {
        uint256 den = target * (10_000 - DEFAULT_THRESHOLD_BPS);
        if (priced * 10_000 >= den) return 0;
        return uint24(DEFAULT_MAX_RATE_PIPS * (den - priced * 10_000) / den);
    }

    // ------------------------------------------------------------------------------------------------ LP internals

    /// @notice Mints a position and starts tracking it. External so a revert is caught by the calling action (D-07).
    /// @dev Only the handler calls it; the invariant suite's `targetSelector` never lists it.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param liquidity Liquidity.
    /// @param isJit Whether this is same-block JIT liquidity.
    function lpAdd(int24 lower, int24 upper, uint128 liquidity, bool isJit) external {
        if (msg.sender != address(this)) return;
        _addPosition(lower, upper, liquidity);
        _trackLive(positions.length - 1, isJit);
    }

    /// @notice Burns a live position and records its liquidity as zero. External so a revert is caught (D-07).
    /// @param index Index into `positions`.
    function lpRemove(uint256 index) external {
        if (msg.sender != address(this)) return;
        bytes32 key = _positionKey(positions[index]);
        _removePosition(index);
        _recordLiquidity(key, block.number, 0);
    }

    /// @notice Starts tracking the live position at `index` with its liquidity at the current block.
    /// @param index Index into `positions`.
    /// @param isJit Whether this is same-block JIT liquidity.
    function _trackLive(uint256 index, bool isJit) internal {
        Position memory p = positions[index];
        bytes32 key = _positionKey(p);
        _track(key, p.lower, p.upper, isJit);
        _recordLiquidity(key, block.number, p.liquidity);
        // Every tracked position is one PositionManager position added in one block, so one lot: the positions added
        // since `positions[index]` sit after it in the queue.
        (,,, uint256 queued) = hook.ghostOf(bookId);
        queueIndexOf[key] = queued - (positions.length - index);
    }

    /// @notice X-07: ticks and pointer liquidity where the hook's ghost book differs from the live, unexpired lots.
    /// @dev The oracle is the handler's own position list: a live position whose lot's queue index is at or past the
    ///      queue head is unexpired, and its whole liquidity is one lot. For every tracked position's two ticks the
    ///      expected `youngNet` is the sum over those lots; `active` is the sum of those whose range holds the pointer.
    /// @return mismatches Ticks whose `youngNet` differs, plus one when `active` differs.
    function ghostMismatches() external view returns (uint256 mismatches) {
        (int24 pointer, uint128 active, uint256 head,) = hook.ghostOf(bookId);
        uint256 expectedActive;
        for (uint256 i; i < positions.length; i++) {
            Position memory p = positions[i];
            if (queueIndexOf[_positionKey(p)] < head) continue;
            if (p.lower <= pointer && pointer < p.upper) expectedActive += p.liquidity;
        }
        if (expectedActive != active) mismatches++;
        for (uint256 i; i < tracked.length; i++) {
            if (_expectedNet(tracked[i].tickLower, head) != hook.youngNetAt(bookId, tracked[i].tickLower)) {
                mismatches++;
            }
            if (_expectedNet(tracked[i].tickUpper, head) != hook.youngNetAt(bookId, tracked[i].tickUpper)) {
                mismatches++;
            }
        }
    }

    /// @notice The young `liquidityNet` the live, unexpired lots put at `tick`.
    /// @param tick The tick.
    /// @param head The queue head.
    /// @return net The expected net, in liquidity units.
    function _expectedNet(int24 tick, uint256 head) internal view returns (int128 net) {
        for (uint256 i; i < positions.length; i++) {
            Position memory p = positions[i];
            if (queueIndexOf[_positionKey(p)] < head) continue;
            // Liquidity drawn here is at most 1e25, far below 2^127.
            // forge-lint: disable-next-line(unsafe-typecast)
            int128 l = int128(p.liquidity);
            if (p.lower == tick) net += l;
            if (p.upper == tick) net -= l;
        }
    }

    /// @notice The v4 position key of a PositionManager position.
    /// @param p The recorded position.
    /// @return The key.
    function _positionKey(Position memory p) internal view returns (bytes32) {
        return V4Position.calculatePositionKey(address(posm), p.lower, p.upper, bytes32(p.tokenId));
    }

    /// @notice The tracked record of a key.
    /// @param key The v4 position key.
    /// @return t The record; all zero when the key is not tracked.
    function _trackedOf(bytes32 key) internal view returns (Tracked memory t) {
        for (uint256 i; i < tracked.length; i++) {
            if (tracked[i].key == key) return tracked[i];
        }
    }

    // ------------------------------------------------------------------------------------------------ clock

    /// @notice A keeper calls the permissionless `expire` and `advancePointer` (SPEC 8.1, 8.3), so both paths run under
    ///         X-07 and D-01, not only inside opens.
    /// @param seed How many lots and words to allow.
    function keeper(uint256 seed) external {
        _seedSpoof();
        hook.expire(bookId, bound(seed, 1, 2 * EXPIRY_PER_OPEN));
        hook.advancePointer(bookId, bound(seed >> 64, 1, 2 * POINTER_WORDS_PER_OPEN));
        ghost_keeperCalls++;
    }

    /// @notice Advances one to `MAX_ROLL` blocks.
    function roll(uint256 blocks) external {
        _seedSpoof();
        vm.roll(block.number + bound(blocks, 1, MAX_ROLL));
        ghost_rolls++;
    }

    // ------------------------------------------------------------------------------------------------ views

    /// @notice The PoolManager the handler's pool lives on.
    /// @return The PoolManager.
    function poolManager() external view returns (IPoolManager) {
        return manager;
    }

    /// @notice The hook under test.
    /// @return The hook's address.
    function hookAddress() external view returns (address) {
        return address(hook);
    }

    /// @notice The pool's currencies.
    /// @return c0 currency0, the bid side's input.
    /// @return c1 currency1, the ask side's input.
    function currencies() external view returns (Currency c0, Currency c1) {
        (c0, c1) = (bookKey.currency0, bookKey.currency1);
    }

    /// @notice Sum of every tracked position's `owed`, per currency.
    /// @return o0 In token0.
    /// @return o1 In token1.
    function owedTotals() public view returns (uint256 o0, uint256 o1) {
        for (uint256 i; i < tracked.length; i++) {
            (,, Owed memory owed) = hook.positionOf(bookId, tracked[i].key);
            (o0, o1) = (o0 + owed.owed0, o1 + owed.owed1);
        }
    }

    /// @notice Sum of every tracked position's unsettled earnings, from its cursor to the last entry, by the oracle.
    /// @return p0 In token0.
    /// @return p1 In token1.
    function pendingTotals() public view returns (uint256 p0, uint256 p1) {
        uint256 n = hook.entryCount(bookId);
        for (uint256 i; i < tracked.length; i++) {
            (, uint256 cursor,) = hook.positionOf(bookId, tracked[i].key);
            (uint256 e0, uint256 e1) = _oracleEarnings(hook, bookId, tracked[i], cursor, n, DEFAULT_BAND_BPS);
            (p0, p1) = (p0 + e0, p1 + e1);
        }
    }

    /// @notice The current block's `S`, carried surcharge included, per currency.
    /// @return s0 `S_bid`, in token0.
    /// @return s1 `S_ask`, in token1.
    function openSurcharge() public view returns (uint256 s0, uint256 s1) {
        OpenState memory o = hook.openOf(bookId);
        (s0, s1) = (o.surchargeBid, o.surchargeAsk);
    }

    // ------------------------------------------------------------------------------------------------ internals

    /// @notice Swaps, measures the fee from the hook's claims, checks it against SPEC 6, and classifies reverts.
    /// @param zeroForOne True for a bid-side swap (token0 in).
    /// @param amountSpecified Negative for exact input, positive for exact output.
    function _trade(bool zeroForOne, int256 amountSpecified) internal {
        _captureOpenStats();
        (uint160 eBid, uint160 eAsk) = _edges(SWAP_LIMIT_BPS);
        Currency cin = zeroForOne ? bookKey.currency0 : bookKey.currency1;
        uint256 claimsBefore = manager.balanceOf(address(hook), cin.toId());
        uint256 volumeBefore = _ringVolume(zeroForOne);
        uint256 feesBefore = _ringFees(zeroForOne);
        try swapRouter.swap(
            bookKey,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? eBid : eAsk
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) returns (
            BalanceDelta delta
        ) {
            uint256 fee = manager.balanceOf(address(hook), cin.toId()) - claimsBefore;
            uint256 poolIn = _poolInput(delta, zeroForOne, fee);
            _checkFee(zeroForOne, amountSpecified, fee, poolIn);
            _checkVolume(zeroForOne, volumeBefore, poolIn);
            _checkRingFees(zeroForOne, feesBefore, fee);
            if (zeroForOne) ghost_fees0 += fee;
            else ghost_fees1 += fee;
            ghost_swaps++;
        } catch (bytes memory err) {
            if (_isHookRevert(err)) {
                ghost_hookReverts++;
                ghost_lastHookRevert = err;
            } else {
                ghost_poolReverts++;
            }
        }
        _observeOpen();
    }

    /// @notice SPEC 5.3 "Within the block" written out: the open's rate, or, once a young exit set the side's raised bit on
    ///         an exact side, `rate(max(P - X, 0))`.
    /// @param o The block's open.
    /// @param zeroForOne The swap's direction.
    /// @return The rate the swap pays, in pips.
    function _chargedRate(OpenState memory o, bool zeroForOne) internal pure returns (uint256) {
        (uint8 raised, uint8 exact) =
            zeroForOne ? (FLAG_RAISED_BID, FLAG_EXACT_BID) : (FLAG_RAISED_ASK, FLAG_EXACT_ASK);
        if (o.flags & raised == 0 || o.flags & exact == 0) return zeroForOne ? o.rateBid : o.rateAsk;
        (uint256 p, uint256 x) = zeroForOne ? (o.pricedBid, o.forfeitedBid) : (o.pricedAsk, o.forfeitedAsk);
        return _specRate(p > x ? p - x : 0, DEFAULT_TARGET);
    }

    /// @notice Checks one swap's fee against SPEC 6.1 or 6.2 at the rate its side pays (C-01, C-03).
    /// @param zeroForOne The swap's direction.
    /// @param amountSpecified The swap's specified amount.
    /// @param fee The fee observed, in the input currency.
    /// @param poolIn The pool's input, in the input currency.
    function _checkFee(bool zeroForOne, int256 amountSpecified, uint256 fee, uint256 poolIn) internal {
        OpenState memory o = hook.openOf(bookId);
        uint256 r = _chargedRate(o, zeroForOne);
        // R-03: the rate a swap pays never falls below the rate the open stored for the block.
        if (r < (zeroForOne ? o.rateBid : o.rateAsk)) ghost_rateFalls++;
        uint256 expected =
            amountSpecified < 0 ? _specFeeIn(uint256(-amountSpecified), r) : _specFeeOut(poolIn, r);
        if (r == 0 && fee > 0) ghost_wrongCharges++;
        if (r > 0 && expected > 0 && fee == 0) ghost_missedCharges++;
        if (fee != expected) ghost_feeMismatches++;
        if (fee > 0) ghost_charged++;
    }

    /// @notice Checks the ring record's `V` on the swap's side rose by exactly its net input, when the ring is active
    ///         for this block (C-03, SPEC 6.3).
    /// @dev A swap that opened the block starts from a fresh record, so `volumeBefore` read before it is from an older
    ///      block; a record written this block starts at zero, which `_ringVolume` reports for a stale slot.
    /// @param zeroForOne The swap's direction.
    /// @param volumeBefore `V` on that side before the swap, zero when the slot held no record for this block.
    /// @param poolIn The pool's input, in the input currency.
    function _checkVolume(bool zeroForOne, uint256 volumeBefore, uint256 poolIn) internal {
        BlockRecord memory rec = hook.blockRecordOf(bookId, _now());
        if (rec.blockNumber != _now()) return;
        ghost_volumeChecks++;
        if (_ringVolume(zeroForOne) != volumeBefore + poolIn) ghost_volumeMismatches++;
    }

    /// @notice C-03 for `F`: while the ring is active, the ring record's fees on the swap's side rose by exactly the fee
    ///         the hook's claims rose by (SPEC 6.3).
    /// @param zeroForOne The swap's direction.
    /// @param feesBefore `F` on that side before the swap, zero when the slot held no record for this block.
    /// @param fee The fee observed from the hook's claims, in the input currency.
    function _checkRingFees(bool zeroForOne, uint256 feesBefore, uint256 fee) internal {
        BlockRecord memory rec = hook.blockRecordOf(bookId, _now());
        if (rec.blockNumber != _now()) return;
        if (_ringFees(zeroForOne) != feesBefore + fee) ghost_ringFeeMismatches++;
    }

    /// @notice The ring record's `F` on one side for the current block; zero when the slot holds no such record.
    /// @param zeroForOne True for the bid side.
    /// @return `F`, in the side's input currency.
    function _ringFees(bool zeroForOne) internal view returns (uint256) {
        BlockRecord memory rec = hook.blockRecordOf(bookId, _now());
        return zeroForOne ? rec.feesBid : rec.feesAsk;
    }

    /// @notice The ring record's `V` on one side for the current block; zero when the slot holds no such record.
    /// @param zeroForOne True for the bid side.
    /// @return `V`, in the side's input currency.
    function _ringVolume(bool zeroForOne) internal view returns (uint256) {
        BlockRecord memory rec = hook.blockRecordOf(bookId, _now());
        return zeroForOne ? rec.volumeBid : rec.volumeAsk;
    }

    /// @notice Tracks `S` across opens, with the SPEC 3 step 1 carry, and accumulates the SPEC 7.5 dust bound.
    /// @dev When a new block's open appears, the previous block closes: a side whose depth was exact and nonzero turns
    ///      its last `S` into an entry (closed, and its dust-bound term added); any other side carries `S` into the new
    ///      block, where it is still open. So fees always equal closed `S` plus the current open's `S` (C-03).
    function _observeOpen() internal {
        OpenState memory o = hook.openOf(bookId);
        if (o.blockNumber != ghost_trackedBlock) {
            if (ghost_trackedBlock != 0) {
                (uint256 carry0, uint256 bound0) = _closeSide(
                    ghost_lastS0,
                    lastOpen.flags & FLAG_EXACT_BID != 0,
                    _entryDenominator(lastOpen.depthBid, lastOpen.forfeitedBid),
                    currentStats.stepsBid,
                    currentStats.nBid
                );
                (uint256 carry1, uint256 bound1) = _closeSide(
                    ghost_lastS1,
                    lastOpen.flags & FLAG_EXACT_ASK != 0,
                    _entryDenominator(lastOpen.depthAsk, lastOpen.forfeitedAsk),
                    currentStats.stepsAsk,
                    currentStats.nAsk
                );
                ghost_closedS0 += ghost_lastS0 - carry0;
                ghost_closedS1 += ghost_lastS1 - carry1;
                ghost_dustBound0 += bound0;
                ghost_dustBound1 += bound1;
            }
            ghost_trackedBlock = o.blockNumber;
            if (pendingStatsBlock == o.blockNumber) currentStats = pendingStats;
            else delete currentStats;
        }
        lastOpen = o;
        ghost_lastS0 = o.surchargeBid;
        ghost_lastS1 = o.surchargeAsk;
    }

    /// @notice SPEC 3 step 1's entry denominator `D - X`, or zero when the forfeited depth covers the depth (a declined
    ///         side stores `D = 0` while young exits may still add to `X`), which carries `S` as `EntryLog.close` does.
    /// @param depth The side's `D`.
    /// @param forfeited The side's `X`.
    /// @return `D - X`, or zero.
    function _entryDenominator(uint256 depth, uint256 forfeited) internal pure returns (uint256) {
        return depth > forfeited ? depth - forfeited : 0;
    }

    /// @notice One side of a block's close: what carries, and its SPEC 7.5 dust-bound term when it becomes an entry.
    /// @param s The side's last `S`.
    /// @param exact Whether its depth was exact.
    /// @param depth Its depth `D_e`.
    /// @param steps Its walk's steps `k_e`.
    /// @param n Positions with liquidity in its band, `n_e`.
    /// @return carry `S` carried into the next block.
    /// @return bound `n_e + ceil(D_e / 2^96) + ceil(S_e * (k_e + n_e) / D_e) - 1`, zero when nothing closed.
    function _closeSide(uint256 s, bool exact, uint256 depth, uint256 steps, uint256 n)
        internal
        pure
        returns (uint256 carry, uint256 bound)
    {
        if (s == 0) return (0, 0);
        if (!exact || depth == 0) return (s, 0);
        bound = n + (depth + Q96 - 1) / Q96 + (s * (steps + n) + depth - 1) / depth - 1;
    }

    /// @notice Before a block's first hook call, captures its walk steps and in-band position counts per side.
    function _captureOpenStats() internal {
        uint256 b = _now();
        if (hook.openOf(bookId).blockNumber == b || pendingStatsBlock == b) return;
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        pendingStats = OpenStats({
            stepsBid: _walk(eBid, 0).steps,
            stepsAsk: _walk(eAsk, 0).steps,
            nBid: _countInBand(eBid),
            nAsk: _countInBand(eAsk)
        });
        pendingStatsBlock = b;
    }

    /// @notice Tracked positions with liquidity now and a range overlapping the band between the price and `edge`.
    /// @param edge A band edge, as sqrtPriceX96.
    /// @return n The count, `n_e` of SPEC 4.4.
    function _countInBand(uint160 edge) internal view returns (uint256 n) {
        (uint160 p,,,) = manager.getSlot0(bookId);
        (uint160 lo, uint160 hi) = edge < p ? (edge, p) : (p, edge);
        for (uint256 i; i < tracked.length; i++) {
            uint128[] storage l = historyLiquidity[tracked[i].key];
            if (l.length == 0 || l[l.length - 1] == 0) continue;
            uint160 sl = TickMath.getSqrtPriceAtTick(tracked[i].tickLower);
            uint160 su = TickMath.getSqrtPriceAtTick(tracked[i].tickUpper);
            if (sl < hi && su > lo) n++;
        }
    }

    /// @notice Whether a swap revert counts against C-05: anything but the pool's own price-limit and zero-amount
    ///         errors, which the bare pool raises the same way.
    /// @dev An allowlist, so hook failures the PoolManager raises without wrapping (an unsettled hook delta, a cast
    ///      overflow in the delta sum) are caught as well as reverts wrapped with the hook as target.
    /// @param err The revert data.
    /// @return True when the revert is not one of the pool's own.
    function _isHookRevert(bytes memory err) internal pure returns (bool) {
        if (err.length < 4) return true;
        bytes4 selector = bytes4(err);
        return selector != Pool.PriceLimitAlreadyExceeded.selector
            && selector != Pool.PriceLimitOutOfBounds.selector
            && selector != IPoolManager.SwapAmountCannotBeZero.selector;
    }

    /// @notice What the pool itself swapped in the input currency: the swapper's input less the hook's fee.
    /// @dev The swapper pays the pool's input plus the fee, whether the hook took the fee before the swap (exact input,
    ///      `beforeSwapReturnDelta`) or added it after (exact output, `afterSwapReturnDelta`), so this equals the
    ///      `Swap` event's input amount and needs no recorded logs, which only Foundry has.
    /// @param delta The swapper's balance delta, as `PoolSwapTest.swap` returns it.
    /// @param zeroForOne True for a bid-side swap (token0 in).
    /// @param fee The hook's fee on this swap, in the input currency.
    /// @return The pool's input, in the input currency.
    function _poolInput(BalanceDelta delta, bool zeroForOne, uint256 fee) internal pure returns (uint256) {
        int128 paid = zeroForOne ? delta.amount0() : delta.amount1();
        if (paid >= 0) return 0;
        return uint256(uint128(-paid)) - fee;
    }

    /// @notice The current block number, through `clock` (see `BlockClock`).
    /// @return The block number.
    function _now() internal view returns (uint256) {
        return clock.number();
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
