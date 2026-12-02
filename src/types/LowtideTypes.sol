// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/// @dev Global constant: steps per side the meter may take (SPEC 2.2). Registration guarantees a full walk
///         fits, so the capped branch of the meter is unreachable on a registered pool (property M-03).
uint256 constant MAX_WALK_STEPS = 32;

/// @dev Global constant: block records kept for exit pricing (SPEC 2.2). At least `MAX_MIN_STAY_BLOCKS`.
uint256 constant RING_SIZE = 256;

/// @dev Global constant: matured lots each open expires from the FIFO queue (SPEC 2.2, 8.1).
uint256 constant EXPIRY_PER_OPEN = 8;

/// @dev Global constant: bitmap words each open moves the young pointer across (SPEC 2.2, 8.3).
uint256 constant POINTER_WORDS_PER_OPEN = 32;

/// @dev Global constant: initialized ticks each open's pointer move crosses at most (SPEC 2.2, 8.3).
uint256 constant POINTER_CROSSINGS_PER_OPEN = 256;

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
/// @dev `OpenState.flags` bit only: a young exit this block added bid forfeited depth `X_bid`, so later bid swaps pay
///      `rate(P_bid - X_bid)` (SPEC 5.3). Set by exits, cleared by the next open; never in a ring record.
uint8 constant FLAG_RAISED_BID = 16;
/// @dev `OpenState.flags` bit only: the same for the ask side.
uint8 constant FLAG_RAISED_ASK = 32;

/// @dev `BlockRecord.entryIndex` of a block that has no entry (SPEC 3 step 6, `entryIndex = none`).
uint40 constant NO_ENTRY = type(uint40).max;

/// @notice The measurement and prices of a pool's current block, written by `_openBlock` (SPEC 3 step 6); swaps add to
///         `S`, and young exits add to `X`, `S` and the raised bits (SPEC 5.3, 8.2).
/// @dev Six slots. Slot 0 holds everything a later swap in the block reads (`blockNumber`, both rates), so the
///      swap path after the open costs one warm read. Depths fit in `uint128` because the meter's replayed input
///      is at most `2^128 - 1` (`BandMeter.UNBOUNDED_IN`). Priced depth is stored saturated at `2^128 - 1`;
///      every target is below `2^128`, so saturation never changes a rate.
/// @param blockNumber Block `b` this open belongs to, in blocks. Zero before the pool's first open.
/// @param rateBid `r_bid(b)`, in pips.
/// @param rateAsk `r_ask(b)`, in pips.
/// @param flags `FLAG_EXACT_*` and `FLAG_PROVEN_*` bits from the open, and `FLAG_RAISED_*` bits a young exit sets
///        later in the block (SPEC 5.3).
/// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
/// @param depthBid `D_bid(b)`, in token0; a lower bound when `FLAG_PROVEN_BID` is set.
/// @param depthAsk `D_ask(b)`, in token1; a lower bound when `FLAG_PROVEN_ASK` is set.
/// @param pricedBid `P_bid(b) = D_bid + W_bid`, in token0, saturated.
/// @param pricedAsk `P_ask(b) = D_ask + W_ask`, in token1, saturated.
/// @param surchargeBid `S_bid(b)`, surcharge collected this block, in token0.
/// @param surchargeAsk `S_ask(b)`, surcharge collected this block, in token1.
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
/// @dev Six slots at ring slot `b % RING_SIZE`: the header packs exactly 256 bits; then `P`, `V`, `Yhat`, `F` and `X`
///      as `uint128` pairs. `V` and `F` are written by swaps, `Yhat` by the ghost walk, `X` by young exits.
/// @param blockNumber Block `b`, in blocks. A slot whose block differs from the one asked for is stale.
/// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
/// @param entryIndex Index of the block's entry, or `NO_ENTRY`.
/// @param flags `FLAG_EXACT_*` and `FLAG_PROVEN_*` bits, as in `OpenState`.
/// @param pricedBid `P_bid(b)`, in token0, saturated.
/// @param pricedAsk `P_ask(b)`, in token1, saturated.
/// @param volumeBid `V_bid(b)`, the net input of every bid swap in the block, in token0.
/// @param volumeAsk `V_ask(b)`, the net input of every ask swap in the block, in token1.
/// @param youngBid `Yhat_bid(b)`, the ghost book's bid band depth, in token0; `D_bid` while the pointer lags.
/// @param youngAsk `Yhat_ask(b)`, the ghost book's ask band depth, in token1.
/// @param feesBid `F_bid(b)`, the fees actually charged on bid swaps in the block, in token0 (SPEC 6.3).
/// @param feesAsk `F_ask(b)`, the fees actually charged on ask swaps in the block, in token1.
/// @param forfeitedBid `X_bid(b)`, the bid forfeited depth young exits added in the block, in token0 (SPEC 8.2, 8.3).
/// @param forfeitedAsk `X_ask(b)`, the same on the ask side, in token1.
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
    uint128 feesBid;
    uint128 feesAsk;
    uint128 forfeitedBid;
    uint128 forfeitedAsk;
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

/// @notice A registered pool's currencies, which a claim pays out in (SPEC 7.4), and its tick spacing.
/// @dev Two slots: the spacing packs beside `currency1`. `advancePointer` (SPEC 8.3) reads the spacing, since it takes
///      only the pool id.
/// @param currency0 The pool's currency0, the bid side's input.
/// @param currency1 The pool's currency1, the ask side's input.
/// @param tickSpacing The pool's tick spacing.
struct PoolCurrencies {
    Currency currency0;
    Currency currency1;
    int24 tickSpacing;
}

/// @notice Liquidity added to a position in one block (SPEC 1 "Lot", 8.1).
/// @dev Two slots. A lot is young while `block.number - addBlock < minStayBlocks`; adds to one position in one block
///      merge into one lot, which keeps a stable index and sums what its adds consumed.
/// @param addBlock Block of the add, in blocks.
/// @param liquidity Liquidity still held from this add, in liquidity units.
/// @param consumedBid Bid withheld depth its adds consumed and a young exit has not given back, in token0 (SPEC 5.1).
/// @param consumedAsk Ask withheld depth its adds consumed and a young exit has not given back, in token1 (SPEC 5.1).
struct Lot {
    uint48 addBlock;
    uint128 liquidity;
    uint128 consumedBid;
    uint128 consumedAsk;
}

/// @notice A position's lots and its oldest unexpired one (SPEC 8.1).
/// @dev Lots below `firstLive` have been expired: their remaining liquidity belongs to the aged remainder and is out
///      of the ghost book. A position's lots expire in index order because the pool's queue is FIFO in add order.
/// @param lots The position's lots, in add order.
/// @param firstLive Index of the oldest lot not yet expired.
struct LotBook {
    Lot[] lots;
    uint64 firstLive;
}

/// @notice One entry of the pool's FIFO expiry queue: a lot, where it lives and where its liquidity sits.
/// @dev Two slots. The ticks and add block are copied here so expiry reads one record, not the position.
/// @param ledgerId The position's ledger id.
/// @param lotIndex The lot's index in the position's `LotBook`.
/// @param tickLower The position's lower tick.
/// @param tickUpper The position's upper tick.
/// @param addBlock The lot's add block, in blocks.
struct LotRef {
    bytes32 ledgerId;
    uint32 lotIndex;
    int24 tickLower;
    int24 tickUpper;
    uint48 addBlock;
}

/// @notice The ghost book of a pool's unexpired lots (SPEC 8.1, 8.3).
/// @dev `youngNet` mirrors v4's `liquidityNet` for the unexpired lots only; `pointerTick` is the tick the young pointer
///      last reached (the open's `slot0` tick unless it lags) and `active` the unexpired liquidity whose range contains
///      it (`lower <= tick < upper`, v4's convention). The queue holds every lot once, in add order, at indexes
///      `[head, tail)`. The header packs `pointerTick`, `head`, `tail` and `active` into one slot, nonzero once a lot was
///      ever queued.
/// @param youngNet Young `liquidityNet` per tick, in liquidity units.
/// @param pointerTick The young pointer's tick.
/// @param head Index of the next lot to expire.
/// @param tail Index the next queued lot takes: lots ever queued.
/// @param active Unexpired liquidity active at `pointerTick`, in liquidity units.
/// @param queue Every lot in add order, by queue index.
struct GhostState {
    mapping(int24 tick => int128 net) youngNet;
    int24 pointerTick;
    uint40 head;
    uint40 tail;
    uint128 active;
    mapping(uint256 index => LotRef lot) queue;
}

/// @notice A young part of a removal: an amount drawn from one lot (SPEC 8.1).
/// @param addBlock The lot's add block, in blocks.
/// @param liquidity The amount drawn, in liquidity units.
struct YoungPart {
    uint48 addBlock;
    uint128 liquidity;
}

/// @notice A position's cumulative record of what it supplied, earned, withdrew and refunded (SPEC 9).
/// @dev Seven slots. Every field is cumulative and never decreases (E-01); `earned` is gross of forfeits, and
///      `forfeited` counts everything a young exit gave up, settled or not, in the currency it was collected in.
/// @param firstBlock Block of the position's first add.
/// @param lastChangeBlock Block of its latest liquidity change.
/// @param entriesPresent Entries in which it had a nonzero contribution.
/// @param youngExits Removals that drew any young liquidity, whether or not they paid anything back; saturates at
///        `2^32 - 1`.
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
    uint32 youngExits;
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
