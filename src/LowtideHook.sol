// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Storage layout. Later phases add their slot groups here, one line each, in the order they land.
//   _configs     mapping(PoolId => PoolConfig), 3 slots per pool         SPEC 2.1, 2.3. Written once by `createPool`.
//   _opens       mapping(PoolId => OpenState), 6 slots per pool          SPEC 3 step 6. Written by `_openBlock`.
//   _withheld    mapping(PoolId => WithheldState), 2 slots per pool      SPEC 5.1, 5.2. Read by `_openBlock` only.
//   _ring        mapping(PoolId => BlockRecord[256]), 4 slots per record SPEC 3 step 6. Written while the ring is active.
//   _youngUntil  mapping(PoolId => uint64), 1 slot per pool              SPEC 3 step 4, 8.1. Written by adds.
//   transient    EXACT_IN_FEE_SLOT, 1 transient slot                     SPEC 6.1, 6.3. The exact-input fee, carried from
//                                                                        `beforeSwap` to `afterSwap` of one swap, then cleared.
//   _entries     mapping(PoolId => Entry[]), 3 slots per entry           SPEC 3 step 1, 7. Appended by the block close.
//   _positions   mapping(ledgerId => PositionMeta), 2 slots per position SPEC 7.3. Written at a position's first add.
//   _segments    mapping(ledgerId => Segment[]), 1 slot per segment      SPEC 7.2. Appended by liquidity changes.
//   _cursors     mapping(ledgerId => LedgerCursor), 1 slot per position  SPEC 7.3. Advanced by settlement.
//   _owed        mapping(ledgerId => Owed), 1 slot per position          SPEC 7.3, 7.4. Credited by settle, zeroed by claim.
//   _currencies  mapping(PoolId => PoolCurrencies), 2 slots per pool     SPEC 7.4. Written once by `createPool`.
//   transient    OpenZeppelin ReentrancyGuardTransient slot              SPEC 7.4, S-05. Held for the length of `claim`.
//   _lots        mapping(ledgerId => Lot[]), 1 slot per lot              SPEC 8.1. Appended by adds, drawn by removals.
//   _receipts    mapping(ledgerId => Receipt), 7 slots per position      SPEC 9. Cumulative, never decreasing.
//   ledgerId is keccak256(abi.encode(poolId, positionKey)): v4 position keys are unique only within a pool.

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary,
    toBeforeSwapDelta
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";

import {IDepthReceipt} from "./interfaces/IDepthReceipt.sol";
import {ILowtide} from "./interfaces/ILowtide.sol";
import {BandEdges} from "./libraries/BandEdges.sol";
import {BandMeter} from "./libraries/BandMeter.sol";
import {EntryLog} from "./libraries/EntryLog.sol";
import {ExitPricing} from "./libraries/ExitPricing.sol";
import {PositionLedger} from "./libraries/PositionLedger.sol";
import {RateCurve} from "./libraries/RateCurve.sol";
import {Withheld as WithheldLib} from "./libraries/Withheld.sol";
import {
    BlockRecord,
    ConfigField,
    DeclineReason,
    Entry,
    FLAG_EXACT_ASK,
    FLAG_EXACT_BID,
    FLAG_PROVEN_BID,
    LedgerCursor,
    Lot,
    MAX_BAND_BPS,
    MAX_HALF_LIFE_BLOCKS,
    MAX_MAX_RATE_PIPS,
    MAX_MIN_STAY_BLOCKS,
    MAX_THRESHOLD_BPS,
    MAX_WALK_STEPS,
    MIN_BAND_BPS,
    MIN_HALF_LIFE_BLOCKS,
    MIN_MAX_RATE_PIPS,
    MIN_MIN_STAY_BLOCKS,
    NO_ENTRY,
    OpenState,
    Owed,
    PoolConfig,
    PoolCurrencies,
    PositionMeta,
    RING_SIZE,
    Receipt,
    Segment,
    Side,
    WithheldState,
    YoungPart
} from "./types/LowtideTypes.sol";

/// @title LowtideHook
/// @notice Uniswap v4 hook that prices and pays for executable depth within a band around the block-open price.
/// @dev The SPEC 11 permission table, pool binding through `createPool` (SPEC 2.3), and the open (SPEC 3): the
///      first `before*` callback of each block measures the band once and prices both sides for the block
///      (SPEC 4, 5). Swaps on a short side pay the surcharge through return deltas into ERC-6909 claims (SPEC 6);
///      each closed block becomes an entry that positions present at its open settle and claim (SPEC 7). Exit pricing
///      and receipts arrive in Phase 5 behind the same entrypoints.
contract LowtideHook is BaseHook, ReentrancyGuardTransient, IUnlockCallback, ILowtide, IDepthReceipt {
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    /// @notice Transient slot holding the exact-input fee between `beforeSwap` and `afterSwap` of one swap.
    /// @dev `keccak256("lowtide.exactInFee")`, written as a literal because inline assembly takes only literal
    ///      constants. The two callbacks of one swap run back to back inside the PoolManager's swap, so one slot
    ///      serves every pool; `afterSwap` clears it, so a later swap in the transaction never reads a stale fee
    ///      (`test_C03_transientFeeClearedBetweenSwaps`).
    bytes32 internal constant EXACT_IN_FEE_SLOT =
        0x28bef312ef64964a8717f2d7b4ea3e10c5625be8b6995f6acc12af6c28f5386c;

    /// @notice Largest gross input the exact-input fee is computed on, in the input currency: `2^128 - 1`.
    /// @dev SPEC 6.1: `A = min(-amountSpecified, 2^128 - 1)`. v4 settles in `int128`, so no swapper can pay for a
    ///      larger input. Capping the fee's base keeps the fee below `2^127`, so its `int128` cast is safe and the hook
    ///      itself never reverts, and capping rather than waiving keeps an inflated `amountSpecified` from dodging the
    ///      surcharge. Such a swap still owes a fee it cannot settle on a short side: that is the swap-to-price
    ///      exception of C-05 and SPEC 14.10.
    uint256 internal constant MAX_FEE_BASE = type(uint128).max;

    /// @notice One side's measurement and price at an open.
    /// @dev Flags use the bid bit positions (`FLAG_EXACT_BID`, `FLAG_PROVEN_BID`); `_storeOpen` shifts the ask's
    ///      left by one into `FLAG_EXACT_ASK`, `FLAG_PROVEN_ASK`.
    /// @param depth `D_s(b)`, in the side's input currency.
    /// @param priced `P_s(b) = D + W`, in the same currency, saturated at `2^128 - 1`.
    /// @param rate `r_s(b)`, in pips.
    /// @param flags Exact or proven, in the bid bit positions; zero when declined.
    struct SidePrice {
        uint128 depth;
        uint128 priced;
        uint24 rate;
        uint8 flags;
    }

    /// @notice Config of each registered pool, fixed at `createPool` (SPEC 2.1).
    /// @dev A registered pool always has `targetBid > 0` (SPEC 2.3 step 2), so a zero target means "not
    ///      registered". Never written outside `createPool`.
    mapping(PoolId poolId => PoolConfig cfg) internal _configs;

    /// @notice The latest open of each pool (SPEC 3 step 6).
    /// @dev Written once per block, by `_openBlock` at the block's first `before*` callback; a later callback in
    ///      the same block finds `blockNumber == block.number` and leaves it alone (R-03, R-07).
    mapping(PoolId poolId => OpenState state) internal _opens;

    /// @notice Withheld depth of each pool, stored as `(W0, b0)` (SPEC 5.2).
    /// @dev Written only by aged removals (Phase 5). The open reads its decayed value and never writes it back.
    mapping(PoolId poolId => WithheldState w) internal _withheld;

    /// @notice Ring of block records of each pool, at slot `block % RING_SIZE` (SPEC 3 step 6).
    /// @dev A record is written only while the ring is active; a slot whose `blockNumber` differs is stale.
    mapping(PoolId poolId => BlockRecord[RING_SIZE] ring) internal _ring;

    /// @notice First block at which every lot added so far in each pool is aged, in blocks (SPEC 8.1).
    /// @dev `max(addBlock + minStayBlocks)` over every add. The ring is active, and the open walks `FULL`,
    ///      while `block.number < _youngUntil` (SPEC 3 step 4).
    mapping(PoolId poolId => uint64 blockNumber) internal _youngUntil;

    /// @notice The v4 PositionManager whose NFT owners claim its positions (SPEC 7.4).
    address public immutable positionManager;

    /// @notice Each pool's entries, one per closed surcharged block, in block order (SPEC 3 step 1, 7).
    mapping(PoolId poolId => Entry[] entries) internal _entries;

    /// @notice Each position's record, keyed by `_ledgerId(poolId, positionKey)` (SPEC 7.3).
    /// @dev Written at the position's first add; `sender == address(0)` means unknown.
    mapping(bytes32 ledgerId => PositionMeta meta) internal _positions;

    /// @notice Each position's liquidity segments, oldest first; settlement deletes those it has passed (SPEC 7.2).
    mapping(bytes32 ledgerId => Segment[] segments) internal _segments;

    /// @notice Each position's settlement cursor and first live segment, in one slot.
    mapping(bytes32 ledgerId => LedgerCursor cursor) internal _cursors;

    /// @notice Each registered pool's currencies, recorded at `createPool`, which claims pay out in.
    mapping(PoolId poolId => PoolCurrencies currencies) internal _currencies;

    /// @notice Each position's lots, one per block with an add, oldest first (SPEC 8.1).
    mapping(bytes32 ledgerId => Lot[] lots) internal _lots;

    /// @notice Each position's receipt (SPEC 9).
    mapping(bytes32 ledgerId => Receipt receipt) internal _receipts;

    /// @notice What each position is owed and can claim, per currency (SPEC 7.3, 7.4).
    mapping(bytes32 ledgerId => Owed owed) internal _owed;

    /// @notice Deploys the hook against a PoolManager and the PositionManager whose positions it pays.
    /// @dev BaseHook validates that this contract's address carries exactly the `getHookPermissions` flags
    ///      (property S-01), so a deployment at an unmined address reverts here.
    /// @param manager The v4 PoolManager this hook serves.
    /// @param positionManager_ The v4 PositionManager; its NFT owners claim its positions (SPEC 7.4, S-03).
    constructor(IPoolManager manager, address positionManager_) BaseHook(manager) {
        positionManager = positionManager_;
    }

    /// @inheritdoc ILowtide
    function settle(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        external
        returns (uint256 earned0, uint256 earned1)
    {
        (earned0, earned1) = _settle(poolId, positionKey, maxEntries);
    }

    /// @inheritdoc ILowtide
    /// @dev SPEC 7.4. Checks the owner first (S-03), settles, zeroes `owed`, then pays inside a PoolManager unlock:
    ///      `unlockCallback` burns the hook's ERC-6909 claims and takes the tokens to `to`, so the hook ends with no
    ///      open delta. `nonReentrant` (S-05) covers the whole call, including the payout transfers.
    function claim(PoolId poolId, bytes32 positionKey, address to, uint256 maxEntries)
        external
        nonReentrant
        returns (uint256 amount0, uint256 amount1)
    {
        bytes32 id = _ledgerId(poolId, positionKey);
        PositionMeta storage meta = _positions[id];
        if (meta.sender == address(0) || msg.sender != _ownerOf(meta)) revert NotPositionOwner();
        _settle(poolId, positionKey, maxEntries);
        Owed storage owed = _owed[id];
        (amount0, amount1) = (owed.owed0, owed.owed1);
        if (amount0 == 0 && amount1 == 0) return (amount0, amount1);
        (owed.owed0, owed.owed1) = (0, 0);
        PoolCurrencies storage c = _currencies[poolId];
        // Read only the currencies being paid: a one-sided claim skips the other slot.
        Currency c0 = amount0 != 0 ? c.currency0 : Currency.wrap(address(0));
        Currency c1 = amount1 != 0 ? c.currency1 : Currency.wrap(address(0));
        if (poolManager.isUnlocked()) {
            // Already inside the caller's unlock (a router that owns the position): pay in place. Burn credits and take
            // debits the hook's delta by the same amount, so the caller's unlock still settles.
            if (amount0 != 0) _payOut(c0, to, amount0);
            if (amount1 != 0) _payOut(c1, to, amount1);
        } else {
            // External call: the PoolManager calls back `unlockCallback`, which only burns this hook's claims and takes
            // exactly the owed amounts; `owed` is already zero, so nothing here can be paid twice.
            poolManager.unlock(abi.encode(c0, c1, to, amount0, amount1));
        }
        emit Claimed(poolId, positionKey, to, amount0, amount1);
    }

    /// @notice Pays a claim inside the PoolManager's unlock: burns the hook's claims and takes the tokens to the owner.
    /// @dev Only the PoolManager may call it (S-05), and only while `claim` holds the reentrancy guard: the
    ///      PoolManager calls back only the contract that unlocked, which is this hook inside `claim`, and the guard
    ///      check keeps any later unlock caller from reaching this payout. Burning credits the hook's delta and taking
    ///      debits it by the same amount, so the unlock settles to zero.
    /// @param data `abi.encode(currency0, currency1, to, amount0, amount1)` from `claim`.
    /// @return Empty.
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        if (!_reentrancyGuardEntered()) revert NotPoolManager();
        (Currency c0, Currency c1, address to, uint256 amount0, uint256 amount1) =
            abi.decode(data, (Currency, Currency, address, uint256, uint256));
        if (amount0 != 0) _payOut(c0, to, amount0);
        if (amount1 != 0) _payOut(c1, to, amount1);
        return "";
    }

    /// @inheritdoc ILowtide
    function positionOf(PoolId poolId, bytes32 positionKey)
        external
        view
        returns (PositionMeta memory meta, uint256 cursor, Owed memory owed)
    {
        bytes32 id = _ledgerId(poolId, positionKey);
        (meta, cursor, owed) = (_positions[id], _cursors[id].nextEntry, _owed[id]);
    }

    /// @inheritdoc ILowtide
    function segmentsOf(PoolId poolId, bytes32 positionKey)
        external
        view
        returns (Segment[] memory segments)
    {
        bytes32 id = _ledgerId(poolId, positionKey);
        Segment[] storage all = _segments[id];
        uint256 first = _cursors[id].firstSegment;
        segments = new Segment[](all.length - first);
        // Bounded by the position's live segments: one per block with a liquidity change since its last settlement.
        for (uint256 i; i < segments.length; i++) {
            segments[i] = all[first + i];
        }
    }

    /// @inheritdoc ILowtide
    function entryCount(PoolId poolId) external view returns (uint256) {
        return _entries[poolId].length;
    }

    /// @inheritdoc ILowtide
    function entryAt(PoolId poolId, uint256 index) external view returns (Entry memory) {
        return _entries[poolId][index];
    }

    /// @inheritdoc IDepthReceipt
    function receiptOf(PoolId poolId, bytes32 positionKey) external view returns (Receipt memory) {
        return _receipts[_ledgerId(poolId, positionKey)];
    }

    /// @inheritdoc IDepthReceipt
    /// @dev SPEC 9: the settled receipt plus what `settle` would credit over the next `maxEntries` entries, through
    ///      `PositionLedger.previewReceipt`, which changes nothing.
    function pendingReceipt(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        external
        view
        returns (Receipt memory r)
    {
        bytes32 id = _ledgerId(poolId, positionKey);
        PositionMeta storage meta = _positions[id];
        if (meta.sender == address(0)) return _receipts[id];
        r = PositionLedger.previewReceipt(
            _entries[poolId],
            _segments[id],
            _cursors[id],
            _receipts[id],
            maxEntries,
            meta.tickLower,
            meta.tickUpper,
            _configs[poolId].bandBps
        );
    }

    /// @inheritdoc ILowtide
    /// @dev SPEC 2.3, checks in order: the key names this hook, the fee is static, every SPEC 2.1 bound holds,
    ///      the tick spacing is one v4 accepts, and a full walk fits in `MAX_WALK_STEPS`. The config is stored
    ///      before `initialize`, so `_beforeInitialize` finds it; a revert inside `initialize` (for example an
    ///      already initialized key) unwinds the store, so a pool's config is written exactly once.
    function createPool(PoolKey calldata key, uint160 sqrtPriceX96, PoolConfig calldata cfg) external {
        if (address(key.hooks) != address(this)) revert NotRegistered();
        if (LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeRejected();
        _validateConfig(cfg);
        _validateSpacing(key.tickSpacing, cfg.bandBps);

        PoolId poolId = key.toId();
        PoolConfig memory stored = cfg;
        // SPEC 2.1: the curator defaults to the caller. It holds no privileges in v1, so this is a record only.
        if (stored.curator == address(0)) stored.curator = msg.sender;
        _configs[poolId] = stored;
        _currencies[poolId] = PoolCurrencies({currency0: key.currency0, currency1: key.currency1});
        // forge-lint: disable-next-line(reentrancy-events) false positive: no external call precedes this line.
        emit PoolRegistered(poolId, stored.curator, stored);

        // External call last. The PoolManager calls back into `_beforeInitialize`, which accepts it because
        // the sender is this contract and the config now exists.
        // The returned start tick follows from sqrtPriceX96; the open reads slot0 itself, so it is unused.
        // forge-lint: disable-next-line(unused-return)
        poolManager.initialize(key, sqrtPriceX96);
    }

    /// @inheritdoc ILowtide
    function configOf(PoolId poolId) external view returns (PoolConfig memory cfg) {
        cfg = _configs[poolId];
    }

    /// @inheritdoc ILowtide
    function openOf(PoolId poolId) external view returns (OpenState memory state) {
        state = _opens[poolId];
    }

    /// @inheritdoc ILowtide
    function blockRecordOf(PoolId poolId, uint256 blockNumber)
        external
        view
        returns (BlockRecord memory record)
    {
        BlockRecord storage slot = _ring[poolId][blockNumber % RING_SIZE];
        if (slot.blockNumber == blockNumber) record = slot;
    }

    /// @inheritdoc ILowtide
    function withheldOf(PoolId poolId)
        external
        view
        returns (uint256 w0Bid, uint256 w0Ask, uint256 lastBlock)
    {
        WithheldState storage w = _withheld[poolId];
        (w0Bid, w0Ask, lastBlock) = (w.bid, w.ask, w.lastBlock);
    }

    /// @notice The SPEC 11 permission table.
    /// @dev Property S-01: the deployed address must carry exactly these flags. Donations change neither price
    ///      nor liquidity, so neither donate callback is set; no liquidity add ever returns a delta.
    /// @return permissions The flags this hook implements.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory permissions) {
        permissions = Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: true,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: true,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: true
        });
    }

    /// @notice Admits a pool initialization only when it comes from `createPool` for a registered config.
    /// @dev SPEC 2.3, property S-02. Rejects the direct path first. The `NotRegistered` branch cannot be
    ///      reached from outside, because `createPool` stores the config before it calls `initialize`; it stays
    ///      as defense in depth.
    /// @param sender The caller of `PoolManager.initialize`.
    /// @param key The pool key being initialized.
    /// @return The `beforeInitialize` selector.
    function _beforeInitialize(address sender, PoolKey calldata key, uint160)
        internal
        view
        override
        returns (bytes4)
    {
        if (sender != address(this)) revert DirectInitialize();
        if (_configs[key.toId()].targetBid == 0) revert NotRegistered();
        return this.beforeInitialize.selector;
    }

    /// @notice Runs the open before liquidity is added, so the block's measurement never includes it (R-07).
    /// @dev SPEC 3. Returns no delta.
    /// @param key The pool key.
    /// @return The `beforeAddLiquidity` selector.
    function _beforeAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) internal override returns (bytes4) {
        _openBlock(key);
        return this.beforeAddLiquidity.selector;
    }

    /// @notice Records the position's new liquidity as a segment, and that the pool holds a young lot until
    ///         `minStayBlocks` from now. No delta, ever (SPEC 11).
    /// @dev SPEC 7.2, 3 step 4 and 8.1: an add only appends a segment and never waits for settlement (D-07); while
    ///      `block.number < _youngUntil` the open walks `FULL` and writes a ring record. The PoolManager calls this
    ///      only for `liquidityDelta > 0`. Phase 5 adds lots and receipts here (SPEC 8.1, 9).
    /// @param sender The modifyLiquidity `sender`: the PositionManager or a direct caller.
    /// @param key The pool key.
    /// @param params The add.
    /// @return The `afterAddLiquidity` selector.
    /// @return A zero delta; `afterAddLiquidityReturnDelta` is not set.
    function _afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        PoolId poolId = _recordLiquidity(sender, key, params);
        _recordAdd(poolId, sender, params);
        // block.number < 2^48 on every chain this hook targets (the bound `_storeOpen` states), and
        // minStayBlocks <= 256, so the sum is far below 2^64.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 until = uint64(block.number + _configs[poolId].minStayBlocks);
        if (until > _youngUntil[poolId]) _youngUntil[poolId] = until;
        return (this.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    /// @notice Runs the open before liquidity is removed, so the block's measurement still includes it (R-07).
    /// @dev SPEC 3. Returns no delta.
    /// @param key The pool key.
    /// @return The `beforeRemoveLiquidity` selector.
    function _beforeRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) internal override returns (bytes4) {
        _openBlock(key);
        return this.beforeRemoveLiquidity.selector;
    }

    /// @notice Records the position's new liquidity as a segment after a removal; returns a zero delta until Phase 5.
    /// @dev SPEC 7.2: a removal only appends a segment and never waits for settlement (D-07). Phase 5 prices young
    ///      exits and takes refunds through the returned delta (SPEC 8).
    /// @param sender The modifyLiquidity `sender`: the PositionManager or a direct caller.
    /// @param key The pool key.
    /// @param params The removal.
    /// @return The `afterRemoveLiquidity` selector.
    /// @return A zero delta: no refund is taken until Phase 5.
    function _afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta feesAccrued,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        BalanceDelta taken = BalanceDeltaLibrary.ZERO_DELTA;
        // A removal of zero (a fee collection) prices nothing; it still records an unchanged segment, which is a no-op.
        // The take is capped by the principal, the delta less the LP fees it carries: PositionManager rejects a removal
        // whose principal goes negative (`SlippageCheck.validateMinOut`), so a take from the fees would revert (D-07).
        if (params.liquidityDelta < 0) taken = _priceExit(sender, key, params, delta - feesAccrued);
        _recordLiquidity(sender, key, params);
        return (this.afterRemoveLiquidity.selector, taken);
    }

    /// @notice Runs the open before a swap, so every swap in the block is priced at the open's rate (R-03), and
    ///         charges the exact-input surcharge on a short side.
    /// @dev SPEC 3 and 6.1. For exact input on a side with `r > 0`: `fee = RateCurve.feeExactIn(A, r)`, taken from
    ///      the swapper through the specified delta, so the pool swaps `A - fee`; the hook settles its side of that
    ///      delta by minting `fee` of the input currency to itself as ERC-6909 claims. The fee is carried to
    ///      `afterSwap`, which books it. Exact output is charged in `afterSwap`.
    /// @param key The pool key.
    /// @param params The swap; `amountSpecified < 0` is exact input.
    /// @return The `beforeSwap` selector.
    /// @return `+fee` in the specified (input) currency for a charged exact-input swap, else zero.
    /// @return Zero: LOWTIDE never overrides the LP fee (SPEC 2.3 step 1).
    function _beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId poolId = _openBlock(key);
        if (params.amountSpecified >= 0) {
            return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }
        uint256 fee =
            RateCurve.feeExactIn(_feeBase(params.amountSpecified), _rateFor(poolId, params.zeroForOne));
        if (fee == 0) return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);

        _stashExactInFee(fee);
        // External call: the PoolManager mints claims to this hook and debits the hook's delta by `fee`, which the
        // `+fee` specified delta returned below credits back, so the hook ends the swap with no open delta (C-03).
        poolManager.mint(address(this), _inputCurrency(key, params.zeroForOne).toId(), fee);
        // fee < 2^127: its base is at most MAX_FEE_BASE = 2^128 - 1 and fee <= base * r / PIPS + 1, with
        // r <= maxRatePips <= 50,000 by SPEC 2.1, so fee < 2^124.
        // forge-lint: disable-next-line(unsafe-typecast)
        return (this.beforeSwap.selector, toBeforeSwapDelta(int128(int256(fee)), 0), 0);
    }

    /// @notice Charges the exact-output surcharge on a short side and books every swap's fee and net input.
    /// @dev SPEC 6.2 and 6.3. `N` is the net input the pool's swap took, from its `BalanceDelta`. For exact output
    ///      on a side with `r > 0`, `fee = RateCurve.feeExactOut(N, r)` is added to what the swapper owes through the
    ///      unspecified (input) delta, and minted to the hook as claims. For exact input, the fee comes from
    ///      `beforeSwap` through the transient slot. Either way `_recordSwap` books `S`, `V` and `Surcharged`.
    /// @param sender The swap's `sender` as the PoolManager reports it.
    /// @param key The pool key.
    /// @param params The swap.
    /// @param delta The pool's swap delta, swapper-side signs, before any hook delta.
    /// @return The `afterSwap` selector.
    /// @return `+fee` in the unspecified (input) currency for a charged exact-output swap, else zero.
    function _afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata
    ) internal override returns (bytes4, int128) {
        PoolId poolId = key.toId();
        uint256 netIn = _netInput(delta, params.zeroForOne);
        uint256 fee;
        int128 unspecified;
        if (params.amountSpecified < 0) {
            fee = _takeExactInFee();
        } else {
            fee = RateCurve.feeExactOut(netIn, _rateFor(poolId, params.zeroForOne));
            if (fee != 0) {
                // External call: as in `_beforeSwap`, the `+fee` unspecified delta returned below credits back the
                // hook's minted debit, so the hook ends the swap with no open delta (C-03).
                poolManager.mint(address(this), _inputCurrency(key, params.zeroForOne).toId(), fee);
                // netIn <= 2^127 (`_netInput`) and r <= 50,000 by SPEC 2.1, so fee <= netIn * r / PIPS + 1 < 2^123
                // and the cast is safe.
                // forge-lint: disable-next-line(unsafe-typecast)
                unspecified = int128(int256(fee));
            }
        }
        _recordSwap(poolId, params.zeroForOne ? Side.BID : Side.ASK, sender, netIn, fee);
        return (this.afterSwap.selector, unspecified);
    }

    /// @notice Measures and prices the pool's current block, once, at the block's first `before*` callback.
    /// @dev SPEC 3. The only code path that walks the tick book. Returns at once when this block is already open,
    ///      so every later callback in the block sees the stored open (R-03, R-07). Phase 2 runs steps 2 to 6; the
    ///      expiry, young pointer and ghost walk of step 4 arrive in Phase 5. The new block's `S` starts at what the
    ///      close carries forward.
    /// @param key The pool key.
    /// @return poolId The pool's id, so a caller that needs it does not hash the key again.
    function _openBlock(PoolKey calldata key) internal returns (PoolId poolId) {
        poolId = key.toId();
        if (_opens[poolId].blockNumber == block.number) return poolId;
        // Step 1: close the previous open block, carrying any surcharge it could not price.
        (uint128 carryBid, uint128 carryAsk) = _closeBlock(poolId);

        // A storage pointer reads only the slots the open uses (bounds, targets), never the curator's.
        PoolConfig storage cfg = _configs[poolId];
        // Step 2: the open price, tick and active liquidity, read through StateLibrary.
        (uint160 sqrtPriceX96, int24 tick,,) = poolManager.getSlot0(poolId);
        // Step 3: withheld depth at this block, read and never written back (SPEC 5.2).
        (uint256 wBid, uint256 wAsk) =
            WithheldLib.valueAt(_withheld[poolId], block.number, cfg.halfLifeBlocks);
        // Step 4: FULL while some lot may be young, else EARLY_STOP.
        bool full = block.number < _youngUntil[poolId];
        (uint160 eBid, uint160 eAsk) = BandEdges._bandEdges(sqrtPriceX96, cfg.bandBps);
        BandMeter.WalkParams memory params = BandMeter.WalkParams({
            sqrtPriceStartX96: sqrtPriceX96,
            tickStart: tick,
            liquidityStart: poolManager.getLiquidity(poolId),
            sqrtPriceTargetX96: eBid,
            depthTarget: full ? 0 : _earlyStopTarget(cfg.targetBid, cfg.thresholdBps, wBid),
            feePips: key.fee,
            tickSpacing: key.tickSpacing
        });
        // Step 5: price both sides.
        SidePrice memory bid = _rate(poolId, Side.BID, _measureBand(poolId, params), wBid, cfg.targetBid, cfg);
        params.sqrtPriceTargetX96 = eAsk;
        params.depthTarget = full ? 0 : _earlyStopTarget(cfg.targetAsk, cfg.thresholdBps, wAsk);
        SidePrice memory ask = _rate(poolId, Side.ASK, _measureBand(poolId, params), wAsk, cfg.targetAsk, cfg);
        // Step 6: store the open and, while the ring is active, the block's ring record.
        _storeOpen(poolId, sqrtPriceX96, bid, ask, full, carryBid, carryAsk);
    }

    /// @notice Writes the open of the current block, its ring record when the ring is active, and `Opened`.
    /// @dev SPEC 3 step 6. `block.number < 2^48` on every chain this hook targets (about 8.9 million years of
    ///      one-second blocks), so the `uint48` cast is safe.
    /// @param poolId The pool.
    /// @param sqrtPriceX96 Open price `p_b`, as sqrtPriceX96.
    /// @param bid The bid side's measurement and price.
    /// @param ask The ask side's measurement and price.
    /// @param ringActive Whether some lot may be young, so the block needs a ring record.
    /// @param carryBid Bid surcharge carried from the closed block, the new block's starting `S_bid`, in token0.
    /// @param carryAsk Ask surcharge carried from the closed block, the new block's starting `S_ask`, in token1.
    function _storeOpen(
        PoolId poolId,
        uint160 sqrtPriceX96,
        SidePrice memory bid,
        SidePrice memory ask,
        bool ringActive,
        uint128 carryBid,
        uint128 carryAsk
    ) internal {
        uint8 flags = bid.flags | (ask.flags << 1);
        // forge-lint: disable-next-line(unsafe-typecast)
        uint48 blockNumber = uint48(block.number);
        _opens[poolId] = OpenState({
            blockNumber: blockNumber,
            rateBid: bid.rate,
            rateAsk: ask.rate,
            flags: flags,
            sqrtPriceX96: sqrtPriceX96,
            depthBid: bid.depth,
            depthAsk: ask.depth,
            pricedBid: bid.priced,
            pricedAsk: ask.priced,
            surchargeBid: carryBid,
            surchargeAsk: carryAsk,
            forfeitedBid: 0,
            forfeitedAsk: 0
        });
        if (ringActive) {
            // The ring index of block b is b % RING_SIZE (SPEC 3 step 6); nothing here is randomness.
            // forge-lint: disable-next-line(weak-prng)
            _ring[poolId][block.number % RING_SIZE] = BlockRecord({
                blockNumber: blockNumber,
                sqrtPriceX96: sqrtPriceX96,
                entryIndex: NO_ENTRY,
                flags: flags,
                pricedBid: bid.priced,
                pricedAsk: ask.priced,
                volumeBid: 0,
                volumeAsk: 0,
                youngBid: 0,
                youngAsk: 0
            });
        }
        // The only external calls before this event are view extsload reads of the PoolManager, which cannot
        // reenter.
        // forge-lint: disable-next-line(reentrancy-events)
        emit Opened(
            poolId,
            block.number,
            sqrtPriceX96,
            bid.depth,
            ask.depth,
            bid.priced,
            ask.priced,
            bid.rate,
            ask.rate
        );
    }

    /// @notice Walks one side of the band from the open price to its edge through the live tick book.
    /// @dev SPEC 4. `params.depthTarget` is 0 for a `FULL` walk and the `_earlyStopTarget` otherwise. Bounded by
    ///      `MAX_WALK_STEPS` steps (SPEC 2.3, M-03).
    /// @param poolId The pool.
    /// @param params Start state, band edge and early-stop depth.
    /// @return m The walk record.
    function _measureBand(PoolId poolId, BandMeter.WalkParams memory params)
        internal
        view
        returns (BandMeter.Walk memory m)
    {
        m = BandMeter.walk(poolManager, poolId, params);
    }

    /// @notice Prices one side from its walk: priced depth `P = D + W` and the SPEC 5.3 rate, or zero when the
    ///         walk must be declined.
    /// @dev SPEC 4.3 and 5.3. Decline, never guess (M-08): an `anchorMismatch`, `exhausted` or `capped` walk
    ///      prices at zero, stores zero `D` and `P`, carries neither flag and emits `MeasurementDeclined`.
    ///      A walk that reached the edge is exact; one that stopped at the early-stop target proves the rate is zero
    ///      (M-07), and its depth is a lower bound. `D` fits `uint128` because the replayed input is at most
    ///      `2^128 - 1`; `P` is stored saturated at `2^128 - 1`, which never changes a rate because every target
    ///      is below `2^128`.
    /// @param poolId The pool.
    /// @param side The side being priced.
    /// @param m The side's walk.
    /// @param w The side's withheld depth at this block, in the side's input currency.
    /// @param target The side's target `T`, in the same currency.
    /// @param cfg The pool's config.
    /// @return s The side's depth, priced depth, rate and flags, with the flags in the bid positions.
    function _rate(
        PoolId poolId,
        Side side,
        BandMeter.Walk memory m,
        uint256 w,
        uint128 target,
        PoolConfig storage cfg
    ) internal returns (SidePrice memory s) {
        (bool declined, DeclineReason reason) = BandMeter.declineReason(m);
        if (declined) {
            // Decline, never guess (SPEC 4.3): D, P and the rate stay zero with neither flag; nothing from the
            // partial walk is stored. The walk's only external calls are view extsload reads of the PoolManager,
            // which cannot reenter.
            // forge-lint: disable-next-line(reentrancy-events)
            emit MeasurementDeclined(poolId, side, reason);
            return s;
        }
        if (m.reachedPrice) s.flags = FLAG_EXACT_BID;
        else if (m.proven) s.flags = FLAG_PROVEN_BID;
        // A walk that neither reached the edge nor cleared its target ended for one of the declined reasons above,
        // so no other walk reaches this line; if one ever did, it keeps no flag and prices at zero.
        else return s;
        // The meter's depth is a sum of step inputs bounded by its 2^128 - 1 replayed input.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.depth = uint128(m.depth);
        uint256 priced = m.depth + w;
        // Saturated (SPEC 3 step 6): no rate depends on P above its target, and every target is below 2^128.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.priced = uint128(priced > type(uint128).max ? type(uint128).max : priced);
        s.rate = RateCurve.rate(priced, target, cfg.thresholdBps, cfg.maxRatePips);
    }

    /// @notice The depth at which an early-stop walk may end: the least zero-rate priced depth less `W`, at least 1.
    /// @dev SPEC 3 step 4 and SPEC 13, "Early-stop depth target". A walk whose depth reaches it proves `D + W` is
    ///      at or above the threshold, so the rate is zero (M-07). Never 0, because `BandMeter.walk` reads 0 as a
    ///      full walk; when `W` alone clears the threshold the rate is zero whatever the walk finds.
    /// @param target The side's target `T`, in the side's input currency.
    /// @param thresholdBps The pool's threshold, in basis points.
    /// @param w The side's withheld depth at this block, in the same currency.
    /// @return The early-stop depth, in the same currency.
    function _earlyStopTarget(uint128 target, uint16 thresholdBps, uint256 w)
        internal
        pure
        returns (uint256)
    {
        uint256 zero = RateCurve.zeroRateDepth(target, thresholdBps);
        return zero > w ? zero - w : 1;
    }

    /// @notice Books one swap: `S_s += fee`, `V_s += N` while the ring is active, and `Surcharged` when charged.
    /// @dev SPEC 6.3 and C-03. `V` lives in the ring record only, where exit pricing reads it; the ring is active for
    ///      this block exactly when its ring slot holds this block's record. Both sums saturate at `2^128 - 1`
    ///      instead of reverting, so bookkeeping can never block a swap (C-05).
    /// @param poolId The pool.
    /// @param side The side the swap consumed.
    /// @param sender The swap's `sender`.
    /// @param netIn Net input `N` the pool took, in the side's input currency.
    /// @param fee Surcharge charged, in the same currency; zero when uncharged.
    function _recordSwap(PoolId poolId, Side side, address sender, uint256 netIn, uint256 fee) internal {
        if (fee != 0) {
            OpenState storage open = _opens[poolId];
            if (side == Side.BID) open.surchargeBid = _saturatingAdd(open.surchargeBid, fee);
            else open.surchargeAsk = _saturatingAdd(open.surchargeAsk, fee);
        }
        // The ring index of block b is b % RING_SIZE (SPEC 3 step 6); nothing here is randomness.
        // forge-lint: disable-next-line(weak-prng)
        BlockRecord storage rec = _ring[poolId][block.number % RING_SIZE];
        if (rec.blockNumber == block.number) {
            if (side == Side.BID) rec.volumeBid = _saturatingAdd(rec.volumeBid, netIn);
            else rec.volumeAsk = _saturatingAdd(rec.volumeAsk, netIn);
        }
        // The swap's only external calls before this event are the PoolManager's mint and view reads, neither of
        // which calls back into this hook.
        // forge-lint: disable-next-line(reentrancy-events)
        if (fee != 0) emit Surcharged(poolId, side, sender, netIn, fee);
    }

    /// @notice The rate stored at this block's open for the side a swap consumes.
    /// @dev SPEC 5.3: `r_bid` applies only to `zeroForOne` swaps, `r_ask` only to `oneForZero` swaps (C-01). Called
    ///      after `_openBlock`, so the stored open is this block's.
    /// @param poolId The pool.
    /// @param zeroForOne The swap's direction.
    /// @return The side's rate, in pips.
    function _rateFor(PoolId poolId, bool zeroForOne) internal view returns (uint24) {
        OpenState storage open = _opens[poolId];
        return zeroForOne ? open.rateBid : open.rateAsk;
    }

    /// @notice The input currency of a swap: `currency0` for the bid side, `currency1` for the ask side.
    /// @param key The pool key.
    /// @param zeroForOne The swap's direction.
    /// @return The currency the swapper pays.
    function _inputCurrency(PoolKey calldata key, bool zeroForOne) internal pure returns (Currency) {
        return zeroForOne ? key.currency0 : key.currency1;
    }

    /// @notice The base of the exact-input fee: `A = min(-amountSpecified, 2^128 - 1)` (SPEC 6.1).
    /// @param amountSpecified The swap's specified amount; negative for exact input.
    /// @return Gross input `A`, in the input currency, at most `2^128 - 1`.
    function _feeBase(int256 amountSpecified) internal pure returns (uint256) {
        // amountSpecified < 0, so -(amountSpecified + 1) is in [0, 2^255 - 1] and never overflows; adding 1 back in
        // uint256 gives |amountSpecified| exactly.
        uint256 grossIn = uint256(-(amountSpecified + 1)) + 1;
        return grossIn > MAX_FEE_BASE ? MAX_FEE_BASE : grossIn;
    }

    /// @notice The net input the pool's swap took, from its delta: the input side's amount, negated.
    /// @dev The delta has swapper-side signs, so the input amount is negative or zero. `int128` magnitudes are at
    ///      most `2^127`, so the negation is done in `int256`.
    /// @param delta The pool's swap delta.
    /// @param zeroForOne The swap's direction.
    /// @return Net input `N`, in the input currency.
    function _netInput(BalanceDelta delta, bool zeroForOne) internal pure returns (uint256) {
        int128 input = zeroForOne ? delta.amount0() : delta.amount1();
        // A cast of a non-positive int128, negated in int256, is in [0, 2^127], so it fits uint256.
        // forge-lint: disable-next-line(unsafe-typecast)
        return input < 0 ? uint256(-int256(input)) : 0;
    }

    /// @notice `min(a + b, 2^128 - 1)` as a `uint128`.
    /// @param a A stored sum, at most `2^128 - 1`.
    /// @param b An amount below `2^128`.
    /// @return The saturated sum.
    function _saturatingAdd(uint128 a, uint256 b) internal pure returns (uint128) {
        uint256 sum = uint256(a) + b;
        // Capped at 2^128 - 1 first, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(sum > type(uint128).max ? type(uint128).max : sum);
    }

    /// @notice Holds the exact-input fee in transient storage until `afterSwap`.
    /// @dev Assembly: one `tstore` to `EXACT_IN_FEE_SLOT` (Cancun, EIP-1153); the slot resets at the end of the
    ///      transaction and `_takeExactInFee` clears it earlier.
    /// @param fee The exact-input fee, in the input currency.
    function _stashExactInFee(uint256 fee) private {
        assembly ("memory-safe") {
            tstore(EXACT_IN_FEE_SLOT, fee)
        }
    }

    /// @notice Reads and clears the exact-input fee stashed by `beforeSwap`; zero when none was charged.
    /// @dev Assembly: `tload` on `EXACT_IN_FEE_SLOT`, then `tstore(slot, 0)` when it held a fee, so the next swap in the
    ///      transaction starts from zero (`test_C03_transientFeeClearedBetweenSwaps`); a zero slot needs no clear.
    /// @return fee The exact-input fee, in the input currency.
    function _takeExactInFee() private returns (uint256 fee) {
        assembly ("memory-safe") {
            fee := tload(EXACT_IN_FEE_SLOT)
            if fee { tstore(EXACT_IN_FEE_SLOT, 0) }
        }
    }

    /// @notice Closes the previous open block: turns each priced side's surcharge into an entry rate, or carries it.
    /// @dev SPEC 3 step 1. For a side with `S > 0`: when its depth is exact and exceeds the forfeited depth `X`,
    ///      `w = floor(S * 2^96 / (D - X))` (`EntryLog.entryRate`); otherwise `S` carries into the new block. A block
    ///      with no surcharge closes to nothing, so the library call is skipped. A `w` that floors to zero leaves `S` as
    ///      dust (SPEC 7.5). When either `w` is nonzero the entry is appended, `EntryAppended` emitted, and its index
    ///      written into the block's ring record when one exists. Entry counts stay below `2^40`, the width of
    ///      `BlockRecord.entryIndex`, on any realistic chain.
    /// @param poolId The pool.
    /// @return carryBid Bid surcharge carried into the new block, in token0.
    /// @return carryAsk Ask surcharge carried into the new block, in token1.
    function _closeBlock(PoolId poolId) internal returns (uint128 carryBid, uint128 carryAsk) {
        OpenState storage prev = _opens[poolId];
        if (prev.surchargeBid == 0 && prev.surchargeAsk == 0) return (0, 0);
        (carryBid, carryAsk) = EntryLog.close(poolId, prev, _entries[poolId], _ring[poolId]);
    }

    /// @notice Records a position on its first add and its new liquidity as a segment after every change.
    /// @dev SPEC 7.2. Liquidity is read from the PoolManager, never computed here. A change in the block of the last
    ///      segment overwrites it; an unchanged liquidity (a fee collection) appends nothing. A new position's cursor
    ///      starts at the current entry count: every earlier entry closed a block before it existed.
    /// @param sender The modifyLiquidity `sender`.
    /// @param key The pool key.
    /// @param params The liquidity change.
    /// @return poolId The pool's id.
    function _recordLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata params)
        internal
        returns (PoolId poolId)
    {
        poolId = key.toId();
        bytes32 positionKey =
            V4Position.calculatePositionKey(sender, params.tickLower, params.tickUpper, params.salt);
        bytes32 id = _ledgerId(poolId, positionKey);
        PositionMeta storage meta = _positions[id];
        if (meta.sender == address(0)) {
            (meta.tickLower, meta.tickUpper, meta.sender, meta.salt) =
            (params.tickLower, params.tickUpper, sender, params.salt);
            // One entry per block at most, so the count is below 2^48 < 2^64.
            // forge-lint: disable-next-line(unsafe-typecast)
            _cursors[id].nextEntry = uint64(_entries[poolId].length);
        }
        PositionLedger.recordSegment(_segments[id], poolManager.getPositionLiquidity(poolId, positionKey));
    }

    /// @notice Credits a position with its earnings from up to `maxEntries` entries past its cursor.
    /// @dev SPEC 7.3 through `PositionLedger.settle`. Unknown positions settle to nothing. `owed` saturates at
    ///      `2^128 - 1` rather than reverting.
    /// @param poolId The pool.
    /// @param positionKey The v4 position key.
    /// @param maxEntries Most entries to process.
    /// @return earned0 Credited, in token0.
    /// @return earned1 Credited, in token1.
    function _settle(PoolId poolId, bytes32 positionKey, uint256 maxEntries)
        internal
        returns (uint256 earned0, uint256 earned1)
    {
        bytes32 id = _ledgerId(poolId, positionKey);
        PositionMeta storage meta = _positions[id];
        if (meta.sender == address(0) || maxEntries == 0) return (0, 0);
        LedgerCursor storage cursor = _cursors[id];
        // Nothing to settle: skip the config read and the library call.
        if (cursor.nextEntry >= _entries[poolId].length) return (0, 0);
        PositionLedger.Page memory page = PositionLedger.settle(
            _entries[poolId],
            _segments[id],
            cursor,
            _owed[id],
            _receipts[id],
            maxEntries,
            meta.tickLower,
            meta.tickUpper,
            _configs[poolId].bandBps
        );
        if (page.toIndex == page.fromIndex) return (0, 0);
        (earned0, earned1) = (page.earned0, page.earned1);
        emit Settled(poolId, positionKey, page.fromIndex, page.toIndex, earned0, earned1);
    }

    /// @notice Who may claim a position: its PositionManager NFT owner, or its sender for any other position.
    /// @dev SPEC 7.4, S-03. `hookData` never enters it. A burned NFT makes `ownerOf` revert (SPEC 14.5).
    /// @param meta The position's record.
    /// @return The owner.
    function _ownerOf(PositionMeta storage meta) internal view returns (address) {
        address sender = meta.sender;
        if (sender != positionManager) return sender;
        return IERC721(positionManager).ownerOf(uint256(meta.salt));
    }

    /// @notice Burns `amount` of the hook's claims in `currency` and takes the tokens to `to`, inside an unlock.
    /// @param currency The currency.
    /// @param to The recipient.
    /// @param amount The amount, in that currency.
    function _payOut(Currency currency, address to, uint256 amount) internal {
        // External calls into the PoolManager only: burn credits the hook's delta by `amount`, take debits it.
        poolManager.burn(address(this), currency.toId(), amount);
        poolManager.take(currency, to, amount);
    }

    /// @notice Records an add: a new lot, or more liquidity in this block's lot, and the receipt fields it moves.
    /// @dev SPEC 8.1 and 9 through `PositionLedger.recordAdd`.
    /// @param poolId The pool.
    /// @param sender The modifyLiquidity `sender`.
    /// @param params The add; `liquidityDelta > 0`.
    function _recordAdd(PoolId poolId, address sender, ModifyLiquidityParams calldata params) internal {
        bytes32 id = _ledgerId(
            poolId, V4Position.calculatePositionKey(sender, params.tickLower, params.tickUpper, params.salt)
        );
        OpenState storage open = _opens[poolId];
        // The PoolManager calls afterAddLiquidity only for liquidityDelta > 0, and a v4 liquidity delta fits int128.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 added = uint128(uint256(params.liquidityDelta));
        PositionLedger.recordAdd(
            _lots[id],
            _receipts[id],
            added,
            open.rateBid,
            open.rateAsk,
            params.tickLower,
            params.tickUpper,
            open.sqrtPriceX96,
            _configs[poolId].bandBps
        );
    }

    /// @notice Prices a removal through `ExitPricing.priceExit` and returns what it takes from the withdrawal.
    /// @dev SPEC 8.1, 8.2, 8.5: young lots first; the young part forfeits what it earned (an already-claimed forfeit
    ///      taken from the withdrawal), the aged part credits `W`. The taken amounts are already minted to the hook, so
    ///      returning them as the hook's delta leaves the hook with no open delta.
    /// @param sender The modifyLiquidity `sender`.
    /// @param key The pool key.
    /// @param params The removal; `liquidityDelta < 0`.
    /// @param principal What the removal withdraws per currency, LP fees excluded: the most it can take.
    /// @return taken The hook's delta: amounts taken from the withdrawal.
    function _priceExit(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta principal
    ) internal returns (BalanceDelta taken) {
        PoolId poolId = key.toId();
        bytes32 positionKey =
            V4Position.calculatePositionKey(sender, params.tickLower, params.tickUpper, params.salt);
        bytes32 id = _ledgerId(poolId, positionKey);
        PoolConfig storage cfg = _configs[poolId];
        // A v4 liquidity delta fits int128, so its negation fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 removed = uint128(uint256(-params.liquidityDelta));
        ExitPricing.ExitArgs memory a = ExitPricing.ExitArgs({
            manager: poolManager,
            poolId: poolId,
            positionKey: positionKey,
            currency0: key.currency0,
            currency1: key.currency1,
            tickLower: params.tickLower,
            tickUpper: params.tickUpper,
            removed: removed,
            withdrawn0: principal.amount0(),
            withdrawn1: principal.amount1(),
            bandBps: cfg.bandBps,
            minStay: cfg.minStayBlocks,
            halfLife: cfg.halfLifeBlocks
        });
        (uint256 take0, uint256 take1) = ExitPricing.priceExit(
            a,
            _lots[id],
            _receipts[id],
            _owed[id],
            _cursors[id],
            _segments[id],
            _entries[poolId],
            _ring[poolId],
            _opens[poolId],
            _withheld[poolId]
        );
        // Each take is at most the withdrawn amount in its currency, a positive int128, so the casts are safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        taken = toBalanceDelta(int128(int256(take0)), int128(int256(take1)));
    }

    /// @notice The key of a position in the hook's ledger: its pool and its v4 position key (SPEC 7.3).
    /// @dev v4 position keys are unique only within a pool, so the pool id is part of the ledger key.
    /// @param poolId The v4 pool id.
    /// @param positionKey The v4 position key.
    /// @return The ledger key.
    function _ledgerId(PoolId poolId, bytes32 positionKey) internal pure returns (bytes32) {
        return keccak256(abi.encode(poolId, positionKey));
    }

    /// @notice Rejects a config with any field outside its SPEC 2.1 bounds, naming the first in table order.
    /// @dev SPEC 2.3 step 2. `thresholdBps` has no lower bound to check: zero is allowed and it is unsigned.
    /// @param cfg The config passed to `createPool`.
    function _validateConfig(PoolConfig calldata cfg) internal pure {
        if (cfg.bandBps < MIN_BAND_BPS || cfg.bandBps > MAX_BAND_BPS) {
            revert ConfigOutOfBounds(ConfigField.BAND_BPS);
        }
        if (cfg.thresholdBps > MAX_THRESHOLD_BPS) revert ConfigOutOfBounds(ConfigField.THRESHOLD_BPS);
        if (cfg.maxRatePips < MIN_MAX_RATE_PIPS || cfg.maxRatePips > MAX_MAX_RATE_PIPS) {
            revert ConfigOutOfBounds(ConfigField.MAX_RATE_PIPS);
        }
        if (cfg.halfLifeBlocks < MIN_HALF_LIFE_BLOCKS || cfg.halfLifeBlocks > MAX_HALF_LIFE_BLOCKS) {
            revert ConfigOutOfBounds(ConfigField.HALF_LIFE_BLOCKS);
        }
        if (cfg.minStayBlocks < MIN_MIN_STAY_BLOCKS || cfg.minStayBlocks > MAX_MIN_STAY_BLOCKS) {
            revert ConfigOutOfBounds(ConfigField.MIN_STAY_BLOCKS);
        }
        if (cfg.targetBid == 0) revert ConfigOutOfBounds(ConfigField.TARGET_BID);
        if (cfg.targetAsk == 0) revert ConfigOutOfBounds(ConfigField.TARGET_ASK);
    }

    /// @notice Rejects a tick spacing v4 would refuse, then one at which a full walk of the band may not fit.
    /// @dev SPEC 2.3 step 3. The spacing check comes first and reuses v4-core's own errors, so `stepBound`
    ///      never divides by zero or by a negative spacing. With it, the meter's capped branch is unreachable on
    ///      every registered pool (property M-03).
    /// @param tickSpacing The key's tick spacing, in ticks.
    /// @param bandBps The band half-width, in basis points, already within SPEC 2.1 bounds.
    function _validateSpacing(int24 tickSpacing, uint16 bandBps) internal pure {
        if (tickSpacing < TickMath.MIN_TICK_SPACING) revert IPoolManager.TickSpacingTooSmall(tickSpacing);
        if (tickSpacing > TickMath.MAX_TICK_SPACING) revert IPoolManager.TickSpacingTooLarge(tickSpacing);
        uint256 steps = BandEdges.stepBound(bandBps, tickSpacing);
        if (steps > MAX_WALK_STEPS) revert BandTooWideForSpacing(steps, MAX_WALK_STEPS);
    }
}
