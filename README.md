# LOWTIDE



A Uniswap v4 hook for the UHI11 Hookathon. Theme: Active Management and Curated Liquidity.

LOWTIDE makes executable depth the unit of both price and pay. At the first hook call of each block it measures exactly how much input moves the price to 2% above and 2% below the block-open price. When one side's depth is short of a curator's target, swaps that consume that side pay a surcharge. Each block's surcharge goes to the liquidity present at that block's open, pro rata to its exact contribution to that depth. Liquidity that leaves young pays back the discount it created, and every position keeps a receipt that other contracts can read.

**Status:** in development, phase P6 (hardening) of P0 to P8. Gas, test counts, mutation score and coverage appear in this file only once `make report` generates them (P8). Until then this README describes the mechanism and how to check it. It makes no measured claims.

## Contents

- [Why](#why)
- [The mechanism in one picture](#the-mechanism-in-one-picture)
- [How it works](#how-it-works)
- [Where to look in the code](#where-to-look-in-the-code)
- [How it is tested](#how-it-is-tested)
- [Verify it yourself](#verify-it-yourself)
- [Hook permissions](#hook-permissions)
- [Security and known limitations](#security-and-known-limitations)
- [Gas, test counts and the Claims Ledger](#gas-test-counts-and-the-claims-ledger)
- [Documents](#documents)
- [How this was built](#how-this-was-built)

## Why

<!-- Jay writes: five plain sentences on the problem (thin books, mercenary liquidity, spoofed depth) and who it is for. -->

## The mechanism in one picture

```mermaid
flowchart LR
    A[First hook call of block b] --> B["BlockOpen.open: close the last open block into an entry"]
    B --> C["_measureBand: exact depth D within 2% on each side"]
    C --> D["_rate: priced depth P = D + W against target T"]
    D --> E{Side short?}
    E -- no --> F[Swaps pay nothing extra]
    E -- yes --> G[Swaps on the short side pay the surcharge]
    G --> H["ERC-6909 claims held by the hook"]
    H --> I["Entry for block b: w = S / (D - X), floored"]
    I --> J["settle: each position earns c times w"]
    J --> K["claim: owner takes tokens"]
    L[Young exit, younger than k blocks] --> M["_priceExit: forfeit earnings, refund the discount"]
    M --> H
```

The diagram, in words: the first call of every block (a swap or a liquidity change) runs the open. The open closes the last open block into an entry, measures exact depth within the 2% band on both sides, and sets each side's rate for the block. Priced depth is measured depth `D` plus withheld depth `W`, which decays. When a side is short of its target, swaps that consume it pay a surcharge. The hook holds the surcharge as ERC-6909 claims. When the block closes, its entry records the surcharge per unit of depth, `w = S / (D - X)`, where `X` is depth that exited young in that block. Each position then earns in proportion to the depth it contributed at that block's open, and its owner claims it. A position that leaves within `k` blocks gives up what it earned and refunds the discount its depth gave swappers. Both amounts return to the pot.

## How it works

Each part names the functions a reviewer can read and the SPEC section that defines it.

### 1. Measurement: `_openBlock` and `_measureBand`

At the first hook call of each block, the open walks the pool's own tick bitmap from the open price to each band edge and sums the exact input v4 would charge to get there, rounding up per step as the PoolManager does. Measurement happens once per block, before any liquidity change or swap in that block can touch it, so depth added or removed inside the block never changes that block's measured depth (R-07). The rate is set at the open. Only a young exit earlier in the block can raise it for later swaps, to `rate(P - X)`, and it never falls within a block (R-03). A walk that cannot finish, because it runs past the step budget or out of the book, prices its side at zero and emits an event. It never prices from a partial walk (M-08). Spec: [SPEC 3, 4](docs/SPEC.md).

### 2. Pricing: withdrawals cannot switch it on

The rate is a linear ramp on the shortfall of priced depth `P = D + W` below the curator's target, with a threshold and a cap (R-01, R-02). Withheld depth `W` adds back what aged liquidity took with it when it left. At the price where it left, an aged withdrawal therefore leaves priced depth unchanged and does not switch the surcharge on (R-04). `W` then decays with a half-life, so depth that stays away is priced as a real departure once it has decayed (SPEC 14.1). Since SPEC 1.1.22, every add consumes `W` by its own contribution. Removing depth and adding it back therefore counts it once, not twice (R-08). Spec: [SPEC 5](docs/SPEC.md).

### 3. Collection: return deltas into ERC-6909

An exact-input swap on a short side pays a fee that is the rate applied to the net input the pool swaps, rounded up, through `beforeSwapReturnDelta`. An exact-output swap pays it through `afterSwapReturnDelta`. The hook mints the fee to itself as ERC-6909 claims inside the PoolManager's own unlock, so it never holds an open delta (C-02, C-03). Only the short side pays (C-01). A fee that would eat the whole input is waived (C-04). Spec: [SPEC 6](docs/SPEC.md).

### 4. Distribution: liquidity present at the open, pro rata to depth

Each closed block with a surcharge becomes an entry that stores the per-unit rate `w = floor(S * 2^96 / (D - X))` for each side. A position earns `floor(c * w / 2^96)` per entry, where `c` is its exact contribution to the band at that block's open, read from its liquidity segments. Surcharge collected while a side's band was empty carries to the next exact open (SPEC 14.11). Liquidity that arrives after the open earns nothing from that block, so same-block JIT earns zero (D-03). Settlement is paged (`settle(poolId, positionKey, maxEntries)`), and paging never changes the result (D-06). Per currency the accounting identity `collected = claimed + owed + pending + open + dust` holds, with dust bounded (D-01), and the hook stays solvent (D-02). Spec: [SPEC 7](docs/SPEC.md).

### 5. Exit pricing: `_priceExit`

Liquidity younger than `k` blocks is young. A removal draws on its own lots youngest first. The young part forfeits exactly what it earned (X-04) and refunds the discount it created on every block it was present for. That discount is priced counterfactually, against the depth the band would have had without it (X-01). Lots are tracked in a ghost book of young liquidity with its own pointer, so splitting a spoof into many small lots, or parking them just outside the band, never lowers what is paid back while the expiry queue is current (X-06). A lagging queue or pointer overstates young depth, the safe direction (X-07). Aged exits pay nothing (X-03). Spoofing never profits: what a spoofer saves on its own swaps never exceeds what its exit pays back, up to one base unit of rounding per swap and per block (X-02). Spec: [SPEC 8](docs/SPEC.md).

### 6. Receipts and a consumer: `receiptOf` and `ReceiptGatedIncentives`

Every position keeps a receipt whose fields only grow (E-01). It records depth supplied while a side was short, earnings, refunds, forfeits, withdrawals during a shortfall, and young exits. `IDepthReceipt` lets any contract read it. `ReceiptGatedIncentives` is a reference consumer. A sponsor funds it for one pool, and it pays positions per unit of depth they supplied over a window. It pays nothing for a window with a refund, a forfeit, a withdrawal during a shortfall, or a young exit (E-04). Spec: [SPEC 9, 10](docs/SPEC.md).

## Where to look in the code

```mermaid
flowchart TB
    subgraph Hook["LowtideHook.sol (holds all state and funds)"]
        H1[callbacks and createPool]
        H2[settle, claim, receiptOf]
    end
    subgraph Linked["Linked libraries, reached by delegatecall (ADR-016)"]
        L1[BlockOpen.open]
        L2[BandMeter.walk]
        L3[EntryLog.close]
        L4[ExitPricing.priceExit]
        L5[PositionLedger.settle and recordAdd]
        L6[GhostBook.expire and advancePointer]
    end
    subgraph Internal["Internal libraries"]
        I1[RateCurve]
        I2[Withheld]
        I3[BandEdges]
    end
    C[ReceiptGatedIncentives] -- reads IDepthReceipt --> Hook
    H1 --> L1 --> L2
    L1 --> L3
    H1 --> L4
    H1 --> L5
    H2 --> L5
    L1 --> I1
    L1 --> I2
    L4 --> I2
    L1 --> I3
    L4 --> I3
    L5 --> I3
    L5 --> I2
    H1 --> I1
    H2 --> L6
```

The diagram, in words: `LowtideHook` is the only contract that holds state or funds. Whole operations live in linked libraries that run against the hook's storage through `delegatecall`, which keeps the hook under the EIP-170 size limit. Those libraries are the open, the band walk, the block close, exit pricing, settlement and the ghost-book maintenance. Small pure pieces are internal: the rate curve, withheld-depth decay and band edges. The hook computes fees with the rate curve, and settlement and adds use withheld depth and band edges. `GhostBook.expire` and `advancePointer` are permissionless keeper calls on the hook. `ReceiptGatedIncentives` is a separate contract that only reads the hook through `IDepthReceipt`.

| What | File | SPEC |
|---|---|---|
| Entrypoints, permissions, registration, claims, storage layout | [src/LowtideHook.sol](src/LowtideHook.sol) | 2, 3, 6, 7.4, 11 |
| The open: close, measure, price, store | [src/libraries/BlockOpen.sol](src/libraries/BlockOpen.sol) | 3 |
| Exact band walk and contribution | [src/libraries/BandMeter.sol](src/libraries/BandMeter.sol) | 4 |
| Rate curve and fees | [src/libraries/RateCurve.sol](src/libraries/RateCurve.sol) | 5.3, 6 |
| Withheld depth and decay | [src/libraries/Withheld.sol](src/libraries/Withheld.sol) | 5.1, 5.2 |
| Entries and block close | [src/libraries/EntryLog.sol](src/libraries/EntryLog.sol) | 3, 7 |
| Segments, lots, settlement, receipts | [src/libraries/PositionLedger.sol](src/libraries/PositionLedger.sol) | 7, 8.1, 9 |
| Young liquidity: ghost book, pointer, expiry queue | [src/libraries/GhostBook.sol](src/libraries/GhostBook.sol) | 8.1, 8.3 |
| Forfeits, refunds, conversion, withheld accrual | [src/libraries/ExitPricing.sol](src/libraries/ExitPricing.sol) | 8 |
| Receipt interface | [src/interfaces/IDepthReceipt.sol](src/interfaces/IDepthReceipt.sol) | 9 |
| Reference consumer | [src/periphery/ReceiptGatedIncentives.sol](src/periphery/ReceiptGatedIncentives.sol) | 10 |

## How it is tested

Every rule in the spec has a numbered property in [docs/PROPERTIES.md](docs/PROPERTIES.md), and every test is named after the property it checks: `invariant_D01_conservation`, `test_X02_...`, `testDiff_M01_meterEqualsPoolSwap`. A reviewer can go from a sentence in the spec to its property, and from there to the test that checks it. When a property has more than one engine, each engine checks it independently.

```mermaid
flowchart LR
    S[SPEC.md: normative rules] --> P[PROPERTIES.md: numbered properties]
    P --> U[Unit and fuzz]
    P --> I[Stateful invariants]
    P --> X[Differential vs Python reference]
    P --> H[Halmos symbolic]
    P --> CH[Chimera on Echidna and Medusa]
    P --> MU[Mutation]
    U & I & X & H & CH & MU --> CI[CI on every push]
```

The diagram, in words: the spec is the source of truth. Each rule becomes a numbered property, and each property is checked by one or more engines. CI runs every engine on every push.

### Property families

| Family | What it guards | Example properties |
|---|---|---|
| M: the meter | Measured depth equals what the PoolManager would actually charge, at zero tolerance | M-01 meter equals a real pool swap; M-04 contributions never exceed depth; M-08 decline, never guess |
| R: pricing | The rate is a function of priced depth, set at the open | R-03 the rate a swap pays never falls within a block; R-04 aged withdrawals never raise it; R-07 the open is the first call; R-08 re-adds never double count |
| C: collection | Swappers pay exactly the fee, only on the short side | C-01 only the short side pays; C-02 exact amounts; C-05 the hook never blocks a swap the bare pool accepts, except an exact-input swap stopped by its price limit on a short side (SPEC 14.10) |
| D: distribution | Every token is accounted for and paid to the right position | D-01 conservation; D-02 solvency; D-03 JIT earns zero; D-05 earnings equal a brute-force oracle |
| X: exit pricing | Young exits pay back the discount they created; spoofing never profits | X-02 spoofing never profits, within rounding; X-03 aged exits are free; X-06 split spoofs pay jointly |
| E: receipts | Receipts only grow and a consumer can price against them | E-01 monotone; E-02 supplied depth equals the reference; E-04 incentives gated by the receipt |
| S: safety | Permissions, identity, reentrancy, rounding direction | S-02 only `createPool` initializes; S-03 only the owner claims; S-04 every rounding site at its boundary |
| G: budgets | Gas and mutation budgets are published and enforced | G-01 every gas path has a snapshot; G-02 mutation score target |

### Engines

| Engine | What it does here | Command |
|---|---|---|
| Foundry unit and fuzz | Real PoolManager and PositionManager, named books, expected values from `reference/` or SPEC Appendix B | `forge test` |
| Foundry invariants | Three handlers (meter, open, and the main one); the main handler runs honest LPs, JIT, spoofers (single and split), aged withdrawers, swappers and keepers, checked against a brute-force ledger oracle | `make invariant`, deep: `FOUNDRY_PROFILE=ci forge test --match-path 'test/invariant/**'` |
| Differential | The meter, contributions, ghost walk, refunds and ledger against independent Python references through `vm.ffi`; the references share no code with `src/` | `make diff` |
| Halmos | Symbolic checks on the pure libraries: band edges, contributions, the rate threshold and fee rounding. Decay (R-06) and rate monotonicity (R-02) exceeded the solver budget and are fuzzed over the whole domain until P6 lands them. | `make halmos` |
| Chimera on Echidna and Medusa | The same C, D, X and E invariants under two more fuzzers (lands in P6) | `make echidna`, `make medusa` |
| Mutation | Not measured (G-02 open): one via-IR rebuild per mutant does not fit CI limits; the next step is sampling mutants per file ([docs/MUTATION.md](docs/MUTATION.md)) | `make mutate` |
| Static analysis | Slither, pinned; findings triaged in [docs/STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md), which names the commit it was run on | `make static` |
| Gas | Snapshots per path: first call of a block, later swaps, young removal at `k`, settlement, the pointer | `make gas`, `make gas-check` |

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs format, build and tests, gas snapshots, differential, symbolic, static analysis, deep invariants, and Echidna and Medusa on every push. Mutation testing runs by hand (see below). The harness is described in [docs/TESTING.md](docs/TESTING.md).

<!-- report:begin tests -->
| Engine | Test functions | Command |
|---|---|---|
| Foundry unit | 144 | `forge test` |
| Chimera (Echidna, Medusa, Foundry) | 21 | `make fuzz-all` |
| Halmos | 10 | `make halmos-all` |
| Halmos (deferred, not gating) | 7 | `make halmos-deferred CHECK=...` (by hand) |
| Foundry invariants | 40 | `make invariant` |
| Foundry fuzz | 26 | `forge test` |
| Differential (Python reference) | 10 | `make diff` |

Counted from the test sources by name prefix (`test_`, `testFuzz_`, `invariant_`, `check_`, `property_`, `testDiff_`). CI runs every other engine on every push; the deferred Halmos checks run by hand, and docs/PROPERTIES.md records each result. Mutation testing is not measured (G-02 open, [docs/MUTATION.md](docs/MUTATION.md)).
<!-- report:end tests -->

## Verify it yourself

```bash
git clone https://github.com/jmakwana0x1/LowTide.git && cd LowTide
make bootstrap                 # pinned dependencies and tools
forge build --sizes            # the hook stays under EIP-170
forge test                     # unit, fuzz and short invariants
make diff                      # differential against the Python references
make halmos                    # symbolic checks
FOUNDRY_PROFILE=ci forge test --match-path 'test/invariant/**'   # deep invariants
make gas-check                 # no gas regressions against snapshots/
python3 -I reference/spec_examples.py                             # SPEC Appendix B, printed
python3 -I reference/test_spec_examples.py                        # unit tests of the reference formulas
```

To find the test for any rule, take its property ID from [docs/PROPERTIES.md](docs/PROPERTIES.md) and search for it without the dash, for example `grep -rn "D01" test/`.

## Hook permissions

| Flag | Set | Why |
|---|---|---|
| `beforeInitialize` | yes | Bind the pool to a registered config; reject direct initialization (S-02). |
| `beforeAddLiquidity`, `beforeRemoveLiquidity` | yes | Run the open before liquidity moves, so the block's measurement never includes it (R-07). |
| `afterAddLiquidity` | yes | Segments, lots, receipts (SPEC 11); the add also joins the ghost book and consumes withheld depth (SPEC 5.1, 8.1). |
| `afterRemoveLiquidity` | yes | Withheld depth, forfeits, refunds, receipts. |
| `beforeSwap`, `afterSwap` | yes | Run the open; collect the surcharge. |
| `beforeSwapReturnDelta`, `afterSwapReturnDelta` | yes | Exact-input and exact-output surcharge. |
| `afterRemoveLiquidityReturnDelta` | yes | Take forfeits and refunds from a young exit's principal. |
| All others | no | |

Full table and reasons: [SPEC 11](docs/SPEC.md).

## Security and known limitations

- **Threat model.** [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md) lists each attack considered. Examples: same-block and cross-block depth spoofs, manufactured scarcity, withheld-depth churn, JIT capture, forfeit evasion, rounding drains, tick flooding, callback spoofing, identity through `hookData`, and split or moved-in spoofs. Each one names the mitigation, the properties that test it, and what risk remains.
- **Static analysis.** Slither results are triaged in [docs/STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md), as of the commit it names. CI fails on any medium finding not listed there.
- **Known limitations.** Each is stated in [SPEC 14](docs/SPEC.md), unless another section is named. They include the following.
  - The young pointer can lag after a very large price move or a dense tick flood (SPEC 8.3). When it lags, young depth is overstated, the safe direction.
  - A position NFT sold while young carries its seller's claimed earnings.
  - `ReceiptGatedIncentives` has no sponsor withdrawal.
  - A dust swap on a short side creates an entry, which sets the pace at which an incentive budget is spent.
- **Rounding.** Every rounding site follows one table ([SPEC 13](docs/SPEC.md)) and carries a comment naming its direction and row. Each direction is chosen so that no position is ever over-credited and the hook stays solvent (D-01, D-02). Where a site favors takers or removers, SPEC 13 bounds the effect below one pip or one base unit.

## Gas, test counts and the Claims Ledger

These numbers are generated, never typed. `make report` fills the sections below from `snapshots/` and the test results (P8). Each claim in the ledger gets a property ID, a commit-pinned permalink and a command that reproduces it.

<!-- report:begin gas -->
| Group | Path | Gas |
|---|---|---|
| `exit` | `agedRemoval` | 265,831 |
| `exit` | `expire` | 151,353 |
| `exit` | `firstCallPointerCrossings` | 543,312 |
| `exit` | `youngRemoval` | 493,723 |
| `exit` | `youngRemovalAtK` | 5,756,780 |
| `incentives` | `claimIncentive` | 177,707 |
| `incentives` | `register` | 150,941 |
| `ledger` | `claim` | 80,561 |
| `ledger` | `firstCallClosesEntry` | 309,703 |
| `ledger` | `settleEightEntries` | 222,598 |
| `ledger` | `settleOneEntry` | 153,937 |
| `open` | `firstCallHealthy` | 272,259 |
| `open` | `firstCallRingActive` | 395,620 |
| `open` | `firstCallShort` | 286,291 |
| `open` | `laterSwapSameBlock` | 133,334 |
| `pointer` | `advancePointer` | 182,160 |
| `pointer` | `firstCallCrossingCapped` | 1,601,925 |
| `pointer` | `firstCallPointerCapped` | 439,693 |
| `swap` | `surchargedExactIn` | 213,730 |
| `swap` | `surchargedExactInSecond` | 207,580 |
| `swap` | `surchargedExactOut` | 269,002 |
| `swap` | `uncharged` | 143,843 |

Measured by `make gas` with `vm.startSnapshotGas` around exactly the call named, so router and pool costs outside the measured call are excluded. Regenerate with `make gas && make report`.
<!-- report:end gas -->

<!-- report:begin claims -->
| # | Claim | Property | Status | Evidence | Command |
|---|---|---|---|---|---|
| 1 | Measured depth equals the input the PoolManager itself charges to swap to the band edge, at zero tolerance. | M-01 | fuzzed | [`testDiff_M01_meterEqualsPoolSwap_ask`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/diff/MeterVsPool.t.sol#L57) | `make diff` |
| 2 | Both band edges bracket the open price: proved by Halmos on low, mid and high price ranges, and fuzzed over the whole domain. | M-06 | proved | [`check_M06_edgesBracketPrice_mid`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/symbolic/BandSymbolic.t.sol#L81) | `make halmos` |
| 3 | The rate is zero at or above the threshold and follows the ramp below it: proved by Halmos for every config in the SPEC 2.1 ranges on 16-bit depths, and fuzzed over the whole domain. | R-01 | proved | [`check_R01_zeroAtOrAboveThreshold`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/symbolic/RateSymbolic.t.sol#L41) | `make halmos` |
| 4 | An aged withdrawal does not switch the surcharge on: the rate is unchanged at the next open, before decay. | R-04 | fuzzed | [`invariant_R04_withdrawalNeverRaisesRate`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L193) | `make invariant` |
| 5 | Adding and removing liquidity, even in one block, cannot erase withheld depth. | R-05 | unit | [`test_R05_flashAddKeepsWithheld`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/unit/Exit.t.sol#L152) | `forge test --match-test test_R05_flashAddKeepsWithheld` |
| 6 | Only a side whose depth is short of its target pays a surcharge. | C-01 | fuzzed | [`invariant_C01_onlyShortSidePays`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L41) | `make invariant` |
| 7 | Per currency, collected equals claimed plus owed plus pending plus open plus dust, with the dust bounded. | D-01 | fuzzed | [`invariant_D01_conservation`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L92) | `make invariant` |
| 8 | The hook's claims always cover what it owes. | D-02 | fuzzed | [`property_D02_solvency`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/recon/Properties.sol#L120) | `make recon` |
| 9 | Liquidity added and removed within one block earns nothing. | D-03 | fuzzed | [`invariant_D03_presentAtOpen`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L120) | `make invariant` |
| 10 | Every position's earnings equal a brute-force reference over entries and segments. | D-05 | fuzzed | [`invariant_D05_matchesOracle`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L126) | `make invariant` |
| 11 | Spoofing never profits: a spoofer's saving never exceeds what its exit pays back, within one base unit of rounding per swap and per block. | X-02 | fuzzed | [`invariant_X02_spoofNeverProfits`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L154) | `make invariant` |
| 12 | Removing liquidity older than k blocks never pays a refund or a forfeit. | X-03 | fuzzed | [`invariant_X03_agedExitsFree`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L142) | `make invariant` |
| 13 | Every receipt field only grows. | E-01 | fuzzed | [`invariant_E01_receiptsMonotone`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/invariant/LowtideInvariants.t.sol#L175) | `make invariant` |
| 14 | ReceiptGatedIncentives pays the formula on a clean window and nothing on a window with a refund, forfeit, shortfall withdrawal or young exit. | E-04 | unit | [`test_E04_gatedByReceipt`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/unit/Incentives.t.sol#L76) | `forge test --match-test test_E04_gatedByReceipt` |
| 15 | On a fork of Unichain Sepolia with the real v4 contracts, the demo's incentive step pays LP A and pays LP B nothing. | E-04 | demo | [`test_E04_demoIncentivesGated`](https://github.com/jmakwana0x1/LowTide/blob/28130617a013f3c8a91cf0d81dad6c87361b42c7/test/fork/UnichainSepolia.t.sol#L133) | `forge test --match-path test/fork/UnichainSepolia.t.sol` |
| 16 | The mutation score on src/ meets the target. | G-02 | open | none yet | `make mutate` |

Permalinks are pinned to commit `2813061`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property is defined in [docs/PROPERTIES.md](docs/PROPERTIES.md).
<!-- report:end claims -->

<!-- report:begin deployments -->
| Contract | Address (Unichain Sepolia, 1301) |
|---|---|
| LowtideHook | [`0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd`](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd) |
| ReceiptGatedIncentives | [`0x924525783Fb93044Eb469f8c3F39a65E72267230`](https://sepolia.uniscan.xyz/address/0x924525783Fb93044Eb469f8c3F39a65E72267230) |
| Demo token 0 | [`0x0A62804a18ea1FB47741D79407D73FC30D9Ff2a1`](https://sepolia.uniscan.xyz/address/0x0A62804a18ea1FB47741D79407D73FC30D9Ff2a1) |
| Demo token 1 | [`0xbCa125361A9725DE2bAdb22C1aa77062A621F2f7`](https://sepolia.uniscan.xyz/address/0xbCa125361A9725DE2bAdb22C1aa77062A621F2f7) |
| Demo router | [`0xB72316acd42B0bd2CA7DB9a3Fd1C45E632dC704b`](https://sepolia.uniscan.xyz/address/0xB72316acd42B0bd2CA7DB9a3Fd1C45E632dC704b) |

Demo pool id: `0xd9fd204ff924fbe01c23c974e84b85204b321fd43478fbfb27870c88a136134e`. Every demo transaction is in `broadcast/Demo.s.sol/1301/`.
<!-- report:end deployments -->

## Documents

| Document | What it holds |
|---|---|
| [SPEC.md](docs/SPEC.md) | The mechanism, formulas, permissions, rounding table and known limitations. Normative. |
| [PROPERTIES.md](docs/PROPERTIES.md) | Every rule as a numbered property, with its engines and test names. |
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | Where each part of the spec lives, storage layout, call flows. |
| [TESTING.md](docs/TESTING.md) | The harness: fixtures, books, the invariant handler, each engine. |
| [THREAT_MODEL.md](docs/THREAT_MODEL.md) | Attacks, mitigations, properties, residual risk. |
| [DECISIONS.md](docs/DECISIONS.md) | Architecture decision records. |
| [STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md) | Slither triage. |
| [PRIOR_ART.md](docs/PRIOR_ART.md) | What exists already and what is new here. |
| [PHASES.md](docs/PHASES.md) | The build plan and the gate each phase passed. |

## How this was built

Built by Jay Makwana with AI coding agents working from the written spec, the property catalogue and the phase plan. Every spec change landed as its own `spec:` commit before any code, and every phase closed on a gate run locally and in CI. Agent instructions are in [AGENTS.md](AGENTS.md).
