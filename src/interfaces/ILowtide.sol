// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {
    BlockRecord,
    ConfigField,
    DeclineReason,
    Entry,
    OpenState,
    Owed,
    PoolConfig,
    PositionMeta,
    Segment,
    Side
} from "../types/LowtideTypes.sol";

/// @title ILowtide
/// @notice External API of the LOWTIDE hook: pool registration, views, and every event and error of SPEC 12.
/// @dev `NotPoolManager` (SPEC 12) is inherited from OpenZeppelin `BaseHook`, which raises it on every callback
///      not sent by the PoolManager, so it is not redeclared here.
interface ILowtide {
    /// @notice Fires when `createPool` binds a pool to LOWTIDE.
    /// @param poolId The v4 pool id.
    /// @param curator The recorded curator; the caller when the config named none.
    /// @param cfg The config stored for the pool, fixed for its life.
    event PoolRegistered(PoolId indexed poolId, address indexed curator, PoolConfig cfg);

    /// @notice Fires at the open of a block, after the measurement and pricing of both sides (SPEC 3).
    /// @param poolId The v4 pool id.
    /// @param blockNumber The block being opened.
    /// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
    /// @param depthBid Measured bid depth `D_bid`, in token0.
    /// @param depthAsk Measured ask depth `D_ask`, in token1.
    /// @param pricedBid Priced bid depth `P_bid = D_bid + W_bid`, in token0.
    /// @param pricedAsk Priced ask depth `P_ask = D_ask + W_ask`, in token1.
    /// @param rateBid Bid surcharge rate for the block, in pips.
    /// @param rateAsk Ask surcharge rate for the block, in pips.
    event Opened(
        PoolId indexed poolId,
        uint256 blockNumber,
        uint160 sqrtPriceX96,
        uint256 depthBid,
        uint256 depthAsk,
        uint256 pricedBid,
        uint256 pricedAsk,
        uint24 rateBid,
        uint24 rateAsk
    );

    /// @notice Fires when the meter cannot complete a side's walk, so that side prices at zero (SPEC 4.3).
    /// @param poolId The v4 pool id.
    /// @param side The side whose measurement was declined.
    /// @param reason Why the walk did not complete.
    event MeasurementDeclined(PoolId indexed poolId, Side side, DeclineReason reason);

    /// @notice Fires when a swap pays the surcharge (SPEC 6.3).
    /// @param poolId The v4 pool id.
    /// @param side The side the swap consumed.
    /// @param sender The swap's `sender` as the PoolManager reports it.
    /// @param netInput Net input `N` that reached the pool, in the side's input currency.
    /// @param fee Surcharge collected, in the side's input currency.
    event Surcharged(PoolId indexed poolId, Side side, address indexed sender, uint256 netInput, uint256 fee);

    /// @notice Fires when the close of a surcharged block appends an entry (SPEC 3 step 1).
    /// @param poolId The v4 pool id.
    /// @param index The entry's index in the pool's entry list.
    /// @param blockNumber The closed block `q`.
    /// @param wBid Bid entry rate `w_bid`, surcharge per unit of depth scaled by `RATE_SCALE`.
    /// @param wAsk Ask entry rate `w_ask`, surcharge per unit of depth scaled by `RATE_SCALE`.
    event EntryAppended(
        PoolId indexed poolId, uint256 index, uint256 blockNumber, uint256 wBid, uint256 wAsk
    );

    /// @notice Fires when an aged removal adds its band contribution to withheld depth (SPEC 5.1).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @param bidDepth Bid contribution added to `W_bid`, in token0.
    /// @param askDepth Ask contribution added to `W_ask`, in token1.
    event Withheld(PoolId indexed poolId, bytes32 indexed positionKey, uint256 bidDepth, uint256 askDepth);

    /// @notice Fires when a young exit is priced (SPEC 8).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @param youngLiquidity Liquidity drawn from young lots, in liquidity units.
    /// @param refund0 Refund taken, in token0.
    /// @param refund1 Refund taken, in token1.
    /// @param forfeit0 Earnings forfeited, in token0.
    /// @param forfeit1 Earnings forfeited, in token1.
    event ExitPriced(
        PoolId indexed poolId,
        bytes32 indexed positionKey,
        uint128 youngLiquidity,
        uint256 refund0,
        uint256 refund1,
        uint256 forfeit0,
        uint256 forfeit1
    );

    /// @notice Fires when `settle` processes a page of entries for a position (SPEC 7.3).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @param fromIndex First entry index processed.
    /// @param toIndex Entry index the cursor advanced to, exclusive.
    /// @param earned0 Earnings credited, in token0.
    /// @param earned1 Earnings credited, in token1.
    event Settled(
        PoolId indexed poolId,
        bytes32 indexed positionKey,
        uint256 fromIndex,
        uint256 toIndex,
        uint256 earned0,
        uint256 earned1
    );

    /// @notice Fires when a position owner claims what it is owed (SPEC 7.4).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @param to Recipient of the tokens.
    /// @param amount0 Amount paid, in token0.
    /// @param amount1 Amount paid, in token1.
    event Claimed(
        PoolId indexed poolId,
        bytes32 indexed positionKey,
        address indexed to,
        uint256 amount0,
        uint256 amount1
    );

    /// @notice A pool is not bound to this hook: `createPool` got a key for another hook, or `beforeInitialize`
    ///         found no stored config (SPEC 2.3).
    error NotRegistered();

    /// @notice `initialize` was called on the PoolManager directly instead of through `createPool` (SPEC 2.3).
    error DirectInitialize();

    /// @notice The key carries the dynamic-fee flag; LOWTIDE never touches the LP fee (SPEC 2.3 step 1).
    error DynamicFeeRejected();

    /// @notice The band is too wide for the tick spacing: a walk could need more than `max` steps (SPEC 2.3).
    /// @param stepBound Steps a walk could need, from `BandEdges.stepBound`.
    /// @param max The cap, `MAX_WALK_STEPS`.
    error BandTooWideForSpacing(uint256 stepBound, uint256 max);

    /// @notice A config field is outside its SPEC 2.1 bounds (SPEC 2.3 step 2).
    /// @param field The first field, in SPEC 2.1 order, that failed.
    error ConfigOutOfBounds(ConfigField field);

    /// @notice The caller does not own the position it tried to claim for (SPEC 7.4).
    error NotPositionOwner();

    /// @notice Binds a new pool to LOWTIDE with a fixed config and initializes it on the PoolManager.
    /// @dev SPEC 2.3. The only path to a pool on this hook: `beforeInitialize` rejects every other sender.
    /// @param key The v4 pool key; `key.hooks` must be this hook and the fee must be static.
    /// @param sqrtPriceX96 Initial price, as sqrtPriceX96.
    /// @param cfg Pool parameters within SPEC 2.1 bounds; a zero `curator` records the caller.
    function createPool(PoolKey calldata key, uint160 sqrtPriceX96, PoolConfig calldata cfg) external;

    /// @notice Returns the config stored for a pool.
    /// @param poolId The v4 pool id.
    /// @return cfg The stored config; all zero when the pool is not registered.
    function configOf(PoolId poolId) external view returns (PoolConfig memory cfg);

    /// @notice Returns the measurement and prices stored at the pool's latest open (SPEC 3 step 6).
    /// @dev Every swap in `state.blockNumber` is priced at `state.rateBid` or `state.rateAsk` (property R-03).
    /// @param poolId The v4 pool id.
    /// @return state The latest open; all zero before the pool's first open.
    function openOf(PoolId poolId) external view returns (OpenState memory state);

    /// @notice Returns the ring record of a block, kept while young lots exist (SPEC 3 step 6).
    /// @param poolId The v4 pool id.
    /// @param blockNumber The block asked for, in blocks.
    /// @return record The record; all zero when the ring slot holds no record for `blockNumber`.
    function blockRecordOf(PoolId poolId, uint256 blockNumber)
        external
        view
        returns (BlockRecord memory record);

    /// @notice Returns the stored withheld depth and its rebase block (SPEC 5.2).
    /// @dev The stored values are `W0` at `lastBlock`; the value an open reads is their decay to its block.
    /// @param poolId The v4 pool id.
    /// @return w0Bid Stored `W0` on the bid side, in token0.
    /// @return w0Ask Stored `W0` on the ask side, in token1.
    /// @return lastBlock Block `b0` of the last write, in blocks.
    function withheldOf(PoolId poolId) external view returns (uint256 w0Bid, uint256 w0Ask, uint256 lastBlock);

    /// @notice Credits a position with its earnings from up to `maxEntries` entries past its cursor (SPEC 7.3).
    /// @dev Permissionless. The result never depends on how settlement is paged (D-06), and liquidity changes never
    ///      wait for it (D-07).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @param maxEntries Most entries to process, in entries.
    /// @return earned0 Earnings credited in this call, in token0.
    /// @return earned1 Earnings credited in this call, in token1.
    function settle(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        external
        returns (uint256 earned0, uint256 earned1);

    /// @notice Settles a position, then pays everything it is owed to `to` (SPEC 7.4).
    /// @dev Only the owner may claim: the PositionManager NFT owner when the position's sender is the PositionManager,
    ///      the sender otherwise (S-03). Non-reentrant; the payout burns the hook's ERC-6909 claims and takes the tokens
    ///      inside a PoolManager unlock (S-05).
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @param to Recipient of the tokens.
    /// @param maxEntries Most entries to settle first, in entries.
    /// @return amount0 Paid, in token0.
    /// @return amount1 Paid, in token1.
    function claim(PoolId poolId, bytes32 positionKey, address to, uint256 maxEntries)
        external
        returns (uint256 amount0, uint256 amount1);

    /// @notice Returns a position's record, its settlement cursor and what it is owed.
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @return meta Ticks, sender and salt; all zero for an unknown position.
    /// @return cursor Index of the next entry `settle` processes.
    /// @return owed Owed per currency.
    function positionOf(PoolId poolId, bytes32 positionKey)
        external
        view
        returns (PositionMeta memory meta, uint256 cursor, Owed memory owed);

    /// @notice Returns a position's live segments, oldest first; settlement deletes the ones it has passed.
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key, unique within the pool.
    /// @return segments The live segments.
    function segmentsOf(PoolId poolId, bytes32 positionKey) external view returns (Segment[] memory segments);

    /// @notice Returns how many entries a pool has appended.
    /// @param poolId The v4 pool id.
    /// @return The entry count.
    function entryCount(PoolId poolId) external view returns (uint256);

    /// @notice Returns one of a pool's entries.
    /// @param poolId The v4 pool id.
    /// @param index The entry's index.
    /// @return The entry.
    function entryAt(PoolId poolId, uint256 index) external view returns (Entry memory);

    /// @notice Expires up to `n` matured lots of a pool from the head of its FIFO queue (SPEC 8.1).
    /// @dev Permissionless. Each open already expires up to `EXPIRY_PER_OPEN`; this catches up a backlog, which can
    ///      only overstate `Yhat` meanwhile.
    /// @param poolId The v4 pool id.
    /// @param n Most lots to expire.
    /// @return expired Lots expired.
    function expire(PoolId poolId, uint256 n) external returns (uint256 expired);

    /// @notice Continues a lagging young pointer's move toward the pool's current price (SPEC 8.3).
    /// @dev Permissionless. Each open moves the pointer at most `POINTER_WORDS_PER_OPEN` bitmap words and, while it lags,
    ///      stores `Yhat = D`; this finishes a longer move in pages.
    /// @param poolId The v4 pool id.
    /// @param words Most bitmap words to read.
    /// @return reached Whether the pointer reached the current price's tick.
    function advancePointer(PoolId poolId, uint256 words) external returns (bool reached);

    /// @notice Returns a pool's young pointer and expiry queue (SPEC 8.1, 8.3).
    /// @param poolId The v4 pool id.
    /// @return pointerTick The tick the young pointer reached: the last open's `slot0` tick, unless it lags (SPEC 8.3).
    /// @return active Unexpired lots' liquidity active at `pointerTick`, in liquidity units.
    /// @return head Index of the next lot to expire.
    /// @return queued Lots ever queued.
    function ghostOf(PoolId poolId)
        external
        view
        returns (int24 pointerTick, uint128 active, uint256 head, uint256 queued);

    /// @notice Returns the ghost book's young `liquidityNet` at one tick (SPEC 8.1).
    /// @param poolId The v4 pool id.
    /// @param tick The tick.
    /// @return The young net liquidity, in liquidity units.
    function youngNetAt(PoolId poolId, int24 tick) external view returns (int128);
}
