// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/// @dev Global constant: steps per side the meter may take (SPEC 2.2). Registration guarantees a full walk
///         fits, so the capped branch of the meter is unreachable on a registered pool (property M-03).
uint256 constant MAX_WALK_STEPS = 32;

/// @dev Global constant: block records kept for exit pricing (SPEC 2.2). At least `MAX_MIN_STAY_BLOCKS`.
uint256 constant RING_SIZE = 256;

/// @dev Global constant: fixed-point scale of entry rates `w` (SPEC 2.2), 2^96.
uint256 constant RATE_SCALE = 1 << 96;

/// @dev Global constant: rate denominator in pips (SPEC 2.2). 1,000,000 pips is 100%.
uint256 constant PIPS = 1_000_000;

/// @dev Basis-point denominator for `bandBps` and `thresholdBps`. 10,000 basis points is 100%.
uint256 constant BPS = 10_000;

/// @dev Lower bound of `bandBps`, in basis points (SPEC 2.1).
uint16 constant MIN_BAND_BPS = 50;
/// @dev Upper bound of `bandBps`, in basis points (SPEC 2.1).
uint16 constant MAX_BAND_BPS = 1000;
/// @dev Upper bound of `thresholdBps`, in basis points (SPEC 2.1). The lower bound is zero.
uint16 constant MAX_THRESHOLD_BPS = 9000;
/// @dev Lower bound of `maxRatePips`, in pips (SPEC 2.1).
uint24 constant MIN_MAX_RATE_PIPS = 1;
/// @dev Upper bound of `maxRatePips`, in pips (SPEC 2.1). 50,000 pips is 5%.
uint24 constant MAX_MAX_RATE_PIPS = 50_000;
/// @dev Lower bound of `halfLifeBlocks`, in blocks (SPEC 2.1).
uint32 constant MIN_HALF_LIFE_BLOCKS = 1;
/// @dev Upper bound of `halfLifeBlocks`, in blocks (SPEC 2.1), 2^24.
uint32 constant MAX_HALF_LIFE_BLOCKS = 1 << 24;
/// @dev Lower bound of `minStayBlocks`, in blocks (SPEC 2.1).
uint16 constant MIN_MIN_STAY_BLOCKS = 1;
/// @dev Upper bound of `minStayBlocks`, in blocks (SPEC 2.1). Never above `RING_SIZE` (SPEC 2.2).
uint16 constant MAX_MIN_STAY_BLOCKS = 256;

/// @notice A side of the book (SPEC 1).
/// @dev `BID`: the price falls, `zeroForOne` swaps, token0 is the input. `ASK`: the price rises, `oneForZero`
///      swaps, token1 is the input.
enum Side {
    BID,
    ASK
}

/// @notice Why the meter declined to price a side (SPEC 4.3). A declined side prices at zero for the block.
enum DeclineReason {
    ANCHOR_MISMATCH,
    EXHAUSTED,
    CAPPED
}

/// @notice The `PoolConfig` field that failed validation in `createPool` (SPEC 2.3 step 2), in SPEC 2.1 order.
enum ConfigField {
    BAND_BPS,
    THRESHOLD_BPS,
    MAX_RATE_PIPS,
    HALF_LIFE_BLOCKS,
    MIN_STAY_BLOCKS,
    TARGET_BID,
    TARGET_ASK
}

/// @notice Per-pool parameters, fixed at `createPool` (SPEC 2.1).
/// @dev Packs into three slots: the five small fields with `targetBid` (232 bits), then `targetAsk`, then
///      `curator`. A stored config always has `targetBid > 0`, which is how the hook tells a registered pool.
/// @param bandBps Half-width `x` of the band, in basis points. 50 to 1,000.
/// @param thresholdBps Shortfall `s0` below which the rate is zero, in basis points. 0 to 9,000.
/// @param maxRatePips Rate at zero priced depth, in pips. 1 to 50,000.
/// @param halfLifeBlocks Half-life `H` of withheld depth, in blocks. 1 to 2^24.
/// @param minStayBlocks `k`, the age below which liquidity is young, in blocks. 1 to 256.
/// @param targetBid `T_bid`, the bid-side depth target, in token0. Greater than zero.
/// @param targetAsk `T_ask`, the ask-side depth target, in token1. Greater than zero.
/// @param curator Recorded for receipts and events; holds no privileges in v1. Zero means the caller.
struct PoolConfig {
    uint16 bandBps;
    uint16 thresholdBps;
    uint24 maxRatePips;
    uint32 halfLifeBlocks;
    uint16 minStayBlocks;
    uint128 targetBid;
    uint128 targetAsk;
    address curator;
}

/// @dev `OpenState.flags` and `BlockRecord.flags` bit: the bid walk reached the bid edge, so `D_bid` is exact.
uint8 constant FLAG_EXACT_BID = 1;
/// @dev Flags bit: the ask walk reached the ask edge, so `D_ask` is exact.
uint8 constant FLAG_EXACT_ASK = 2;
/// @dev Flags bit: the bid walk stopped early at the depth target, which proves `r_bid = 0` (M-07).
uint8 constant FLAG_PROVEN_BID = 4;
/// @dev Flags bit: the ask walk stopped early at the depth target, which proves `r_ask = 0` (M-07).
uint8 constant FLAG_PROVEN_ASK = 8;

/// @dev `BlockRecord.entryIndex` of a block that has no entry (SPEC 3 step 6, `entryIndex = none`).
uint40 constant NO_ENTRY = type(uint40).max;

/// @notice The measurement and prices of a pool's current block, written once by `_openBlock` (SPEC 3 step 6).
/// @dev Six slots. Slot 0 holds everything a later swap in the block reads (`blockNumber`, both rates), so the
///      swap path after the open costs one warm read. Depths fit in `uint128` because the meter's replayed input
///      is at most `2^128 - 1` (`BandMeter.UNBOUNDED_IN`). Priced depth is stored saturated at `2^128 - 1`;
///      every target is below `2^128`, so saturation never changes a rate.
/// @param blockNumber Block `b` this open belongs to, in blocks. Zero before the pool's first open.
/// @param rateBid `r_bid(b)`, in pips.
/// @param rateAsk `r_ask(b)`, in pips.
/// @param flags `FLAG_EXACT_*` and `FLAG_PROVEN_*` bits.
/// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
/// @param depthBid `D_bid(b)`, in token0; a lower bound when `FLAG_PROVEN_BID` is set.
/// @param depthAsk `D_ask(b)`, in token1; a lower bound when `FLAG_PROVEN_ASK` is set.
/// @param pricedBid `P_bid(b) = D_bid + W_bid`, in token0, saturated.
/// @param pricedAsk `P_ask(b) = D_ask + W_ask`, in token1, saturated.
/// @param surchargeBid `S_bid(b)`, surcharge collected this block, in token0. Written from Phase 3.
/// @param surchargeAsk `S_ask(b)`, surcharge collected this block, in token1. Written from Phase 3.
/// @param forfeitedBid `X_bid(b)`, the bid contributions of young parts removed this block that were present at its
///        open, in token0 (SPEC 8.2). Block `b`'s bid entry rate divides by `D_bid - X_bid`.
/// @param forfeitedAsk `X_ask(b)`, the same on the ask side, in token1.
struct OpenState {
    uint48 blockNumber;
    uint24 rateBid;
    uint24 rateAsk;
    uint8 flags;
    uint160 sqrtPriceX96;
    uint128 depthBid;
    uint128 depthAsk;
    uint128 pricedBid;
    uint128 pricedAsk;
    uint128 surchargeBid;
    uint128 surchargeAsk;
    uint128 forfeitedBid;
    uint128 forfeitedAsk;
}

/// @notice The ring record of one block, kept while young lots exist, for exit pricing (SPEC 3 step 6, 8.3).
/// @dev Four slots at ring slot `b % RING_SIZE`: the header packs exactly 256 bits; then `P`, `V` and `Yhat` as
///      `uint128` pairs. `V` is written by swaps from Phase 3, `Yhat` by the ghost walk from Phase 5.
/// @param blockNumber Block `b`, in blocks. A slot whose block differs from the one asked for is stale.
/// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
/// @param entryIndex Index of the block's entry, or `NO_ENTRY`.
/// @param flags `FLAG_EXACT_*` and `FLAG_PROVEN_*` bits, as in `OpenState`.
/// @param pricedBid `P_bid(b)`, in token0, saturated.
/// @param pricedAsk `P_ask(b)`, in token1, saturated.
/// @param volumeBid `V_bid(b)`, net surcharged input on the bid side, in token0.
/// @param volumeAsk `V_ask(b)`, net surcharged input on the ask side, in token1.
/// @param youngBid `Yhat_bid(b)`, the ghost book's bid band depth, in token0.
/// @param youngAsk `Yhat_ask(b)`, the ghost book's ask band depth, in token1.
struct BlockRecord {
    uint48 blockNumber;
    uint160 sqrtPriceX96;
    uint40 entryIndex;
    uint8 flags;
    uint128 pricedBid;
    uint128 pricedAsk;
    uint128 volumeBid;
    uint128 volumeAsk;
    uint128 youngBid;
    uint128 youngAsk;
}

/// @notice Withheld depth of a pool, stored as `(W0, b0)` per side (SPEC 5.2).
/// @dev Two slots. Both sides rebase at the same aged removal, so they share `lastBlock`. Saturates at
///      `2^128 - 1` rather than reverting, so an aged removal can never be blocked by accrual.
/// @param bid `W0` on the bid side, in token0.
/// @param ask `W0` on the ask side, in token1.
/// @param lastBlock Block `b0` of the last write, in blocks.
struct WithheldState {
    uint128 bid;
    uint128 ask;
    uint64 lastBlock;
}

/// @notice The record of a closed block that collected surcharge (SPEC 1 "Entry", SPEC 3 step 1).
/// @dev Three slots: the header packs the block and its open price; then the two entry rates. A position earns
///      `floor(c * w / RATE_SCALE)` per side from it (SPEC 7.1).
/// @param blockNumber Block `q` the entry closes, in blocks.
/// @param sqrtPriceX96 Open price `p_q`, as sqrtPriceX96; with `bandBps` it fixes the band of `q`.
/// @param wBid Bid entry rate `w_bid = floor(S_bid * RATE_SCALE / D_bid)`, token0 per unit of bid depth, scaled.
/// @param wAsk Ask entry rate `w_ask = floor(S_ask * RATE_SCALE / D_ask)`, token1 per unit of ask depth, scaled.
struct Entry {
    uint48 blockNumber;
    uint160 sqrtPriceX96;
    uint256 wBid;
    uint256 wAsk;
}

/// @notice A position's liquidity from one block on (SPEC 7.2).
/// @dev One slot. For an entry at block `q`, the position's liquidity at the open of `q` is the last segment with
///      `fromBlock < q`, so liquidity added in `q` itself earns nothing from `q` (D-03).
/// @param fromBlock Block of the change, in blocks.
/// @param liquidity Liquidity after the change, read from the PoolManager, in liquidity units.
struct Segment {
    uint48 fromBlock;
    uint128 liquidity;
}

/// @notice What the hook records about a position at its first add (ARCHITECTURE 3).
/// @param tickLower Lower tick of the range.
/// @param tickUpper Upper tick of the range.
/// @param sender The `sender` the PoolManager reported: the PositionManager or a direct caller (SPEC 7.4).
/// @param salt The position's salt; the PositionManager token id for its positions.
struct PositionMeta {
    int24 tickLower;
    int24 tickUpper;
    address sender;
    bytes32 salt;
}

/// @notice What a position is owed and can claim, per currency (SPEC 7.3, 7.4).
/// @param owed0 Owed in token0 (bid-side earnings).
/// @param owed1 Owed in token1 (ask-side earnings).
struct Owed {
    uint128 owed0;
    uint128 owed1;
}

/// @notice A position's place in the entry list and in its own segments, in one slot (SPEC 7.2, 7.3).
/// @param nextEntry Index of the next entry `settle` processes.
/// @param firstSegment Index of the first segment settlement has not deleted.
struct LedgerCursor {
    uint64 nextEntry;
    uint64 firstSegment;
}

/// @notice A registered pool's currencies, which a claim pays out in (SPEC 7.4).
/// @param currency0 The pool's currency0, the bid side's input.
/// @param currency1 The pool's currency1, the ask side's input.
struct PoolCurrencies {
    Currency currency0;
    Currency currency1;
}

/// @notice Liquidity added to a position in one block (SPEC 1 "Lot", 8.1).
/// @dev One slot. A lot is young while `block.number - addBlock < minStayBlocks`; adds to one position in one block
///      merge into one lot, which keeps a stable index.
/// @param addBlock Block of the add, in blocks.
/// @param liquidity Liquidity still held from this add, in liquidity units.
struct Lot {
    uint48 addBlock;
    uint128 liquidity;
}

/// @notice A young part of a removal: an amount drawn from one lot (SPEC 8.1).
/// @param addBlock The lot's add block, in blocks.
/// @param liquidity The amount drawn, in liquidity units.
struct YoungPart {
    uint48 addBlock;
    uint128 liquidity;
}

/// @notice A position's cumulative record of what it supplied, earned, withdrew and refunded (SPEC 9).
/// @dev Seven slots. Every field is cumulative and never decreases (E-01); `earned` is gross, so net earnings are
///      `earned - forfeited`.
/// @param firstBlock Block of the position's first add.
/// @param lastChangeBlock Block of its latest liquidity change.
/// @param entriesPresent Entries in which it had a nonzero contribution.
/// @param earned0 Settled earnings in token0, gross.
/// @param earned1 Settled earnings in token1, gross.
/// @param suppliedBid Sum of its bid contributions over entries with `w_bid > 0`, in token0.
/// @param suppliedAsk Sum of its ask contributions over entries with `w_ask > 0`, in token1.
/// @param addedInShortfallBid Bid contribution of liquidity it added while `r_bid > 0`, in token0.
/// @param addedInShortfallAsk Ask contribution of liquidity it added while `r_ask > 0`, in token1.
/// @param withdrawnInShortfallBid Bid contribution of aged liquidity it removed while `r_bid > 0`, in token0.
/// @param withdrawnInShortfallAsk Ask contribution of aged liquidity it removed while `r_ask > 0`, in token1.
/// @param refunded0 Refunds it paid, in token0.
/// @param refunded1 Refunds it paid, in token1.
/// @param forfeited0 Earnings it forfeited, in token0.
/// @param forfeited1 Earnings it forfeited, in token1.
struct Receipt {
    uint64 firstBlock;
    uint64 lastChangeBlock;
    uint32 entriesPresent;
    uint128 earned0;
    uint128 earned1;
    uint128 suppliedBid;
    uint128 suppliedAsk;
    uint128 addedInShortfallBid;
    uint128 addedInShortfallAsk;
    uint128 withdrawnInShortfallBid;
    uint128 withdrawnInShortfallAsk;
    uint128 refunded0;
    uint128 refunded1;
    uint128 forfeited0;
    uint128 forfeited1;
}
