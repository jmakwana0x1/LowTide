# Architecture

This file maps `docs/SPEC.md` onto code. The spec says what must be true; this file says where it lives.

## 1. Repository layout

```
src/
  LowtideHook.sol                 Hook entrypoints, permissions, registration, claims (SPEC 2, 3, 6, 7.4, 11)
  interfaces/
    ILowtide.sol                  External API: createPool, settle, claim, views, events, errors
    IDepthReceipt.sol             Receipt, owner and settlement reads for consumers (SPEC 9)
  libraries/
    BandMeter.sol                 Ported KEEL DepthLib walk + contributionAt, reading StateLibrary (SPEC 4)
    BandEdges.sol                 _bandEdges, stepBound (ported), sqrt constants (SPEC 1, 2.3)
    RateCurve.sol                 Rate, fee exact-in and exact-out, dust waiver (SPEC 5.3, 6)
    Withheld.sol                  W accrual and exponential half-life decay (SPEC 5.1, 5.2)
    BlockOpen.sol                 The open: close, measure, price, store (SPEC 3)
    EntryLog.sol                  Entry append and read, block close (SPEC 3 step 1, SPEC 7)
    GhostBook.sol                 Ghost book of unexpired lots: youngNet, pointer, expiry queue, Yhat walk (SPEC 8.1, 8.3)
    PositionLedger.sol            Segments, lots on add, settlement, receipts (SPEC 7, 8.1, 9)
    ExitPricing.sol               Lot draw, forfeits, refunds and conversion, forfeited depth, withheld accrual (SPEC 8)
  types/
    LowtideTypes.sol              Side, PoolConfig, OpenState, BlockRecord, Entry, Segment, Lot, Receipt
  periphery/
    ReceiptGatedIncentives.sol    Reference consumer (SPEC 10)
script/
  Deploy.s.sol                    Mine flags with HookMiner, deploy through the CREATE2 deployer
  CreatePool.s.sol                Register and initialize the demo pool
  Demo.s.sol                      The six demo steps, one broadcast block each, printing tx hashes
reference/
  depth_reference.py              Ported KEEL reference walk (exact integers, no shared code)
  lowtide_reference.py            Entry list, earnings, forfeits, refunds, receipts (exact rationals)
  ffi_*.py                        vm.ffi entrypoints (ABI in, ABI out)
  spec_examples.py                Appendix B numbers
  prior_art_scan.py               Directory scan for PRIOR_ART.md
  backtest/                       Corpus replay for the Impact section (two routing bounds)
test/
  unit/        fuzz/        invariant/        recon/        symbolic/
  diff/        fork/        gas/              utils/
docs/          Spec, properties, phases, testing, decisions, threat model, prior art
```

## 2. Contract boundaries

`LowtideHook` is the only contract that holds funds or state. Libraries are `internal` except whole operations that are linked and reached by `delegatecall` against the hook's storage to keep its runtime code under EIP-170 (ADR-016): `BandMeter.walk`, `BlockOpen.open`, `EntryLog.close`, `ExitPricing.priceExit`, `GhostBook.expire` and `advancePointer`, and `PositionLedger.settle`, `previewReceipt`, `recordAdd` and `recordSegment`. They hold nothing. `ReceiptGatedIncentives` is a separate contract that only reads `IDepthReceipt` (`receiptOf`, `ownerOf`, `isSettled`) and holds the sponsor's budget; it pays by its own state before any transfer, and never calls the hook except to read.

Dependencies, pinned by commit in `foundry.lock`: `Uniswap/v4-core`, `Uniswap/v4-periphery` (`HookMiner`), `OpenZeppelin/uniswap-hooks` v1.1.1 (`BaseHook`, `SafeCallback`), `Vectorized/solady` (`FixedPointMathLib.sqrt` for `stepBound`), `foundry-rs/forge-std`, `a16z/halmos-cheatcodes`, `Recon-Fuzz/chimera`.

## 3. Storage

Per pool, keyed by `PoolId`:

| Item | Shape | Written | Read |
|---|---|---|---|
| `config` | `PoolConfig` (3 slots) | `createPool` | every open |
| `open` | `OpenState` (6 slots; `flags` gains `FLAG_RAISED_*` and `X` grows when a young exit raises the block's rate, SPEC 5.3) | open, swaps, young exits | swaps, LP callbacks |
| `withheld` | `{uint128 bid, uint128 ask, uint64 lastBlock}` | aged removals and young exits add to it, adds consume it (SPEC 5.1, 5.2: the open never writes it back) | open |
| `ring[256]` | `BlockRecord` (5 slots: `uint48` block, safe for about 8.9 million years of 1-second blocks, `uint160` `p_b`, `uint40` entry index and `uint8` flags; then `P`, `V`, `Yhat` and `F` as `uint128` pairs per side) | open and swaps while young lots exist | exit pricing |
| `ghost.youngNet[tick]` | `int128` ghost book of unexpired lots (SPEC 8.1) | adds, removals, expiries | open (pointer move and ghost walk) |
| `ghost` header | one slot: `int24 pointerTick` (the tick the pointer reached), `uint40 head`, `uint40 tail`, `uint128 active` (unexpired liquidity active at `pointerTick`) | open, adds, removals, expiries, `advancePointer` | open |
| `ghost.queue[index]` | FIFO of `LotRef{ledgerId, lotIndex, tickLower, tickUpper, addBlock}` (2 slots each) at `[head, tail)` | adds, open, `expire` | open, `expire` |
| `youngUntil` | `uint64` | adds | open |
| `entries[]` | `Entry` (3 slots each) | close of a surcharged block | settlement, forfeits |
| `EXACT_IN_FEE_SLOT` | one transient slot (EIP-1153) | `beforeSwap` of a charged exact-input swap | `afterSwap` of the same swap, which clears it |

Per position, keyed by the v4 position key `keccak256(sender, tickLower, tickUpper, salt)`:

| Item | Shape | Written | Read |
|---|---|---|---|
| `meta` | pool id, ticks, sender, salt | first add | claims, views |
| `cursor` | `uint64` next entry index | settlement | settlement |
| `owed` | `uint128 owed0, uint128 owed1` | settlement, forfeits, claims | claims |
| `segments[]` | `Segment` (1 slot each) | every change | settlement, forfeits |
| `lots` | `LotBook{Lot[] lots, firstLive}` (2 slots per lot, the second holding the withheld depth its adds consumed, plus 1; lots below `firstLive` are expired) | adds, removals, expiries | removals, expiries |
| `receipt` | `Receipt` (7 slots) | callbacks, settlement | views, consumers |

## 4. Call flows

### 4.1 First call of a block

The first hook callback in a block closes the previous block, measures the band, and prices the new block. Nothing else in the hook walks the tick book.

```mermaid
sequenceDiagram
    participant U as Caller (swap, add or remove)
    participant PM as PoolManager
    participant H as LowtideHook
    U->>PM: swap / modifyLiquidity
    PM->>H: before* callback
    H->>H: _closeBlock(q): w = S / D, append Entry if surcharged
    H->>PM: extsload slot0, bitmap words, tick liquidity
    H->>H: _measureBand: walk bid and ask (FULL if ring active, else EARLY_STOP)
    H->>H: decay W, _rate(bid), _rate(ask), store OpenState (+ ring record)
    H-->>PM: continue
```

### 4.2 Surcharged swap

Exact input charges in `beforeSwap` by returning a specified delta; exact output charges in `afterSwap` by returning an unspecified delta. Either way the hook mints the fee to itself as ERC-6909 claims inside the swapper's unlock.

```mermaid
sequenceDiagram
    participant S as Swapper
    participant PM as PoolManager
    participant H as LowtideHook
    S->>PM: swap(zeroForOne, amountSpecified)
    PM->>H: beforeSwap
    alt exact input and side short
        H->>PM: mint(hook, inputCurrency, fee)
        H-->>PM: BeforeSwapDelta(+fee, 0)
    end
    PM->>PM: swap(A - fee or exact output)
    PM->>H: afterSwap(delta)
    alt exact output and side short
        H->>PM: mint(hook, inputCurrency, fee)
        H-->>PM: int128(+fee)
    end
    H->>H: S += fee, V += net input (ring active)
```

### 4.3 Removal

A removal settles nothing it does not have to. It matches young lots first, prices them, and credits aged liquidity back to `W`. A young part forfeits what it earned: the settled part from `owed`, the already-claimed rest taken from the withdrawn principal (never the LP fees, which PositionManager would reject), and the unsettled part by reducing its segments. A young part present at the block's open also adds its contribution to the forfeited depth `X`, so the block's entry divides `S` by `D - X` (SPEC 8.2).

```mermaid
flowchart TD
    A["afterRemoveLiquidity"] --> B{"zero delta?"}
    B -- yes --> Z["fee collection only: return zero delta"]
    B -- no --> C["match lots youngest first"]
    C --> D["young part x"]
    C --> E["aged part y"]
    D --> F["forfeit: entries in lot lifetime, exact; claimed part taken from principal"]
    D --> G["refund: ring records, counterfactual rate"]
    F --> H["S_side += F, reduce segments, X_side += c(x)"]
    G --> I["cap by withdrawn amount, mint, S_side += R"]
    E --> J["W += c(y) at open price"]
    E --> K{"rate > 0?"}
    K -- yes --> L["receipt.withdrawnInShortfall += c(y)"]
    H --> M["append Segment, update receipt, return refund delta"]
    I --> M
    J --> M
    L --> M
```

### 4.4 Settlement and claim

`settle` walks entries from the cursor, resolving each entry's liquidity from segments. `claim` settles, unlocks the PoolManager, burns the hook's claims and takes the tokens to the owner.

## 5. Gas model

| Path | Cost driver | Budget to validate in Phase 2 and 3 |
|---|---|---|
| First call of a block, healthy pool | early-stop walk: a few steps per side | publish actual |
| First call of a block, short side | full walk of the short side, at most 32 steps | publish actual |
| Later swap, no surcharge | 1 to 2 warm reads | publish actual |
| Surcharged swap | fee math, ERC-6909 mint, two counters | publish actual |
| Aged removal | lot match, two closed forms, segment | publish actual |
| First call of a block with young lots | the ghost walk (one extra read per step) plus young-pointer crossings, at most `POINTER_WORDS_PER_OPEN` bitmap words, plus up to `EXPIRY_PER_OPEN` expiries; published with young lots, with crossings, and capped | publish actual |
| `advancePointer(poolId, words)` | one bitmap read per word plus one `youngNet` read per initialized tick crossed | publish actual |
| Young removal | up to `k` = 128 ring records and their entries, plus the ghost-book update; published at `k` and at a short stay | publish actual |
| `expire(poolId, n)` | per lot: two `youngNet` writes and a queue pop | publish actual |
| Settlement | per entry: 3 reads, 2 closed forms | publish actual |

Every row is a `vm.startSnapshotGas` test in `test/gas/`, and `forge snapshot --check` gates regressions in CI. The README table is generated from `snapshots/` by `make report`; numbers are never typed by hand.

## 6. Reuse from KEEL

| KEEL file (commit `c9a5533`) | LOWTIDE file | Change |
|---|---|---|
| `src/libraries/DepthLib.sol` (`walk`, `contributionAt`) | `src/libraries/BandMeter.sol` | Internal StateLibrary reads replace `ITickSource`; segments removed (the bound makes them unnecessary). |
| `src/libraries/MandateLib.sol` (`stepBound`) | `src/libraries/BandEdges.sol` | Unchanged. |
| `sim/depth_reference.py`, `sim/ffi_walk.py`, `sim/ffi_contribution.py` | `reference/` | Renamed; band edges taken from `_bandEdges`. |
| `test/differential/MeterVsPool.t.sol`, `MeterVsPython.t.sol`, `Contribution.t.sol` | `test/diff/` | Retargeted to `BandMeter`. |
| `test/harness/BookTickSource.sol` | `test/utils/` | Used only to generate books for the Python differential. |
| `sim/mutate_solidity.py` | `reference/tools/` | Backup mutator if `forge test --mutate` misbehaves. |
