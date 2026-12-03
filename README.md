# LOWTIDE

### The pool that pays you to stay at low tide.

A Uniswap v4 hook that prices thin books. Built for the UHI11 Hookathon, theme: Active Management and Curated Liquidity.

[![CI](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml/badge.svg)](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml)
[![UHI11](https://img.shields.io/badge/UHI11-Active%20Management%20%26%20Curated%20Liquidity-43c1b4)](https://atrium.academy/uniswap)
[![Deployed](https://img.shields.io/badge/deployed-Unichain%20Sepolia-111111)](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd)

LOWTIDE makes executable depth the unit of both price and pay. At the first hook call of each block it measures exactly how much input moves the price to 2% above and 2% below the block-open price. When one side's depth is short of a curator's target, swaps that consume that side pay a surcharge. Each block's surcharge goes to the liquidity present at that block's open, pro rata to its exact contribution to that depth. Liquidity that leaves young pays back the discount it created, and every position keeps a receipt that other contracts can read.

**Live on Unichain Sepolia.** The hook is deployed and verified at [`0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd`](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd), and all six demo steps ran on chain. [See the deployment and every demo transaction](#live-on-unichain-sepolia).

## Contents

- [The short version, with receipts](#the-short-version-with-receipts)
- [For judges and AI reviewers](#for-judges-and-ai-reviewers)
- [Why](#why)
- [The theme: Active Management and Curated Liquidity](#the-theme-active-management-and-curated-liquidity)
- [What is new, and what is not](#what-is-new-and-what-is-not)
- [The mechanism in one picture](#the-mechanism-in-one-picture)
- [How it works](#how-it-works)
- [Live on Unichain Sepolia](#live-on-unichain-sepolia)
- [How deeply it is tested](#how-deeply-it-is-tested)
- [Backtest: how often a 2% band runs short](#backtest-how-often-a-2-band-runs-short)
- [Claims Ledger](#claims-ledger)
- [Where to look in the code](#where-to-look-in-the-code)
- [Verify it yourself](#verify-it-yourself)
- [Hook permissions](#hook-permissions)
- [Security and known limitations](#security-and-known-limitations)
- [Gas](#gas)
- [Documents](#documents)
- [How this was built](#how-this-was-built)

## The short version, with receipts

- **It prices the one thing a thin pool is short of.** The dynamic fee hooks we found react to volatility, price movement, trade size, token balances or a pool's total liquidity. None measures executable depth inside a price band. LOWTIDE reads that depth exactly, at the first hook call of every block. When a side is short of the curator's target, only the swaps that drain that side pay, and the toll goes to the liquidity that was there at the block's open, by its share of that depth. → [How it works](#how-it-works) · [What is new](#what-is-new-and-what-is-not)
- **Four parts that were not found anywhere else.** Exact band depth as the trigger, depth share as the payout weight, counterfactual pricing of young exits, and a receipt of depth supplied under stress that other contracts can read. Checked against 765 UHI directory entries (UHI1 to UHI10), the UHI11 repositories we could find, and production systems. → [docs/PRIOR_ART.md](docs/PRIOR_ART.md)
- **Curated liquidity that manages itself.** A curator sets one number per side, the depth the pool should hold near its price, and keeps no other power. From then on the pool does the managing every block: it measures, prices the shortfall, pays the depth that held and charges the depth that faked it. No owner, no setters, no oracle, no governance. → [The theme](#the-theme-active-management-and-curated-liquidity)
- **Tested like it moves money, because it does.** Every rule in the spec is a numbered property, every test is named after the property it checks, and each property is attacked by several independent engines: unit, fuzz, deep stateful invariants, a differential check against an independent Python reference at zero tolerance, Halmos proofs, Echidna and Medusa, and a fork test against the live hook. → [Why this much testing](#why-this-much-testing) · [Claims Ledger](#claims-ledger)
- **Thin water is common on real pools.** On 90 days of exact book readings from 23 mainnet pools, a 2% band ran short of its own usual depth in about one reading in six for blue chips and one in five for the rest. → [Backtest](#backtest-how-often-a-2-band-runs-short)
- **Live, and every claim reruns.** Deployed and verified on Unichain Sepolia, with six demo steps on chain and every transaction linked. The same six claims are asserted against the live hook on a fork, and one command regenerates every table in this file. → [Live on Unichain Sepolia](#live-on-unichain-sepolia) · [Verify it yourself](#verify-it-yourself)

## For judges and AI reviewers

**Want everything in one place, or reviewing with a model? Read [docs/DEEP_DIVE.md](docs/DEEP_DIVE.md).** It is the whole project in one file: the mechanism with its formulas and worked numbers, every attack and the property that stops it, the live demo's money down to the base unit, how it was tested and what testing found, prior art and credits, known limits, and the questions a judge would ask. Its tables come from `make report`, like the ones here.

This file is written to be checked rather than believed. Each claim in the [Claims Ledger](#claims-ledger) has a property ID, a commit-pinned test and the command that reruns it. The tables marked as generated come from `make report`, which fails if a test is missing, and the backtest fails if its data stops reproducing. Machine-readable copies: [docs/claims.json](docs/claims.json), [docs/summary.json](docs/summary.json), [deployments/unichain-sepolia.json](deployments/unichain-sepolia.json) and [llms.txt](llms.txt).

### The UHI11 rubric, and where LOWTIDE answers it

| Criterion | Where LOWTIDE answers it | Check it |
|---|---|---|
| **Original idea** (30%) | Executable depth becomes the unit of both price and pay. Four parts were not found in the sources surveyed: depth as the trigger, depth share as the payout weight, counterfactual exit pricing, and a stress-conditioned receipt. Shared ideas are credited by name. | [What is new, and what is not](#what-is-new-and-what-is-not) · [PRIOR_ART.md](docs/PRIOR_ART.md) |
| **Unique execution** (25%) | A tick walk that equals the PoolManager's own input at zero tolerance, closed-form depth per position, refunds priced from stored block records, linked libraries to stay under EIP-170, and a spec-first build in which every rule is a numbered property checked by several engines. | [How it works](#how-it-works) · [How deeply it is tested](#how-deeply-it-is-tested) · [Claims Ledger](#claims-ledger) |
| **Impact** (20%) | Thin 2% bands are common on real pools. LOWTIDE pays the LPs who stay through them, and its receipts let issuers and DAOs pay for depth when it was needed instead of for TVL. Any pool can opt in through `createPool`. | [Backtest](#backtest-how-often-a-2-band-runs-short) · [The theme](#the-theme-active-management-and-curated-liquidity) |
| **Functionality** (15%) | Live and verified on Unichain Sepolia. Six demo steps ran on chain, each linked to its transactions and asserted against the live hook on a fork. CI runs the gating engines on every push to `main`. | [Live on Unichain Sepolia](#live-on-unichain-sepolia) · [Verify it yourself](#verify-it-yourself) |
| **Presentation** (10%) | The tables in this file are generated by `make report` and fail on drift, every diagram has a prose description, the dashboard draws the depth bar from chain state, and what is not proven sits beside what is. | [What is not proven](#what-is-not-proven) · [dashboard](dashboard/index.html) |
| **Theme fit** | Curated liquidity that manages itself: a curator sets the depth standard, the pool enforces it and pays for it every block, and receipts let others reward it. | [The theme](#the-theme-active-management-and-curated-liquidity) |

### Read it in this order

1. [The short version](#the-short-version-with-receipts), [Why](#why) and [the theme](#the-theme-active-management-and-curated-liquidity).
2. [How it works](#how-it-works): six parts, each naming its functions and its SPEC section.
3. [Live on Unichain Sepolia](#live-on-unichain-sepolia): six demo steps, every transaction linked.
4. [How deeply it is tested](#how-deeply-it-is-tested), then the [Claims Ledger](#claims-ledger).
5. [docs/SPEC.md](docs/SPEC.md) for the normative rules and [docs/PROPERTIES.md](docs/PROPERTIES.md) for every property and its tests.
6. [docs/DEEP_DIVE.md](docs/DEEP_DIVE.md) for all of it in one file, with every formula worked through.

## Why

Liquidity is counted in TVL, but a trade only feels the depth near the price. I measured 23 live pools over 90 days, and adding up the dollars of liquidity inside a 2% band overstated what you could actually trade through it by more than half in the worst one percent of readings. When a pool runs thin, nothing in a normal pool charges for it and nothing pays the liquidity that stays. Incentives pay for TVL, so mercenary liquidity leaves when they stop, and depth can be faked for exactly the block that matters. LOWTIDE prices the shortfall itself: the swaps that drain a thin side pay, the liquidity that was there gets paid, and liquidity that only pretends to be there pays it back. It is for issuers and DAOs who pay for liquidity and want depth rather than TVL, and for LPs who stay when a market runs thin and want to be paid for it.

## The theme: Active Management and Curated Liquidity

**Curated liquidity.** A curator creates a LOWTIDE pool with `createPool` and sets one number per side: the depth the pool should hold within 2% of its price. The band, threshold, cap, half-life and young window are fixed in the same call, inside the SPEC 2.1 ranges. That is the whole act of curation. The curator's address is recorded for receipts and events and holds no privileges afterwards. There is no owner and there are no setters, and anyone can curate a pool ([SPEC 2](docs/SPEC.md)). From then on the pool curates its own liquidity by price: depth near the price that was present at the open gets paid, liquidity far from the price earns little, same-block JIT earns nothing, and depth that arrives to fake a reading pays back the discount it created.

**Active management, by the pool itself.** Every block, at its first call, the pool measures its depth again, prices the shortfall again and closes the last block's payouts into an entry. Nobody has to watch it: no keeper, oracle or vote decides when the toll turns on. The two maintenance calls, `expire` and `advancePointer`, are permissionless, and when they lag, young depth is overstated, which is the safe direction ([SPEC 8.3](docs/SPEC.md)).

**Curation others can build on.** Every position's receipt records the depth it supplied while a side was short, what it earned, refunded and forfeited, and whether it withdrew during a shortfall or left young. `ReceiptGatedIncentives` shows the use: a sponsor pays for depth supplied when it was needed, and a window with a refund, a forfeit, a shortfall withdrawal or a young exit pays nothing. An issuer, a DAO or an active liquidity manager can use the same receipt to pay for depth under stress, or to prove it, instead of counting TVL.

| Theme idea | Where it is in LOWTIDE | Properties |
|---|---|---|
| A curator sets the standard | `createPool(key, sqrtPriceX96, cfg)`: a depth target per side, fixed at creation | S-02 |
| The pool manages itself every block | `_openBlock`, `_measureBand` and `_rate` at the block's first call | R-07, R-03 |
| Pay the liquidity that holds the standard | entries and `settle`: present at the open, by depth share | D-03, D-05 |
| Charge the liquidity that only pretends | `_priceExit`: refunds and forfeits for young exits | X-01, X-02, X-06 |
| Let others pay for the same thing | `receiptOf`, `IDepthReceipt` and `ReceiptGatedIncentives` | E-01, E-04 |

## What is new, and what is not

Checked against the Atrium UHI Hook Directory export (765 entries, UHI1 to UHI10), the UHI11 repositories we could find, and production systems including Balancer v3, Bunni v2, OpenZeppelin's hooks library and Merkl, on 2026-11-27. "Not found" means not found in those sources. Every neighbour and how LOWTIDE differs: [docs/PRIOR_ART.md](docs/PRIOR_ART.md).

**New, in the sources surveyed**

1. **Exact executable depth as the trigger.** The toll fires on measured band depth plus withheld depth against a target. No directory entry measures depth inside a price band.
2. **Depth share as the payout weight.** Each block's toll goes to the liquidity present at that block's open, pro rata to its exact contribution to the short side.
3. **Counterfactual exit pricing.** A young exit refunds the rate discount its presence created, computed from stored block records. Penalties on young liquidity exist; pricing the effect does not.
4. **A stress-conditioned, composable receipt.** Per position: depth supplied while a side was short, withdrawals during shortfalls, earnings, refunds and forfeits, readable by contracts.

**Not new, and credited.** Block-open anchoring (OpenZeppelin `AntiSandwichHook` and others), the directional linear surge shape (Balancer v3 StableSurge), directional fees (Alex Nezlobin's proposal), hook fees minted as ERC-6909 claims (OpenZeppelin `BaseDynamicAfterFee`), penalties on short-lived liquidity (OpenZeppelin `LiquidityPenaltyHook`, sentry) and paying LPs who stay (LOYAL, DepthBond). Pricing a counterfactual from the block-open price comes from my previous project, HYDRA (UHI10); LOWTIDE applies it to a different quantity.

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

The rate is a linear ramp on the shortfall of priced depth `P = D + W` below the curator's target, with a threshold and a cap (R-01, R-02). Withheld depth `W` adds back what aged liquidity took with it when it left. At the price where it left, an aged withdrawal therefore leaves priced depth unchanged up to rounding, and does not switch the surcharge on: the next open's rate moves by at most 1 pip at any realistic target, at a band emptied to rounding dust (R-04, SPEC 14.19). `W` then decays with a half-life, so depth that stays away is priced as a real departure once it has decayed (SPEC 14.1). Every add consumes `W` by its own contribution, so removing depth and adding it back counts it once, not twice (R-08). The add stores what it consumed on its lot, and a young exit gives that back, so adding and removing liquidity, even in one block, cannot erase `W` (R-05). Spec: [SPEC 5](docs/SPEC.md).

### 3. Collection: return deltas into ERC-6909

An exact-input swap on a short side pays a fee that is the rate applied to the net input the pool swaps, rounded up, through `beforeSwapReturnDelta`. An exact-output swap pays it through `afterSwapReturnDelta`. The hook mints the fee to itself as ERC-6909 claims inside the PoolManager's own unlock, so it never holds an open delta (C-02, C-03). Only the short side pays (C-01). A fee that would eat the whole input is waived (C-04). Spec: [SPEC 6](docs/SPEC.md).

### 4. Distribution: liquidity present at the open, pro rata to depth

Each closed block with a surcharge becomes an entry that stores the per-unit rate `w = floor(S * 2^96 / (D - X))` for each side. A position earns `floor(c * w / 2^96)` per entry, where `c` is its exact contribution to the band at that block's open, read from its liquidity segments. Surcharge collected while a side's band was empty carries to the next exact open (SPEC 14.11). Liquidity that arrives after the open earns nothing from that block, so same-block JIT earns zero (D-03). Settlement is paged (`settle(poolId, positionKey, maxEntries)`), and paging never changes the result (D-06). Per currency the accounting identity `collected = claimed + owed + pending + open + dust` holds, with dust bounded (D-01), and the hook stays solvent (D-02). Spec: [SPEC 7](docs/SPEC.md).

### 5. Exit pricing: `_priceExit`

Liquidity younger than `k` blocks is young. A removal draws on its own lots youngest first. The young part forfeits exactly what it earned (X-04) and refunds the discount it created on every block it was present for. That discount is priced counterfactually, against the depth the band would have had without it (X-01). Lots are tracked in a ghost book of young liquidity with its own pointer, so splitting a spoof into many small lots, or parking them just outside the band, never lowers what is paid back while the expiry queue is current (X-06). A lagging queue or pointer overstates young depth, the safe direction (X-07). Aged exits pay nothing (X-03). Spoofing never profits: what a spoofer saves on its own swaps never exceeds what its exit pays back, up to one base unit of rounding per swap and per block (X-02). Spec: [SPEC 8](docs/SPEC.md).

### 6. Receipts and a consumer: `receiptOf` and `ReceiptGatedIncentives`

Every position keeps a receipt whose fields only grow (E-01). It records depth supplied while a side was short, earnings, refunds, forfeits, withdrawals during a shortfall, and young exits. `IDepthReceipt` lets any contract read it. `ReceiptGatedIncentives` is a reference consumer. A sponsor funds it for one pool, and it pays positions per unit of depth they supplied over a window. It pays nothing for a window with a refund, a forfeit, a withdrawal during a shortfall, or a young exit (E-04). Spec: [SPEC 9, 10](docs/SPEC.md).

## Live on Unichain Sepolia

Deployed with `script/Deploy.s.sol` through the canonical CREATE2 deployer at an address mined for exactly the SPEC 11 permission flags, with its six linked libraries, and verified on the explorer. `script/CreatePool.s.sol` registered a demo pool at a 2% band, and `script/Demo.s.sol` ran the six demo steps. `make sepolia-all` does all of it in one command, including the wait while positions age.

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

### The demo, transaction by transaction

<!-- report:begin demo -->
| Step | What happens | Property | What the chain shows | Transactions |
|---|---|---|---|---|
| 1 | Baseline: the base book, LP A and LP B add liquidity; LP A and LP B start incentive windows. | R-01 | no LOWTIDE event | [`0x70d57e8b`](https://sepolia.uniscan.xyz/tx/0x70d57e8b4c4fd778a93f315e71bb91413a3a973c5891ab734496e9b5c95a1606), [`0xa44ebda2`](https://sepolia.uniscan.xyz/tx/0xa44ebda258de522e21147670ba49618fa4c666bb790c0b24214b0948c87c7a91), [`0x6584071a`](https://sepolia.uniscan.xyz/tx/0x6584071af1c625cf621e525c6ae9fea7cf08f055ac022825e83d3e609745a179), [`0x267a4e05`](https://sepolia.uniscan.xyz/tx/0x267a4e05066c80910107de373b9f5ce0c3eee345dd6f16db958206f70718a653), [`0x6c697e98`](https://sepolia.uniscan.xyz/tx/0x6c697e985c55160d3b8fdc0e2416e3b127a6f6549eccd509b8c1289e134c9386) |
| 2 | LP B withdraws half its aged liquidity; the next buy opens a new block. | R-04 | withheld 9,950.49 ask, 0.00 bid | [`0xd281f8f0`](https://sepolia.uniscan.xyz/tx/0xd281f8f059314398950b43777dc03ee5a7455632c20c21252a09110140f1cf49), [`0x88442f79`](https://sepolia.uniscan.xyz/tx/0x88442f79cf98a3a842942cd880952023961f15fd388450bfa59618eb4090cc23) |
| 3 | A large buy pushes the price past the base book; the next buy pays on the short ask. | C-01, C-03 | surcharge 2.28 on 997.72 net input (ask) | [`0xfcf15d4f`](https://sepolia.uniscan.xyz/tx/0xfcf15d4f52f4e7c976da89412d0a31d9e2fed380df037b6166a0f2f3b40ed339), [`0xf47e2acf`](https://sepolia.uniscan.xyz/tx/0xf47e2acf4628c3a83e993b05c13e57e2ec4fef3f6f040dcb01d6174734c35b6f) |
| 4 | JIT: add, buy and remove in one transaction. | D-03 | surcharge 2.60 on 997.40 net input (ask); young exit: refund 0.00, forfeit 0.00 | [`0xed87de21`](https://sepolia.uniscan.xyz/tx/0xed87de21382a39a9b668ddd0b497f6b0311077a863777cdf979758202aed2b36) |
| 5 | A spoof adds young depth, a buy prices against it, the spoof leaves young. | X-01 | young exit: refund 3.12, forfeit 0.00 | [`0x5b0b7c81`](https://sepolia.uniscan.xyz/tx/0x5b0b7c819433f3723771c0f5b3d02651c5ced46f89d3d30451fb4cfc6ebb01dd), [`0x10845f97`](https://sepolia.uniscan.xyz/tx/0x10845f979cefb391d16791bda13134d5f18b498d412976b3246b2e15a3e02707), [`0x72c9360c`](https://sepolia.uniscan.xyz/tx/0x72c9360c58b73080ea245946e2219516d269046460e310df2c1fc5110f3186ba) |
| 6 | LP B withdraws during the shortfall; both positions settle and claim their windows. | E-04 | withheld 5,159.92 ask, 4,894.59 bid; incentive 123,809.03; incentive 0.00 (voided) | [`0x1d4277ea`](https://sepolia.uniscan.xyz/tx/0x1d4277ea84dbfe4d63eb73034582f8015016bb33257f5146563ce9c6077c7f28), [`0x25fdcf71`](https://sepolia.uniscan.xyz/tx/0x25fdcf71621f9d8d6e46b4649db6a58ff65b277033f259983b90fbcce8b68b19), [`0x978db53d`](https://sepolia.uniscan.xyz/tx/0x978db53d3c3a59feaf8567200a89c50ec88211191d46cd0c2c854969bed05d0e), [`0x93484370`](https://sepolia.uniscan.xyz/tx/0x93484370ce9b36be69723363260141345a4482b98b9b769e72f6058a5652f73f), [`0xc2942fe5`](https://sepolia.uniscan.xyz/tx/0xc2942fe5f0e1ea99767e598331c29c589f61799b35d6a65f92bac3cfb0964c30) |

Decoded from the committed broadcast records (`broadcast/Demo.s.sol/1301/`) by `make report`; every transaction links to the explorer. Amounts are in demo-token units. The same six claims are asserted on a fork of Unichain Sepolia against the live hook by `test/fork/UnichainSepolia.t.sol`.
<!-- report:end demo -->

### The depth bar, live

`dashboard/index.html` draws the depth bar from the hook's live state: priced depth on each side against the curator's target and threshold, red with its rate when a side is short. It is one static file with no build step. Serve the repository root and open it:

```bash
python3 -m http.server 8000   # then open http://localhost:8000/dashboard/
```

### Read the hook yourself

```bash
RPC=https://sepolia.unichain.org
HOOK=0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd
POOL=0xd9fd204ff924fbe01c23c974e84b85204b321fd43478fbfb27870c88a136134e
cast call $HOOK "openOf(bytes32)((uint48,uint24,uint24,uint8,uint160,uint128,uint128,uint128,uint128,uint128,uint128,uint128,uint128))" $POOL --rpc-url $RPC
cast call $HOOK "configOf(bytes32)((uint16,uint16,uint24,uint32,uint16,uint128,uint128,address))" $POOL --rpc-url $RPC
```

`openOf` returns the current block's open: block, bid and ask rate in pips, flags, price, measured depth, priced depth, surcharge and forfeited depth per side.

## How deeply it is tested

Every rule in [docs/SPEC.md](docs/SPEC.md) is a numbered property in [docs/PROPERTIES.md](docs/PROPERTIES.md), and every test is named after the property it checks (`invariant_D01_conservation`, `check_R01_zeroAtOrAboveThreshold`, `testDiff_M01_meterEqualsPoolSwap_ask`). Most properties are checked by more than one engine, each independently: a Foundry handler, a Python reference that shares no code with `src/`, a symbolic prover, and two more fuzzers on the same properties.

```mermaid
flowchart LR
    S[SPEC.md: normative rules] --> P[PROPERTIES.md: numbered properties]
    P --> U[Unit and fuzz]
    P --> I[Stateful invariants]
    P --> X[Differential vs Python reference]
    P --> H[Halmos symbolic]
    P --> CH[Chimera on Echidna and Medusa]
    U & I & X & H & CH --> CI[CI on every push]
```

The diagram, in words: the spec is the source of truth. Each rule becomes a numbered property, and each property is checked by one or more engines, which CI runs on every push to `main`.

### Why this much testing

LOWTIDE moves money on a measurement. Every swap's toll and every LP's payout depend on one number, the exact depth inside the band, so a meter that is slightly off charges the wrong traders and pays the wrong LPs. Five things made ordinary unit tests not enough.

1. **Exactness.** The meter has to equal what the PoolManager itself charges, to the unit, on every book shape: empty stretches, tick boundaries, the band edge. So it is checked against real pool swaps and against an independent Python reference at zero tolerance (M-01).
2. **Adversaries are part of the design.** Spoofers, JIT, churners and split lots are strategies, not inputs. "Spoofing never profits" (X-02) has to hold for any order of actions a fuzzer can find, not only for the examples we thought of.
3. **State lives across blocks.** Withheld depth fades with a 60-block half-life, liquidity stays young for 128 blocks, and payouts settle in pages over many entries. Bugs in state like this only show in long sequences of actions.
4. **Rounding is money.** Every division rounds in a direction fixed by one table (SPEC 13), and per currency the accounting has to balance to the unit with bounded dust (D-01), on every path.
5. **A hook can break a pool.** A revert in a hook can block swaps or trap LP exits, so "the hook never blocks a swap the bare pool accepts" (C-05, with one exception stated in SPEC 14.10) and "a refund never makes a removal revert" (X-05) are properties too.

The threat model ([docs/THREAT_MODEL.md](docs/THREAT_MODEL.md)) lists every attack considered, from same-block spoofs to tick flooding, and names the properties that test each one.

### Each engine, and what it catches that the others miss

| Engine | What it does here | What it catches |
|---|---|---|
| Unit | Named books on a real PoolManager and PositionManager, with expected values taken from the spec's worked numbers (SPEC Appendix B) | The cases we can name, and every worked example in the spec |
| Fuzz | Random inputs across each rule's whole domain | Edge values nobody would pick: dust amounts, extreme prices, tick boundaries |
| Stateful invariants | A handler drives LPs, JIT, single and split spoofers, aged withdrawers, traders, settlers, claimers and a keeper in random order and checks every invariant after every call | Bugs that need a long, specific order of actions across many blocks |
| Differential | The meter, contributions, ghost walk, refunds and ledger against Python references that share no code with `src/` | A formula implemented the same wrong way in the code and in its own tests |
| Symbolic (Halmos) | Every input of the stated width at once, on the pure libraries: band edges, contributions, the rate curve and fee rounding | A proof rather than a sample, for the math the rest stands on |
| Chimera on Echidna and Medusa | The same handler actions and properties under two more fuzzers with different search strategies | Sequences that Foundry's fuzzer is unlikely to generate |
| Fork | The six demo claims against the live hook on a fork of Unichain Sepolia | Differences between the test setup and the real deployed v4 contracts |
| Gas and static analysis | A gas snapshot for every path; Slither, with every finding triaged | Gas regressions and known vulnerability patterns |

### How hard each engine runs

<!-- report:begin depth -->
| Engine | How hard it runs |
|---|---|
| Foundry invariants (deep, CI) | 3 suites (LowtideInvariants, MeterInvariants, OpenInvariants), 1,000 runs of 500 calls: 500,000 handler calls per suite, every invariant checked after each call |
| Foundry fuzz | 1,000 runs per fuzz test, on every push |
| Echidna | 100,000 calls, sequences of 100, on the Chimera properties |
| Medusa | 3,000 s on 4 workers, sequences of 100, on the same properties |
| Halmos | every input of the stated width at once: a proof, not a sample |
| Differential | zero tolerance against independent Python references (`reference/`) |
<!-- report:end depth -->

The same invariant suites also run in every local `forge test`, with shorter sequences. The deep CI profile exists because so much of LOWTIDE's state is about time: a sequence has to run long enough, in blocks, for liquidity to age past 128 blocks and for withdrawn depth to fade through its half-lives, with spoofs, JIT and settlement mixed in, before an ordering bug can show. The invariant fuzzer is coverage-guided (Foundry's corpus mode).

The main invariant handler drives honest LPs, JIT, single and split spoofers, aged withdrawers, traders, settlers, claimers and a keeper against a real PoolManager and PositionManager, and checks every settlement and claim against a brute-force ledger oracle. The same handler actions and properties run on Foundry, Echidna and Medusa through Chimera (`test/recon/`).

### Test functions per engine

<!-- report:begin tests -->
| Engine | Test functions | Command |
|---|---|---|
| Foundry unit | 146 | `forge test` |
| Chimera (Echidna, Medusa, Foundry) | 21 | `make fuzz-all` |
| Halmos | 10 | `make halmos-all` |
| Halmos (deferred, not gating) | 7 | `make halmos-deferred CHECK=...` (by hand) |
| Foundry invariants | 40 | `make invariant` |
| Foundry fuzz | 26 | `forge test` |
| Differential (Python reference) | 10 | `make diff` |

Counted from the test sources by name prefix (`test_`, `testFuzz_`, `invariant_`, `check_`, `property_`, `testDiff_`). CI runs every other engine on every push; the deferred Halmos checks run by hand, and docs/PROPERTIES.md records each result. Mutation testing is not measured (G-02 open, [docs/MUTATION.md](docs/MUTATION.md)).
<!-- report:end tests -->

### Property families

| Family | What it guards | Example properties |
|---|---|---|
| M: the meter | Measured depth equals what the PoolManager would actually charge, at zero tolerance | M-01 meter equals a real pool swap; M-04 contributions never exceed depth; M-08 decline, never guess |
| R: pricing | The rate is a function of priced depth, set at the open | R-03 the rate a swap pays never falls within a block; R-04 aged withdrawals move it by at most the rounding gap (1 pip at realistic targets); R-07 the open is the first call; R-08 re-adds never double count |
| C: collection | Swappers pay exactly the fee, only on the short side | C-01 only the short side pays; C-02 exact amounts; C-05 the hook never blocks a swap the bare pool accepts, except an exact-input swap stopped by its price limit on a short side (SPEC 14.10) |
| D: distribution | Every token is accounted for and paid to the right position | D-01 conservation; D-02 solvency; D-03 JIT earns zero; D-05 earnings equal a brute-force oracle |
| X: exit pricing | Young exits pay back the discount they created; spoofing never profits | X-02 spoofing never profits, within rounding; X-03 aged exits are free; X-06 split spoofs pay jointly |
| E: receipts | Receipts only grow and a consumer can price against them | E-01 monotone; E-02 supplied depth equals the reference; E-04 incentives gated by the receipt |
| S: safety | Permissions, identity, reentrancy, rounding direction | S-02 only `createPool` initializes; S-03 only the owner claims; S-04 every rounding site at its boundary |
| G: budgets | Gas and mutation budgets are published and enforced | G-01 every gas path has a snapshot; G-02 mutation score target |

### How the suite guards against itself

- **No silent passes.** After every run, each invariant suite asserts that it actually exercised what its properties are about, such as swaps, surcharged swaps, adds, removals, block rolls and spoofs. A run that never reached a property fails instead of passing on zeros.
- **An oracle, not the code's own bookkeeping.** Every settlement and claim is checked against a brute-force ledger computed independently inside the test (D-05).
- **Names that lead back to the rule.** Every test carries its property's ID, so `grep -rn "X02" test/` finds every check of "spoofing never profits", and every property in [docs/PROPERTIES.md](docs/PROPERTIES.md) names its tests.
- **Spec first.** Every mechanism change landed as its own `spec:` commit, in this order: SPEC, PROPERTIES, the Python reference, then the code.
- **A fix comes with its attack.** Each bug in the next list was fixed with a test that fails without the fix.
- **What could not be proven is recorded.** Deferred Halmos checks are listed with the fuzz or invariant test that carries each property, and the mutation score is marked not measured, with the reason.

### What review and testing found, and what was fixed

The engines and reviews found real problems, and each was fixed spec first, with a test that fails without the fix.

- **Withheld depth could be inflated by churn** (security review, P6). Removing aged depth and adding it back counted it twice. Fix: every add consumes `W` (SPEC 1.1.22, R-08).
- **The first fix opened a free attack** (security review of that fix). Adding and removing liquidity in one block erased `W` at no cost, letting an aged withdrawal switch the surcharge on. Fix: a young exit gives back what its add consumed (SPEC 1.1.23, R-05); `test_R05_flashAddKeepsWithheld` is the attack.
- **A few dust ticks could stall the young-depth pointer.** Fix: the pointer budgets bitmap words and tick crossings separately (SPEC 1.1.22, X-07); `test_X07_denseWordDoesNotLag` fails under the old count.
- **An incentive window could hide a young exit that paid nothing back.** Fix: receipts count young exits, and `ReceiptGatedIncentives` voids such windows (SPEC 1.1.22, E-04).
- **Slither flagged a reentrancy path in `ReceiptGatedIncentives`.** Fix: both writers are non-reentrant (SPEC 1.1.24); `test_E04_providerCannotReenter` uses a hostile receipt provider.
- **Medusa broke the exact form of R-04** (CI run 46917207242). An aged withdrawal at a band emptied to rounding dust moved the next open's rate from 9,999 to 10,000 pips: a depth of 1 left by rounding up, against a withheld credit floored to 0. The code was right and the property was stated too strongly, so R-04 now states the bound the M-04 gap allows, at most 1 pip at any realistic target (SPEC 1.1.25, 14.19). `test_R04_medusaCounterexample` replays Medusa's call sequence.
- **Echidna exposed a fixture bug** that Foundry's defaults hid: a block number passed as a timestamp deadline.
- **A full anvil rehearsal of the deploy** found two script bugs before anything went on chain: PositionManager deadlines without slack, and gas estimates that missed each block's open.

### What is not proven

- **Mutation score: not measured.** One via-IR rebuild per mutant does not fit CI limits ([docs/MUTATION.md](docs/MUTATION.md), G-02).
- **Seven Halmos checks and `LedgerModel` did not close** on CI (timeouts, or a runner out of memory) and found no counterexample. They run by hand (`.github/workflows/symbolic-deferred.yml`); each property names the fuzz or invariant test that carries it.

## Backtest: how often a 2% band runs short

`reference/backtest/run.py` replays daily exact book readings of mainnet Uniswap v3 pools (`reference/backtest/data/`). For each pool and side the target is that side's own 90-day median depth, the depth a curator would call usual; a reading is short below 75% of it, and the toll follows the SPEC 5.3 ramp with a 1% cap. Readings are daily samples, so the result is a share of sampled blocks, not of every block. `make backtest` regenerates it, and the script fails if the data stops reproducing these numbers.

<!-- report:begin backtest -->
| Group | Readings short | Average toll when short |
|---|---|---|
| Blue chips (8 pools) | 223 of 1,440 (15.5%) | 0.21% |
| Others (15 pools) | 501 of 2,613 (19.2%) | 0.39% |

| Pool | Group | Days with a side short |
|---|---|---|
| ENA/WETH 0.30% | Others | 41 |
| UNI/WETH 0.30% | Others | 41 |
| 1INCH/WETH 1.00% | Others | 40 |
| LDO/WETH 0.30% | Others | 38 |
| WETH/ONDO 0.30% | Others | 35 |
| WETH/USDT 0.30% | Blue chips | 34 |
| WBTC/USDC 0.30% | Blue chips | 32 |
| USDC/WETH 0.05% | Blue chips | 27 |
| AAVE/WETH 0.30% | Others | 26 |
| USDC/WETH 0.30% | Blue chips | 23 |
| USDC/COMP 1.00% | Others | 20 |
| WETH/USDT 0.05% | Blue chips | 18 |
| PEPE/WETH 0.30% | Others | 17 |
| WETH/ENS 0.30% | Others | 17 |
| LINK/WETH 0.30% | Others | 7 |
| WBTC/WETH 0.05% | Blue chips | 7 |
| WBTC/WETH 0.30% | Blue chips | 7 |
| WETH/SPX 0.30% | Others | 5 |
| APE/WETH 0.30% | Others | 0 |
| DAI/WETH 0.30% | Blue chips | 0 |
| MKR/WETH 0.30% | Others | 0 |
| SHIB/WETH 1.00% | Others | 0 |
| WETH/CRV 1.00% | Others | 0 |

Declined walks (zero depth, no toll, not counted): 87 readings.
Naive in-band depth over exact depth, 2% band, p99 over 4,053 readings: 1.5746.
<!-- report:end backtest -->

Two backtest questions are open, because daily readings cannot answer them: the toll collected under routing bounds (volume has no direction and the book is read once a day), and the share paid to liquidity present at the open (positions are not recorded block by block).

## Claims Ledger

Each claim has a property, a commit-pinned permalink to its test, and the command that reruns it. `make report` generates this table from [docs/claims.json](docs/claims.json) and fails if a test is missing or its status does not fit its engine.

<!-- report:begin claims -->
| # | Claim | Property | Status | Evidence | Command |
|---|---|---|---|---|---|
| 1 | Measured depth equals the input the PoolManager itself charges to swap to the band edge, at zero tolerance. | M-01 | fuzzed | [`testDiff_M01_meterEqualsPoolSwap_ask`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/diff/MeterVsPool.t.sol#L57) | `make diff` |
| 2 | Both band edges bracket the open price: proved by Halmos on low, mid and high price ranges, and fuzzed over the whole domain. | M-06 | proved | [`check_M06_edgesBracketPrice_mid`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/symbolic/BandSymbolic.t.sol#L81) | `make halmos` |
| 3 | The rate is zero at or above the threshold and follows the ramp below it: proved by Halmos for every config in the SPEC 2.1 ranges on 16-bit depths, and fuzzed over the whole domain. | R-01 | proved | [`check_R01_zeroAtOrAboveThreshold`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/symbolic/RateSymbolic.t.sol#L41) | `make halmos` |
| 4 | An aged withdrawal does not switch the surcharge on: at the next open, before decay, priced depth moves by less than the M-04 rounding gap, which raises the rate by at most 1 pip at any realistic target (SPEC 14.19). | R-04 | fuzzed | [`invariant_R04_withdrawalNeverRaisesRate`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L193) | `make invariant` |
| 5 | Adding and removing liquidity, even in one block, cannot erase withheld depth. | R-05 | unit | [`test_R05_flashAddKeepsWithheld`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Exit.t.sol#L176) | `forge test --match-test test_R05_flashAddKeepsWithheld` |
| 6 | Only a side whose depth is short of its target pays a surcharge. | C-01 | fuzzed | [`invariant_C01_onlyShortSidePays`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L41) | `make invariant` |
| 7 | Per currency, collected equals claimed plus owed plus pending plus open plus dust, with the dust bounded. | D-01 | fuzzed | [`invariant_D01_conservation`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L92) | `make invariant` |
| 8 | The hook's claims always cover what it owes. | D-02 | fuzzed | [`property_D02_solvency`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/recon/Properties.sol#L120) | `make recon` |
| 9 | Liquidity added and removed within one block earns nothing. | D-03 | fuzzed | [`invariant_D03_presentAtOpen`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L120) | `make invariant` |
| 10 | Every position's earnings equal a brute-force reference over entries and segments. | D-05 | fuzzed | [`invariant_D05_matchesOracle`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L126) | `make invariant` |
| 11 | Spoofing never profits: a spoofer's saving never exceeds what its exit pays back, within one base unit of rounding per swap and per block. | X-02 | fuzzed | [`invariant_X02_spoofNeverProfits`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L154) | `make invariant` |
| 12 | Removing liquidity older than k blocks never pays a refund or a forfeit. | X-03 | fuzzed | [`invariant_X03_agedExitsFree`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L142) | `make invariant` |
| 13 | Every receipt field only grows. | E-01 | fuzzed | [`invariant_E01_receiptsMonotone`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L175) | `make invariant` |
| 14 | ReceiptGatedIncentives pays the formula on a clean window and nothing on a window with a refund, forfeit, shortfall withdrawal or young exit. | E-04 | unit | [`test_E04_gatedByReceipt`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Incentives.t.sol#L76) | `forge test --match-test test_E04_gatedByReceipt` |
| 15 | On a fork of Unichain Sepolia with the real v4 contracts, the demo's incentive step pays LP A and pays LP B nothing. | E-04 | demo | [`test_E04_demoIncentivesGated`](https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/fork/UnichainSepolia.t.sol#L133) | `forge test --match-path test/fork/UnichainSepolia.t.sol` |
| 16 | The mutation score on src/ meets the target. | G-02 | open | none yet | `make mutate` |

Permalinks are pinned to commit `9b3b9b4`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property is defined in [docs/PROPERTIES.md](docs/PROPERTIES.md).
<!-- report:end claims -->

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

## Verify it yourself

```bash
git clone https://github.com/jmakwana0x1/LowTide.git && cd LowTide
make bootstrap                 # pinned dependencies and tools
make build                     # the hook stays under EIP-170
forge test --no-match-path 'test/{diff,fork,recon}/**'       # unit, fuzz and short invariants
FOUNDRY_PROFILE=ci forge test --match-path 'test/invariant/**' # deep invariants
make recon                     # the Chimera properties under Foundry
make diff                      # differential against the Python references
make halmos-all                # symbolic checks
forge test --match-path test/fork/UnichainSepolia.t.sol        # the demo on a fork of Unichain Sepolia
make backtest                  # the shortfall backtest
make gas-check                 # no gas regressions against snapshots/
make report                    # regenerate every table in this README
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
- **What is not proven.** Mutation testing is not measured, because one via-IR rebuild per mutant does not fit CI limits (G-02, [docs/MUTATION.md](docs/MUTATION.md)). Seven Halmos checks and `LedgerModel` time out or run out of memory without a counterexample; each property names the fuzz or invariant test that carries it ([docs/PROPERTIES.md](docs/PROPERTIES.md)). M-01's mainnet fork engine was dropped; the meter is checked by unit, fuzz and differential tests.
- **Known limitations.** Each is stated in [SPEC 14](docs/SPEC.md), unless another section is named. They include the following.
  - The young pointer can lag after a very large price move or a dense tick flood (SPEC 8.3). When it lags, young depth is overstated, the safe direction.
  - A position NFT sold while young carries its seller's claimed earnings.
  - `ReceiptGatedIncentives` has no sponsor withdrawal.
  - A dust swap on a short side creates an entry, which sets the pace at which an incentive budget is spent.
- **Rounding.** Every rounding site follows one table ([SPEC 13](docs/SPEC.md)) and carries a comment naming its direction and row. Each direction is chosen so that no position is ever over-credited and the hook stays solvent (D-01, D-02). Where a site favors takers or removers, SPEC 13 bounds the effect below one pip or one base unit.

## Gas

Measured by `make gas`; `make report` copies the snapshot into this table.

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

## Documents

| Document | What it holds |
|---|---|
| [DEEP_DIVE.md](docs/DEEP_DIVE.md) | The whole project in one file for reviewers and models: formulas with worked numbers, attacks, the demo's money ledger, tests and findings, prior art, limits and judge questions. Tables generated by `make report`. |
| [SPEC.md](docs/SPEC.md) | The mechanism, formulas, permissions, rounding table and known limitations. Normative. |
| [PROPERTIES.md](docs/PROPERTIES.md) | Every rule as a numbered property, with its engines and test names. |
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | Where each part of the spec lives, storage layout, call flows. |
| [TESTING.md](docs/TESTING.md) | The harness: fixtures, books, the invariant handler, each engine. |
| [THREAT_MODEL.md](docs/THREAT_MODEL.md) | Attacks, mitigations, properties, residual risk. |
| [DECISIONS.md](docs/DECISIONS.md) | Architecture decision records. |
| [STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md) | Slither triage. |
| [PRIOR_ART.md](docs/PRIOR_ART.md) | What exists already and what is new here. |
| [MUTATION.md](docs/MUTATION.md) | Why the mutation score is not measured, with the two finished reports. |
| [claims.json](docs/claims.json) | The source of the Claims Ledger above. |
| [PHASES.md](docs/PHASES.md) | The build plan and the gate each phase passed. |

## How this was built

Built by Jay Makwana with AI coding agents working from the written spec, the property catalogue and the phase plan. Every spec change landed as its own `spec:` commit before any code, and every phase closed on a gate run locally and in CI. Agent instructions are in [AGENTS.md](AGENTS.md).