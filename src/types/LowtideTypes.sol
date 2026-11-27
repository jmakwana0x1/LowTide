// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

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
