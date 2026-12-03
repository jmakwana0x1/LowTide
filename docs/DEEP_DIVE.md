# LOWTIDE: the deep dive

This is the whole project in one file, written so a judge or a model can read it top to bottom and check every line. The [README](../README.md) is the short tour. This file adds the rest: the mechanism with its formulas and worked numbers, the attacks it was built against, the live demo's money down to the base unit, how it was tested and what testing found, what is new and what is borrowed, who it is for, and what is still open.

Code links are pinned to commit [`9b3b9b4`][commit], the commit CI last passed on. The mechanism is the one in [docs/SPEC.md](SPEC.md) version 1.1.25. The chain of record is Unichain Sepolia (chain id 1301).

## Contents

1. [LOWTIDE in one minute](#1-lowtide-in-one-minute)
2. [The problem, in numbers](#2-the-problem-in-numbers)
3. [The idea, and how it fits the theme](#3-the-idea-and-how-it-fits-the-theme)
4. [How it works](#4-how-it-works)
5. [Built against attackers](#5-built-against-attackers)
6. [Design decisions and the alternatives I rejected](#6-design-decisions-and-the-alternatives-i-rejected)
7. [Live on Unichain Sepolia](#7-live-on-unichain-sepolia)
8. [How it was tested, and what testing found](#8-how-it-was-tested-and-what-testing-found)
9. [What is new and what is borrowed](#9-what-is-new-and-what-is-borrowed)
10. [Who it is for, and the impact](#10-who-it-is-for-and-the-impact)
11. [Known limits and open questions](#11-known-limits-and-open-questions)
12. [The rubric, criterion by criterion](#12-the-rubric-criterion-by-criterion)
13. [Questions a judge would ask](#13-questions-a-judge-would-ask)
14. [Check it yourself](#14-check-it-yourself)
15. [Where everything lives](#15-where-everything-lives)
16. [Glossary](#16-glossary)

## How to read this file

- **Property IDs.** `R-04` names a rule in [docs/PROPERTIES.md](PROPERTIES.md). Tests carry the ID without the dash, so `grep -rn "R04" test/` finds every test of that rule.
- **SPEC sections.** "SPEC 5.3" means section 5.3 of [docs/SPEC.md](SPEC.md). The SPEC is the normative source. This file explains it and adds no mechanism; where the two ever differ, the SPEC wins.
- **Generated tables.** Every table between `<!-- report:begin NAME -->` and `<!-- report:end NAME -->` markers is written by `make report` ([`reference/tools/make_report.py`](../reference/tools/make_report.py)) from the test sources, the gas snapshots, [docs/claims.json](claims.json) and the committed broadcast records of the live demo. No number inside those markers is typed by hand.
- **Diagrams.** Each diagram is Mermaid source, so it renders on GitHub and reads as text. Each one is followed by a line that says the same thing in words.
- **Units.** Rates are in pips: 1,000,000 pips is 100%, so 10,000 pips is 1%. Time is in blocks; a Unichain block is about one second. Amounts are in token units unless marked as base units, and the demo tokens have 18 decimals.
- **Machine-readable copies.** [docs/summary.json](summary.json) (counts, gas, claims, deployments, the demo ledger), [docs/claims.json](claims.json) (the claims ledger) and [llms.txt](../llms.txt).

## 1. LOWTIDE in one minute

LOWTIDE is a Uniswap v4 hook that makes depth near the price the unit of both price and pay. At the first hook call of every block it measures, exactly, how much input it takes to move the price 2% down and 2% up. When one side of that band holds less than three quarters of the depth a curator asked for, swaps that drain that side pay a toll, which the SPEC and the code call the surcharge. The toll rises in a straight line to 1% at an empty side. Each block's toll is paid to the liquidity that was in place when the block opened, by its exact share of the measured depth, so liquidity that arrives after the reading earns nothing. Liquidity that leaves young, within 128 blocks of arriving, keeps nothing it earned and pays back the discount its presence gave traders, so faking depth for one block loses money. Every position keeps an on-chain receipt of the depth it supplied, so other contracts can pay for depth instead of for TVL.

| Field | Value |
|---|---|
| What it is | One Uniswap v4 hook ([`src/LowtideHook.sol`](../src/LowtideHook.sol)), six linked libraries, and one consumer of its receipts ([`src/periphery/ReceiptGatedIncentives.sol`](../src/periphery/ReceiptGatedIncentives.sol)) |
| Hackathon theme | UHI11 Hookathon: Active Management and Curated Liquidity |
| Who configures it | A curator calls `createPool` once per pool. After that nobody can change anything: no owner, no setters, no upgrade, no pause, no oracle, no keeper |
| Defaults | 2% band, toll from 75% of target, 1% cap, withheld depth halves every 60 blocks, liquidity is young for 128 blocks |
| Where it runs | Deployed and verified on Unichain Sepolia; the six demo steps ran on chain ([section 7](#7-live-on-unichain-sepolia)) |
| Specification | [docs/SPEC.md](SPEC.md) 1.1.25, with worked numbers in Appendix B and known limits in section 14 |
| Properties | Eight families, M-01 to G-02, each named by its tests ([section 8.1](#81-spec-first-every-rule-is-a-numbered-property)) |
| Threats | T-01 to T-25 in [docs/THREAT_MODEL.md](THREAT_MODEL.md) |
| Decisions | ADR-001 to ADR-017 in [docs/DECISIONS.md](DECISIONS.md) |
| Built by | Jay Makwana, with AI coding agents, spec first, in gated phases ([docs/PHASES.md](PHASES.md)) |

## 2. The problem, in numbers

### 2.1 TVL is not what a trade gets

A trade never touches TVL. It touches the liquidity near the price. Put a million dollars of liquidity within 2% of the price, and a trade can buy about half of it before the price moves 2%. Spread the same million over every price, and the same 2% move buys about five thousand dollars. Same TVL, about a hundred times apart. This is Uniswap pool math, not a measurement: for a full-range position, moving the price up 2% takes `1 - 1/sqrt(1.02)`, about 0.99%, of the token side, which is roughly 0.49% of the position's value.

### 2.2 Depth itself is usually counted wrong

The common shortcut sums the liquidity in the band and treats it as depth. I measured exact executable depth by walking the real ticks of 23 mainnet Uniswap v3 pools once a day for 90 days. In the worst 1% of readings, the shortcut claimed 1.57 times the depth that was really there. The backtest asserts this ratio every time it runs (`make backtest`, [section 10.3](#103-the-backtest-how-often-a-real-2-band-runs-short)). A toll triggered by the shortcut would stay off exactly when the book is thinnest.

### 2.3 Thin books are common

On the same readings, with each pool's own 90-day median depth as its target, a 2% band ran short (below 75% of target) in 223 of 1,440 readings for blue chips and 501 of 2,613 for the rest: about one reading in six and one in five. `make backtest` fails if the data stop reproducing these counts.

### 2.4 Three failures today

1. **Nobody charges the trades that drain a thin side.** A pool's LP fee is the same whether the band is full or nearly empty.
2. **Nobody pays the liquidity that stays.** Fees and incentives follow liquidity or TVL, not depth at the moment it was scarce.
3. **Anyone can fake depth for the one block that matters.** Add liquidity at the end of a block, trade at the top of the next against the thicker book, and pull it straight out.

LOWTIDE answers each one in turn: a surcharge on the short side, a payout by depth share, and exit pricing that makes faked depth pay back.

## 3. The idea, and how it fits the theme

The idea fits in one line: **price what your liquidity did, not who you are.** The hook never classifies traders, never keeps a list of bad actors and never asks an oracle. It measures the book, and it prices actions by their effect on the book.

| Theme word | What it means in LOWTIDE | Where |
|---|---|---|
| **Curated** | A curator creates the pool and sets one number per side: the depth the pool should hold within the band (`targetBid` in token0, `targetAsk` in token1). The curator keeps no other power. | SPEC 2.1, [`createPool`][hook-create] |
| **Curated, by price** | The pool pays for the liquidity it needs when it needs it: depth that holds during a shortfall earns the toll; depth that arrives after the reading earns nothing; depth that fakes it pays back. | SPEC 7, 8 |
| **Active management** | Every block, with nobody watching, the pool measures its band, prices the shortfall, collects, pays the depth that held, and prices every young exit. | SPEC 3 |
| **Active, for LPs** | Active managers and vaults get a reason to hold depth in the band during stress, and a receipt that proves they did. | SPEC 9, 10 |

## 4. How it works

```mermaid
flowchart TB
    CUR["Curator: an issuer, a DAO or a treasury"] -- "createPool, once" --> H
    LPS["LPs and vaults"] -- "add and remove liquidity" --> PM
    TR["Traders and routers"] -- "swap" --> PM
    PM["Uniswap v4 PoolManager"] -- "hook callbacks" --> H["LowtideHook: no owner, no setters"]
    H -- "surcharges and refunds kept as ERC-6909 claims" --> PM
    LPS -- "settle and claim" --> H
    SP["Sponsor"] -- "fund a budget" --> INC["ReceiptGatedIncentives"]
    LPS -- "register and claimIncentive" --> INC
    INC -- "reads receipts through IDepthReceipt" --> H
    ANY["Anyone"] -- "settle, expire, advancePointer" --> H
```

In words: the curator calls the hook once to create the pool. LPs and traders use the PoolManager as usual, and the PoolManager calls the hook on every swap and liquidity change. The hook keeps surcharges and refunds as ERC-6909 claims on the PoolManager until positions settle and claim. A sponsor's `ReceiptGatedIncentives` pays positions by reading their receipts from the hook. The bookkeeping calls are open to anyone; they change no rate and no distribution, and affect only joint refund shares (SPEC 8.1).

### 4.1 The parameters

A curator fixes these once in `createPool`. `createPool` is permissionless and validates every bound; nothing can change them later (SPEC 2.1, property S-02).

| Name | Default | Bounds | Meaning |
|---|---|---|---|
| `bandBps` | 200 | 50 to 1,000 | Half-width of the band, in basis points: 200 is plus or minus 2% |
| `thresholdBps` | 2,500 | 0 to 9,000 | Shortfall below which the rate is zero: 2,500 means the toll starts below 75% of target |
| `maxRatePips` | 10,000 | 1 to 50,000 | Rate at zero priced depth: 10,000 pips is 1% |
| `halfLifeBlocks` | 60 | 1 to 2^24 | Half-life `H` of withheld depth: about one minute on Unichain |
| `minStayBlocks` | 128 | 1 to 256 | `k`, the age below which liquidity is young: about two minutes on Unichain |
| `targetBid`, `targetAsk` | none | greater than 0 | `T`, the depth each side should hold, in token0 and token1 |
| `curator` | caller | any address | Recorded for receipts and events; holds no privilege |

### 4.2 A block's life

```mermaid
sequenceDiagram
    autonumber
    participant U as Trader or LP
    participant PM as v4 PoolManager
    participant H as LowtideHook
    participant M as BandMeter
    U->>PM: first swap or liquidity change in block b
    PM->>H: beforeSwap, beforeAddLiquidity or beforeRemoveLiquidity
    H->>H: close the last open block q into an entry: w = S x 2^96 / (D - X)
    H->>M: walk the pool's ticks 2% down and 2% up from b's opening price
    M-->>H: exact depth D per side, rounded up per step
    H->>H: priced depth P = D + W(b), rate r per side, stored for all of b
    H-->>PM: on a swap that drains a short side, the surcharge as a return delta, minted to the hook as ERC-6909
    PM->>H: afterSwap: the surcharge S and the volume V are booked for block b
    Note over H: every later call in block b reuses this open: no second walk
    U->>PM: first call of block b+1 closes b and opens b+1
```

In words: the first hook call of a block closes the previous open block into an entry that fixes how its surcharge will be paid, measures the band at this block's opening price, prices each side once for the whole block, and charges swaps that drain a short side. Later calls in the same block reuse that reading ([`_openBlock`][hook-open], [`BlockOpen.open`][open-open]).

Two rules make the reading hard to game. It is taken at the block's open, before any swap of the block, and liquidity added or removed after the open never changes that block's depth or rate (R-07). The rate a swap pays never falls within a block; only a young exit earlier in the block can raise it (R-03).

### 4.3 The meter: exact executable depth

For each side, the meter takes the band edge from the block's opening price with one shared function, [`_bandEdges`][edges], used by the meter, the closed form and every test, and walks the pool's own initialized ticks from the open price to that edge with the same swap math the PoolManager uses ([`BandMeter.walk`][meter-walk]). The result `D` is the input it would take to push the price to the edge: token0 for the bid side, token1 for the ask side.

- **Exact.** `D` equals what the PoolManager itself charges for that swap, to the unit, on fuzzed books with empty stretches and tick boundaries (M-01 against real pool swaps, M-02 against an independent Python reference, at zero tolerance).
- **Rounded against the trader.** Each step rounds up, so measured depth never understates; the gap between `D` and the sum of all positions' contributions is less than the step count plus the positions in the band (M-04).
- **Bounded.** Every walk `createPool` can configure finishes within a fixed step budget, even with every tick in the band initialized (M-03). A walk that cannot be trusted (`anchorMismatch`, `exhausted` or `capped`) is declined: its side charges nothing that block and an event names the reason (M-08).
- **Per position.** `contributionAt` gives each position's share of `D` in closed form, monotone in liquidity and range and zero outside the band (M-05, [`contributionAt`][meter-contrib]). That share is what payouts and refunds use.

### 4.4 Priced depth and the fade

The toll is priced on `P = D + W`, not on `D` alone. `W` is withheld depth: when aged liquidity leaves, its contribution at that block is added to `W`, and `W` decays with half-life `H` ([`Withheld.decay`][withheld-decay], SPEC 5.2):

```latex
W(t) = W_0 \cdot 2^{-t/H}
```

So an LP cannot pull out to switch the toll on and then come back to collect it: the departed depth keeps counting and fades over about a minute. Three rules keep `W` honest:

- **Adds consume it.** An add uses up `W` on both sides by its own contribution, floored at zero, so removing aged liquidity and adding it back never counts the same depth twice (R-08, [`Withheld.consume`][withheld-consume]).
- **Young exits give it back.** A young withdrawal returns exactly what its own add consumed, pro rata and decayed, so add-and-remove in one block cannot erase `W` for free (R-05, [`test_R05_flashAddKeepsWithheld`][test-r05]).
- **Bounded effect of a withdrawal.** An aged withdrawal moves the next open's rate by at most what the M-04 rounding gap allows, which is at most 1 pip at any realistic target (R-04, SPEC 14.19, [section 8.4](#84-what-testing-and-review-found)).

The worked case from SPEC Appendix B.5: target 100,000, real depth 60,000 after an aged withdrawal of 30,000.

```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb, #8a94a6"}}}}%%
xychart-beta
    title "After an aged withdrawal of 30,000, priced depth fades to the real 60,000"
    x-axis "Blocks after the withdrawal" ["0", "30", "60", "90", "120", "150", "180", "210", "240"]
    y-axis "Priced depth and the 75,000 toll line, thousands" 55 --> 95
    line [90, 81.2, 75, 70.6, 67.5, 65.3, 63.8, 62.7, 61.9]
    line [75, 75, 75, 75, 75, 75, 75, 75, 75]
```

In words: priced depth starts at 90,000, crosses the 75,000 toll line after 60 blocks, about a minute, and the rate then rises smoothly. A real departure is priced within minutes; an instant leave-and-collect trick is not.

| Blocks after | `W` | Priced depth | Rate (pips) |
|---|---|---|---|
| 0 | 30,000 | 90,000 | 0 |
| 30 | 21,213 | 81,213 | 0 |
| 60 | 15,000 | 75,000 | 0 |
| 90 | 10,606 | 70,606 | 585 |
| 120 | 7,500 | 67,500 | 1,000 |
| 150 | 5,303 | 65,303 | 1,292 |
| 180 | 3,750 | 63,750 | 1,500 |
| 210 | 2,651 | 62,651 | 1,646 |
| 240 | 1,875 | 61,875 | 1,750 |

The rows at 0, 30, 60, 120 and 180 blocks are SPEC Appendix B.5, printed by `python3 -I reference/spec_examples.py`; the others follow from the same two formulas.

### 4.5 The ramp

With threshold `s0` and maximum rate `rmax`, a side's rate is zero at or above `(1 - s0) x T` and falls on a straight line from `rmax` at zero priced depth (SPEC 5.3, [`RateCurve.rate`][curve-rate]):

```latex
r(P) = \begin{cases} 0 & P \ge (1 - s_0)\,T \\ \left\lfloor r_{max} \cdot \dfrac{(1 - s_0)\,T - P}{(1 - s_0)\,T} \right\rfloor & P < (1 - s_0)\,T \end{cases}
```

```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb, #8a94a6"}}}}%%
xychart-beta
    title "The toll is zero above 75% of target and rises in a straight line to 1%"
    x-axis "Priced depth, % of target" ["0", "5", "10", "15", "20", "25", "30", "35", "40", "45", "50", "55", "60", "65", "70", "75", "80", "85", "90", "95", "100"]
    y-axis "Rate, pips (10,000 = 1%)" 0 --> 10000
    line [10000, 9333, 8666, 8000, 7333, 6666, 6000, 5333, 4666, 4000, 3333, 2666, 2000, 1333, 666, 0, 0, 0, 0, 0, 0]
```

In words: at the defaults, a side at or above 75% of its target pays nothing; below that, each lost percent of target adds about 133 pips, up to 10,000 pips (1%) at an empty side. SPEC Appendix B.1 checks the points 75,000, 67,500, 60,000, 30,000 and 0 against a target of 100,000: 0, 1,000, 2,000, 6,000 and 10,000 pips (R-01 proved by Halmos for every config in the SPEC 2.1 ranges on 16-bit depths; R-02, fuzzed, for the shape).

Only the side being drained pays. A swap that refills a short side pays nothing extra, and the pool's LP fee never changes: the surcharge sits on top of it.

### 4.6 Collection

The surcharge is charged in the swap's input currency and kept as ERC-6909 claims on the PoolManager, so no token leaves the PoolManager until a position claims (SPEC 6, [`feeExactIn`][curve-in], [`feeExactOut`][curve-out]):

- **Exact input.** `fee = ceil(A x r / (1,000,000 + r))`, taken in `beforeSwap` as a return delta, so the pool swaps the rest. SPEC Appendix B.2: a gross input of 10,020 at 2,000 pips pays 20, and 10,000 reaches the pool.
- **Exact output.** `fee = ceil(N x r / 1,000,000)` on the net input `N`, added in `afterSwap`. B.2: a net input of 10,000 at 2,000 pips pays 20, and the swapper pays 10,020.
- **Never a blocked trade.** A fee that would consume the whole input is waived and the swap succeeds (C-04). Any swap the bare pool accepts succeeds through the hook, with one documented exception (C-05, SPEC 14.10).

### 4.7 Distribution: paid by depth share, JIT earns zero

When block `q` closes, its surcharge `S` becomes an entry with rate `w = S x 2^96 / (D - X)`, where `X` is depth forfeited by young exits in that block ([`EntryLog.entryRate`][entry-rate]). A position that was present at `q`'s open earns `floor(c x w / 2^96)`, where `c` is its contribution at that open ([`PositionLedger.earning`][ledger-earning]). Settlement walks the entries since the position last settled, in pages, and anyone can call it; only the owner can claim ([`settle`][hook-settle], [`claim`][hook-claim]).

- **Worked numbers, SPEC Appendix B.3.** `S = 20`, `D = 60,000`: position A with 40,000 earns 13, position B with 20,000 earns 6, and 1 unit of rounding dust stays in the hook.
- **Proportional.** Two positions present at an open earn in the ratio of their contributions, within one unit (D-04). The live demo pays 4 to 1 for liquidity of 4 to 1 ([section 7.3](#73-the-demos-money-down-to-the-base-unit)).
- **JIT earns zero.** Liquidity added after a block's open has no contribution at that open, so it earns nothing from that block (D-03, [`test_D03_jitEarnsNothing`][test-d03]).
- **Conserved.** Per currency, `collected = claimed + owed + pending + open + dust`, with the dust bounded per entry (D-01), and the hook's ERC-6909 balance always covers what it owes (D-02). Every settlement is checked against an independent brute-force ledger inside the tests (D-05).

### 4.8 Exit pricing: fakes pay it back

Every add creates a lot with its add block. A lot is young for `k` blocks (128 by default). Removing young liquidity is priced by what that liquidity did while it was present (SPEC 8, [`ExitPricing.priceExit`][exit-price]):

- **Refund.** For every block the young lot was present at the open, the hook prices the discount it gave: that block's volume times the rate without its depth, `r(P - c)`, less the surcharge the volume actually paid (ADR-009, [`_refundTerm`][exit-term]). The refund is taken from the withdrawal and added to the surcharge pot of the block the liquidity leaves in, so it is paid to the liquidity present at that block's open (SPEC 8.3).
- **Forfeit.** The lot keeps nothing it earned while young (X-04).
- **Splitting does not help.** Lots present at the same open owe a joint discount `J`, computed as if all young liquidity in the band were absent, and each lot pays at least its share of `J`, rounded up. The young liquidity is tracked in a ghost book of ticks so the joint term costs one walk, not one walk per lot (X-06, [`GhostBook.walkYoung`][ghost-walk]).
- **Capped by what it withdraws.** A refund never takes more than the withdrawal's principal in each currency (X-05), and it is converted at the block's open price, rounded against the remover.
- **Aged exits are free.** Liquidity older than `k` blocks never pays a refund or a forfeit (X-03).

```mermaid
stateDiagram-v2
    state "Young lot" as Young
    state "Aged lot" as Aged
    state "Young exit" as YoungExit
    state "Aged exit" as AgedExit
    [*] --> Young: add in block a
    Young --> Aged: k blocks pass, 128 by default
    Young --> YoungExit: removed before block a + k
    Aged --> AgedExit: removed
    YoungExit --> [*]: refund, forfeit, W given back
    AgedExit --> [*]: free, its depth joins W
```

In words: every lot starts young and turns aged after `k` blocks. A young exit refunds the discount it gave, forfeits what it earned while young, and gives back the withheld depth its add consumed. An aged exit pays nothing, and its contribution joins `W` and keeps counting while it fades.

The spoof from SPEC Appendix B.4 and B.6: real depth 60,000 against a target of 100,000 (rate 2,000 pips without the spoof), a spoof of 30,000 that takes the rate to 0, the spoofer's own volume 40,000 and others' 10,000.

```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb, #c2410c"}}}}%%
xychart-beta
    title "The refund (bars) never falls below the 80 the spoof saved (line)"
    x-axis ["One lot", "Two lots", "Three lots"]
    y-axis "Token units" 0 --> 120
    bar [100, 100, 102]
    line [80, 80, 80]
```

In words: the spoofer saves 80 on its own trades and pays back 100, the discount it gave every trader, so it loses 20. Split into two lots of 15,000 it pays 50 each, 100 in all; split into three lots of 10,000 it pays 34 each, 102 in all. Splitting never lowers what it pays back. `python3 -I reference/spec_examples.py` prints all three cases.

The invariant behind this is X-02: for any sequence, a spoofer's surcharge saved never exceeds its refund plus forfeit plus a bounded rounding allowance, checked by deep Foundry invariants, Echidna and Medusa ([`invariant_X02_spoofNeverProfits`][test-x02]).

### 4.9 Receipts, and paying for depth instead of TVL

Every position has a cumulative receipt that only grows (E-01): depth supplied per side, summed over the entries it was present for (E-02), and what it added or withdrew while a side was short (E-03). [`receiptOf`][hook-receipt] returns it through `IDepthReceipt`, so any contract can pay on it (SPEC 9).

[`ReceiptGatedIncentives`][inc-claim] is the first consumer (SPEC 10). A sponsor funds a budget and a rate per unit of depth supplied on each side; a position registers and later claims for the depth its settled receipt shows it supplied. A window that saw a refund, a forfeit, a withdrawal during a shortfall or a young exit pays zero, and payment goes only to the position's owner, never twice and never beyond the budget (E-04). In the demo, LP A stayed through the shortfall and was paid; LP B withdrew during it and its window paid zero ([section 7.2](#72-the-six-steps-on-chain)).

### 4.10 Rounding and safety

- **Every rounding site follows one table.** Depth rounds up, earnings round down, and the joint refund share and the refund conversion round up against the remover; where a site favors takers or removers, SPEC 13 bounds the effect below one pip or one base unit (SPEC 13, S-04).
- **No admin surface.** No owner, no setters, no upgrade path, no pause, no oracle and no keeper. `createPool` is the only configuration call, and it is permissionless (S-02). The bookkeeping calls `expire` and `advancePointer` are permissionless too; they never change a rate or the distribution, and affect only joint refund shares (SPEC 8.1).
- **Bound to the hook.** A pool cannot be initialized directly; it must come through `createPool` with a stored config (S-02). The hook's address is mined for its permission flags, and removing any flag breaks a named test (S-01).
- **Size.** Six linked libraries keep the hook under the EIP-170 contract size limit (ADR-016).

## 5. Built against attackers

[docs/THREAT_MODEL.md](THREAT_MODEL.md) lists 25 threats, each with a mitigation, the property that guards it where one exists, and what is left. The ones a judge will think of first:

| Attack | What stops it | Property |
|---|---|---|
| Fake depth for one block to dodge the toll | Young exit refunds the discount and forfeits earnings | X-01, X-02 |
| Split the fake across lots or owners | Joint discount over the ghost book; each lot pays at least its share | X-06 |
| JIT liquidity to skim the toll | Paid only to liquidity present at the open | D-03 |
| Pull liquidity to switch the toll on, then return | Withheld depth keeps the departed depth counted, fading over `H` | R-04, R-08 |
| Re-add to count the same depth twice | Adds consume `W` | R-08 |
| Add and remove in one block to erase `W` | Young exits give back what their add consumed | R-05 |
| Move the reading inside a block | One reading at the open; later liquidity changes do not count | R-03, R-07 |
| Inflate `amountSpecified` to dodge the fee | The fee's base `A` is capped at `2^128 - 1`, not waived, so the fee fits the hook's `int128` delta | SPEC 6.1, C-02 |
| Bloat the young-lot queue to slow exits | Paged expiry, permissionless `expire`; budgets per open | X-07, G-01 |
| Reenter through a receipt consumer | Non-reentrant writers; a hostile provider test | E-04 |
| Squat a canonical pool with a bad config | Config bounds; the risk is documented | S-02, SPEC 14.9 |

The property-to-threat map at the end of [docs/PROPERTIES.md](PROPERTIES.md) ties each threat that has a property to the properties that guard it.

## 6. Design decisions and the alternatives I rejected

Each row is a decision record in [docs/DECISIONS.md](DECISIONS.md), with its context, the decision and its consequences.

| ADR | Decision | Why | Instead of |
|---|---|---|---|
| ADR-002 | Measure at the first hook call of the block, of any kind | Measuring at the first swap would let a trader add liquidity earlier in the block, swap free and withdraw; now same-block liquidity never affects a block's rate or payouts | Measuring at the first swap |
| ADR-003 | A 2% band with a fixed step budget, enforced at registration | Naive in-band sums overstate executable depth by up to 1.575 times at the 99th percentile at this width, so the exact meter matters; an unbounded walk is a gas risk and a capped one a correctness risk | An unbounded walk, or a capped one that guesses |
| ADR-004 | Priced depth is measured depth plus withheld depth that decays | If withdrawals could switch the surcharge on, LPs could manufacture scarcity and be paid for it; a 60-block half-life prices a real departure within a minute | No memory of withdrawals; a longer half-life |
| ADR-005 | A directional linear ramp | StableSurge's production shape, on a new input; arbitrage that restores depth is never charged | Charging both directions |
| ADR-006 | Collect through return deltas into ERC-6909, never through the LP fee | The LP fee pays whoever is in range at execution, which is what JIT optimizes for, and cannot be split by depth contribution | Raising the LP fee dynamically |
| ADR-007 | An entry per surcharged block, settled by paged pulls | No swap ever pays for distribution, and no attacker can push one block's bookkeeping past the gas limit | A moving-band accumulator (kept as a stretch goal that must equal the entry list) |
| ADR-008 | Liquidity earns a block only if it was there at the open | Payouts use the same liquidity the rate was computed from; JIT earns zero by construction | Paying whoever is in range at each swap |
| ADR-009 | Young exits refund the discount they created and forfeit what they earned | Liquidity can sit across one block boundary for under a second; the refund covers every taker's discount, so spoofing never profits | A flat early-exit penalty |
| ADR-015 | Young exits refund at least their share of the joint discount | A per-lot counterfactual can be split so each lot's refund is zero; the ghost book prices all young liquidity together | Pricing each lot alone |
| ADR-010 | Receipts are cumulative, settled and composable | A receipt that needs an off-chain script to trust is not a primitive | Incentives built into the hook |
| ADR-011 | No oracles, no keepers, no off-chain inputs | Every input is the pool's own state or the hook's own records; nothing to trust, nothing to feed | An oracle or a keeper network |
| ADR-016 | The meter walk and settlement are linked libraries | The hook fits the EIP-170 size limit at full optimization without giving up exactness | Lowering the optimizer setting, which left no room for exit pricing |

## 7. Live on Unichain Sepolia

### 7.1 Addresses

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

### 7.2 The six steps on chain

The demo runs six steps against the live hook with real transactions: a healthy baseline, an aged withdrawal that does not switch the toll on, a big buy that drains the ask side so the next buy pays, a JIT round trip that earns nothing, a spoof that skips the toll and pays it back, and an LP that leaves during the shortfall and loses its incentive window.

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

The same six claims are asserted against the live hook on a fork of Unichain Sepolia by [`test/fork/UnichainSepolia.t.sol`][fork-tests]: `test_R01_demoBaselineHealthy`, `test_R04_demoWithdrawalDoesNotSwitchOn`, `test_C01_demoShortAskPays`, `test_D03_demoJitEarnsNothing`, `test_X01_demoSpoofRefunds` and `test_E04_demoIncentivesGated` (`forge test --match-path test/fork/UnichainSepolia.t.sol`).

### 7.3 The demo's money, down to the base unit

Everything the hook took in during the demo, against everything it settled to the two LPs. LP A added liquidity 4e24 over ticks -6,000 to 6,000; LP B added 2e24 over 0 to 6,000 and withdrew half in step 2, so both covered the ask band with liquidity in the ratio 4 to 1 when the toll was collected ([`script/DemoSteps.sol`](../script/DemoSteps.sol)).

<!-- report:begin demo-ledger -->
| Flow | Step | Block | Token 1 (tokens) | Token 1 (base units) |
|---|---|---|---|---|
| Surcharge on an ask-side swap | 3 | 69,362,769 | 2.2818 | 2,281,781,565,559,565,275 |
| Surcharge on an ask-side swap | 4 | 69,362,811 | 2.6002 | 2,600,221,223,270,932,679 |
| Young-exit refund | 5 | 69,362,861 | 3.1208 | 3,120,768,142,127,815,629 |
| **Into the hook** | | | 8.0028 | 8,002,770,930,958,313,583 |
| Settled to LP A | 6 | 69,362,910 | 6.4022 | 6,402,216,744,766,650,865 |
| Settled to LP B | 6 | 69,362,913 | 1.6006 | 1,600,554,186,191,662,714 |
| **Out to positions** | | | 8.0028 | 8,002,770,930,958,313,579 |
| Rounding dust left in the hook (D-01) | | | | 4 |

LP A received 4.0000 times what LP B received (6,402,216,744,766,650,865 to 1,600,554,186,191,662,714 base units).

```mermaid
flowchart LR
    I0["Surcharge on an ask-side swap, step 3<br/>2.2818"] --> H
    I1["Surcharge on an ask-side swap, step 4<br/>2.6002"] --> H
    I2["Young-exit refund, step 5<br/>3.1208"] --> H
    H(("Hook ledger<br/>8.0028 in<br/>8.0028 out"))
    H --> O0["Settled to LP A<br/>6.4022"]
    H --> O1["Settled to LP B<br/>1.6006"]
    H -.-> D["4 base units of dust<br/>stay in the hook"]
```

Decoded by `make report` from the `Surcharged`, `ExitPriced` and `Settled` events in `broadcast/Demo.s.sol/1301/`. Settled amounts are owed to the position until it calls `claim`.
<!-- report:end demo-ledger -->

In words: two surcharges and one young-exit refund went in, the two LPs were credited the same total to the fourth decimal and in the ratio of their liquidity, and the hook kept only rounding dust, as property D-01 allows.

## 8. How it was tested, and what testing found

It moves money on a measurement, so I tested it like it does. Most of the time on this project went here.

### 8.1 Spec first: every rule is a numbered property

Every rule went into [docs/SPEC.md](SPEC.md) first, then into [docs/PROPERTIES.md](PROPERTIES.md) as a numbered property, then into the Python reference, and only then into the code. Every mechanism change landed as its own `spec:` commit in that order.

<!-- report:begin properties -->
| Family | What it guards | Where in the SPEC | Properties | IDs |
|---|---|---|---|---|
| M | the meter | SPEC 4 | 8 | M-01 to M-08 |
| R | pricing | SPEC 5 | 8 | R-01 to R-08 |
| C | collection | SPEC 6 | 5 | C-01 to C-05 |
| D | distribution | SPEC 7 | 7 | D-01 to D-07 |
| X | exit pricing | SPEC 8 | 7 | X-01 to X-07 |
| E | receipts | SPEC 9, 10 | 4 | E-01 to E-04 |
| S | safety | SPEC 2.3, 7.4, 11, 13 | 5 | S-01 to S-05 |
| G | budgets | ARCHITECTURE 5 | 2 | G-01 to G-02 |
| | **Total** | | **46** | |

```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb"}}}}%%
xychart-beta horizontal
    title "46 numbered properties, by family"
    x-axis ["M meter", "R pricing", "C collection", "D distribution", "X exit pricing", "E receipts", "S safety", "G budgets"]
    y-axis "Properties" 0 --> 10
    bar [8, 8, 5, 7, 7, 4, 5, 2]
```

Counted by `make report` from the rows of [docs/PROPERTIES.md](PROPERTIES.md); D-05b is a stretch goal and not counted.
<!-- report:end properties -->

### 8.2 Several engines on every property

Every test is named after the property it checks, and each property is attacked by more than one independent engine: unit tests, fuzzing, deep stateful invariants, a differential check against an independent Python model at zero tolerance, symbolic proofs with Halmos, the same properties under Echidna and Medusa through Chimera, and a fork test against the live hook.

<!-- report:begin tests-chart -->
```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb"}}}}%%
xychart-beta horizontal
    title "260 test functions, by engine"
    x-axis ["Unit", "Fuzz", "Invariants", "Chimera", "Halmos", "Halmos, by hand", "Differential"]
    y-axis "Test functions" 0 --> 160
    bar [146, 26, 40, 21, 10, 7, 10]
```
<!-- report:end tests-chart -->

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

Counted from the test sources by name prefix (`test_`, `testFuzz_`, `invariant_`, `check_`, `property_`, `testDiff_`). CI runs every other engine on every push; the deferred Halmos checks run by hand, and docs/PROPERTIES.md records each result. Mutation testing is not measured (G-02 open, [docs/MUTATION.md](MUTATION.md)).
<!-- report:end tests -->

How hard each engine runs, read from the configs CI uses:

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

Three habits keep the tests honest. After every run, each invariant suite asserts that it actually exercised what its properties are about, so a run that never reached a property fails instead of passing quietly. Settlements are checked against a brute-force ledger computed inside the test, not against the code's own bookkeeping (D-05). And each bug fix comes with the attack itself as a test that fails without the fix.

### 8.3 CI

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on every push that touches code: formatting, build and the unit and fuzz suites; gas snapshots that fail on any change; the differential suite; the gating Halmos proofs; Slither, gated at medium (ADR-017, triage in [docs/STATIC_ANALYSIS.md](STATIC_ANALYSIS.md)); the deep invariant suites; and Echidna with Medusa. All of it passed on commit `9b3b9b4`.

### 8.4 What testing and review found

```mermaid
flowchart TD
    A["Security review, phase P6: removing aged depth and adding it back counted W twice"] --> B["Fix, SPEC 1.1.22: every add consumes W, property R-08"]
    B --> C["Review of that fix: add and remove in one block erased W for free"]
    C --> D["Fix, SPEC 1.1.23: a young exit gives back what its add consumed, property R-05"]
    D --> E["CI run 46917207242, Medusa: an aged exit at an emptied band moved the rate by 1 pip"]
    E --> F["SPEC 1.1.25: R-04 is bounded by the M-04 gap, and Medusa's call sequence is kept as a test"]
```

In words: a review found a way to count withheld depth twice; the fix had a hole of its own, found by reviewing the fix; and Medusa then found a one-pip rounding corner in the property that guards withdrawals. Each one went into the SPEC first and became a test.

| Finding | Found by | Fix | Test that fails without it |
|---|---|---|---|
| Withheld depth inflated by churn | Security review, P6 | Adds consume `W` (SPEC 1.1.22) | R-08 tests |
| The first fix opened a free attack | Review of that fix | Young exits give back what their add consumed (SPEC 1.1.23) | [`test_R05_flashAddKeepsWithheld`][test-r05] |
| Dust ticks could stall the young-depth pointer | P6 hardening | Separate budgets for bitmap words and tick crossings (SPEC 1.1.22) | [`test_X07_denseWordDoesNotLag`][test-x07] |
| An incentive window could hide a young exit | P6 hardening | Receipts count young exits; windows are voided (SPEC 1.1.22) | E-04 tests |
| Reentrancy path in `ReceiptGatedIncentives` | Slither | Both writers non-reentrant (SPEC 1.1.24) | [`test_E04_providerCannotReenter`][test-e04] |
| A block number passed as a timestamp deadline in a test fixture, which Foundry's defaults hid | Echidna | Fixture corrected | The Chimera suite |
| PositionManager deadlines without slack, and gas estimates that missed each block's open | A full anvil rehearsal of the deploy | Both script bugs fixed before anything went on chain | The rehearsal itself |
| An aged withdrawal at an emptied band raised the rate by 1 pip, breaking the exact form of R-04 | Medusa, CI run 46917207242 | R-04 bounded by the M-04 gap: at most 1 pip at any realistic target (SPEC 1.1.25, 14.19) | [`test_R04_medusaCounterexample`][test-medusa], [`test_R04_emptiedBandMovesOnePip`][test-r04-pip] |

The last row is the honest kind of finding. A depth of 1 base unit left by rounding up, against a withheld credit floored to 0, moved the rate from 9,999 to 10,000 pips. One pip is a ten-thousandth of a percent. The code was right and the property was stated too strongly, so the project rule applied: stop, explain, and fix the statement in the SPEC first. R-04 now states the bound that rounding allows, and Medusa's exact call sequence replays as a regression test.

### 8.5 What is not proven

- **Mutation score: not measured** (G-02 open). In the two files that finished, every compiled mutant timed out after a via-IR rebuild, and the other eight were cancelled, so none was judged; the next step is sampling mutants per file ([docs/MUTATION.md](MUTATION.md)).
- **Some Halmos checks are deferred.** They run by hand and do not gate CI, and the tests table above counts them separately; each names the fuzz or invariant test that carries its property meanwhile ([docs/TESTING.md](TESTING.md)).
- **Slither findings are triaged one by one,** each fixed, suppressed on one named function with a reason, or accepted ([docs/STATIC_ANALYSIS.md](STATIC_ANALYSIS.md)).

### 8.6 The claims ledger

Every claim the README makes has a property, a pinned test and a command. [docs/claims.json](claims.json) is the source; `make report` renders it and fails if a claim's test is missing or its status does not fit the test's engine.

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

Permalinks are pinned to commit `9b3b9b4`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property is defined in [docs/PROPERTIES.md](PROPERTIES.md).
<!-- report:end claims -->

### 8.7 What it costs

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

## 9. What is new and what is borrowed

### 9.1 Four parts not found in the sources surveyed

1. **Exact executable depth as the trigger.** The toll fires on measured band depth plus withheld depth against a target. No directory entry measures depth inside a price band.
2. **Depth share as the payout weight.** Each block's toll goes to the liquidity present at that block's open, pro rata to its exact contribution to the short side.
3. **Counterfactual exit pricing.** A young exit refunds the rate discount its presence created, computed from stored block records and jointly across lots. Penalties on young liquidity exist; pricing the effect does not.
4. **A stress-conditioned, composable receipt.** Per position: depth supplied while a side was short, withdrawals during shortfalls, earnings, refunds and forfeits, readable by contracts.

### 9.2 How I checked

I checked all 765 entries of the Atrium UHI Hook Directory export, UHI1 to UHI10, plus the UHI11 repositories I could find and production systems including Balancer v3, Bunni v2, OpenZeppelin's hooks library and Merkl, on 27 November 2026. "Not found" means not found in those sources ([docs/PRIOR_ART.md](PRIOR_ART.md); the scan is [`reference/prior_art_scan.py`](../reference/prior_art_scan.py)). The dynamic fee hooks there react to volatility, price movement, trade size, token balances or a pool's total liquidity. None measures executable depth inside a price band.

### 9.3 What I built on

| Idea | Where it comes from |
|---|---|
| Anchoring to the block's open | OpenZeppelin `AntiSandwichHook` and others |
| The directional linear surge shape | Balancer v3 StableSurge (ADR-005) |
| Directional fees in general | Alex Nezlobin's proposal |
| Hook fees minted as ERC-6909 claims | OpenZeppelin `BaseDynamicAfterFee` (ADR-006) |
| Penalties on short-lived liquidity | OpenZeppelin `LiquidityPenaltyHook`, sentry |
| Paying LPs who stay | LOYAL, DepthBond |
| Pricing a counterfactual from the block-open price | My previous project, HYDRA (UHI10); LOWTIDE applies it to a different quantity |
| The tick-walk meter and the closed-form contribution | Ported from my own earlier code at a pinned commit, cited in [docs/SPEC.md](SPEC.md) section 4 |

Every neighbour and how LOWTIDE differs from it is in [docs/PRIOR_ART.md](PRIOR_ART.md). Credit is part of the claim: the four parts in 9.1 are new because these are not.

## 10. Who it is for, and the impact

### 10.1 Who uses it, and how

| Who | What they do | What they get |
|---|---|---|
| A curator: a token issuer, a DAO or a treasury | Calls `createPool` once with a target per side | A pool that pays for depth when it is scarce, with nothing to run afterwards |
| Passive LPs | Provide liquidity as usual through the PositionManager | The toll from every short block they stayed through, by depth share |
| Active managers and vaults | Hold depth in the band during stress | Higher pay exactly when holding is hardest, and a receipt that proves it |
| Traders | Swap as usual | No toll while the book is healthy; a priced, predictable toll only on the side they drain |
| Sponsors and incentive programs | Fund `ReceiptGatedIncentives` or read `IDepthReceipt` | Incentives paid for depth supplied under stress instead of for TVL, voided for liquidity that left during it |

### 10.2 Integration in four calls

1. **Create the pool.** `createPool(key, sqrtPriceX96, cfg)` with the hook in the key and a static LP fee ([`createPool`][hook-create], S-02).
2. **Provide and swap as usual.** Through the v4 PositionManager and any router; the hook runs inside the PoolManager's callbacks.
3. **Settle and claim.** `settle(poolId, positionKey, maxEntries)` is permissionless and paged; `claim(poolId, positionKey, to, maxEntries)` pays the owner ([`settle`][hook-settle], [`claim`][hook-claim]).
4. **Pay on receipts.** Read `receiptOf(poolId, positionKey)` through `IDepthReceipt`, or deploy `ReceiptGatedIncentives` with a budget and a rate per unit of depth ([`register`][inc-register], [`claimIncentive`][inc-claim]).

### 10.3 The backtest: how often a real 2% band runs short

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

### 10.4 Where the money comes from, honestly

On pools with competing venues, aggregators route the thin side's flow elsewhere while the toll is on; there the toll mostly protects the depth that is left rather than collecting revenue (SPEC 14.3). Revenue is a primary-venue story: issuer-curated pools, launches, and pairs whose main market is the curated pool. A hook is part of the `PoolKey`, so existing pools cannot adopt LOWTIDE; new pools can (SPEC 14.6).

## 11. Known limits and open questions

SPEC 14 lists every known limit, from 14.1 to 14.19. These are the ones that matter most for judging.

| SPEC 14 | Limit | Why it is acceptable, or what would fix it |
|---|---|---|
| 14.1 | `W` is a scalar at the withdrawal's open price and does not follow the price; for about `H` blocks a swap-caused shortfall up to the decayed `W` is not priced | `W` only has to stop the instant leave-and-surcharge trick; a ghost book that follows the price would close the window at a walk per open |
| 14.3 | Aggregators route around the toll on contested pairs | The toll then protects remaining depth; revenue is a primary-venue story |
| 14.4 | The rate is fixed per block | By design: one reading per block is what makes it hard to game |
| 14.6 | Existing pools cannot adopt it | A hook is part of the `PoolKey` |
| 14.8 | Settlement reads one entry per surcharged block since the last settle | Paged; Appendix A sketches an accelerator |
| 14.9 | The first `createPool` caller fixes a key's config | Within SPEC 2.1 bounds; a curator can use another fee or spacing |
| 14.10 | An exact-input swap stopped by its price limit pays on its full input | v4 gives no input delta after an exact-input swap; documented under C-05 |
| 14.19 | An aged withdrawal can move the next rate by what the M-04 gap allows | At most 1 pip at realistic targets; found by Medusa ([section 8.4](#84-what-testing-and-review-found)) |

Open, and said so: the backtest cannot measure the toll collected under routing or the share paid to liquidity present at the open, because its readings are daily and positions are not block by block. The mutation score is not measured yet.

## 12. The rubric, criterion by criterion

| Criterion | Weight | Strongest evidence | Where |
|---|---|---|---|
| Original idea | 30% | Depth becomes the unit of price and pay; four parts not found in 765 directory entries or the production systems surveyed; exits priced by what liquidity did, with no classifier | Sections 3, 4.8, 9 |
| Unique execution | 25% | An exact tick-walk meter equal to the PoolManager to the unit; one reading per block; withheld depth with a half-life; joint counterfactual refunds over a ghost book; every rule a numbered property attacked by several engines | Sections 4, 6, 8 |
| Impact | 20% | Thin books are common on real pools; curators, LPs, vaults and sponsors each get something concrete; receipts let anyone pay for depth instead of TVL | Sections 2, 10 |
| Functionality | 15% | Deployed and verified; six demo steps on chain; the demo's money balances to rounding dust; the same claims re-asserted on a fork; CI green | Sections 7, 8 |
| Presentation | 10% | The README tour, this file, generated tables, a claims ledger with commands, diagrams that read as text | README, this file |

## 13. Questions a judge would ask

**Doesn't a toll just push volume to other pools?**
On contested pairs, partly, and the SPEC says so (14.3). Then the toll protects the depth that is left. The toll is zero while a side holds 75% of its target, so a healthy pool trades exactly as before. Revenue matters most on issuer-curated and primary-venue pools.

**What if the curator sets a silly target?**
A target far too high makes the toll fire often and pays LPs more, which draws depth; far too low and the toll never fires. Either way the curator cannot change it later or take anything: the curator has no privilege (SPEC 2.1).

**Why not an oracle or a TWAP?**
The thing being priced is the pool's own book at this block's open. The pool itself is the most exact source of that, and reading it costs no trust.

**Can a searcher move the reading?**
No. It is taken at the first hook call of the block, at the opening price, and liquidity changes after it do not count for that block (R-07). Liquidity added just before the block, to look deep at the reading, is young: if it leaves within 128 blocks it pays back the discount it gave (X-01, X-02).

**Does an honest LP ever pay?**
Only if it leaves young. Aged exits are free (X-03), and a young exit pays the larger of the discount its presence gave and its share of the joint discount of all young liquidity, and forfeits what it earned while young. Short-lived liquidity is the cost of the protection, and the SPEC lists the edge cases (14.12, 14.13, 14.18).

**Does this break routers or the PositionManager?**
No. Any swap the bare pool accepts succeeds through the hook except the one SPEC 14.10 case (C-05), a fee that would consume the whole input is waived (C-04), and a neutral round trip matches a hookless pool exactly (S-01, `test_S01_neutralRoundTripMatchesHooklessPool`).

**What happens when a side is empty?**
The walk is declined or `D` is zero. A declined walk charges nothing that block (M-08). Surcharge collected while a side's exact depth was zero carries to the next exact open (SPEC 14.11).

**How much gas does it add?**
See [section 8.7](#87-what-it-costs). The walk is bounded by a step budget fixed at `createPool` (M-03, G-01), and only the first call of a block walks.

**Is any of this proven, or only tested?**
Both, and the difference is labelled. The rate curve and the band edges are proved by Halmos over stated widths; conservation, spoof economics and payouts are fuzzed by several engines; the meter is checked against the PoolManager at zero tolerance. Each claim's status is in the claims ledger ([section 8.6](#86-the-claims-ledger)).

**Who wrote it?**
Jay Makwana, with AI coding agents working from the SPEC, the properties and the project rules in the repository ([AGENTS.md](../AGENTS.md)). The README's "How this was built" section describes the process.

## 14. Check it yourself

| What | Command | What you should see |
|---|---|---|
| Build and run the unit and fuzz suites | `make build && make test` | All pass |
| The meter against real pool swaps and the Python model | `make diff` | All pass at zero tolerance |
| Deep invariants | `make invariant` | All pass, and each suite reports what it exercised |
| Echidna and Medusa on the Chimera properties | `make fuzz-all` | No property broken |
| Halmos proofs | `make halmos-all` | All pass |
| The SPEC's worked numbers | `python3 -I reference/spec_examples.py` | Appendix B, including B.1, B.4, B.5 and B.6 above |
| The backtest | `make backtest` | The table in section 10.3; exits nonzero if the data stop reproducing it |
| The live demo's claims on a fork | `forge test --match-path test/fork/UnichainSepolia.t.sol` | The six fork tests pass against the deployed hook |
| Every generated table in the README and this file | `make report` | The same tables, with permalinks pinned to the commit you run it on |
| The prior-art scan | `python3 -I reference/prior_art_scan.py <directory export>` (usage in the script) | Every directory entry that matches each new part, for review |

## 15. Where everything lives

| Path | What it holds |
|---|---|
| [`src/LowtideHook.sol`](../src/LowtideHook.sol) | The hook: callbacks, the open, settlement, claims, receipts |
| [`src/libraries/`](../src/libraries) | `BlockOpen`, `BandMeter`, `BandEdges`, `RateCurve`, `Withheld`, `EntryLog`, `ExitPricing`, `GhostBook`, `PositionLedger` |
| [`src/periphery/ReceiptGatedIncentives.sol`](../src/periphery/ReceiptGatedIncentives.sol) | The receipt consumer |
| [`test/`](../test) | unit, fuzz, invariant, diff, symbolic, recon (Chimera), fork and gas suites |
| [`reference/`](../reference) | The Python reference, the SPEC's worked numbers, the backtest and its data, the prior-art scan, the report generator |
| [`script/`](../script) | Deployment, pool creation and the six demo steps |
| [`broadcast/Demo.s.sol/1301/`](../broadcast/Demo.s.sol/1301) | The committed records of every demo transaction |
| [`deployments/unichain-sepolia.json`](../deployments/unichain-sepolia.json) | Addresses and the demo pool id |
| [`docs/`](.) | SPEC, PROPERTIES, THREAT_MODEL, DECISIONS, ARCHITECTURE, TESTING, PRIOR_ART, STATIC_ANALYSIS, MUTATION, PHASES, claims.json, summary.json |

## 16. Glossary

| Term | Meaning |
|---|---|
| Band | The price range within `bandBps` of the block's opening price, 2% by default |
| Bid side, ask side | Swaps that sell token0 into the pool drain the bid side; swaps that buy token0 with token1 drain the ask side |
| Depth `D` | The exact input that moves the price from the open to the band edge on one side |
| Withheld depth `W` | Depth recently removed by aged liquidity, still counted while it decays with half-life `H` |
| Priced depth `P` | `D + W`, what the rate is computed from |
| Target `T` | The depth a side should hold, set once by the curator |
| Rate `r` | The surcharge rate per side for the whole block, in pips |
| Surcharge, toll | The fee on swaps that drain a short side, kept by the hook as ERC-6909 claims until paid out |
| Open | The first hook call of a block: it closes the last block and measures this one |
| Entry | A closed block with a surcharge: its rate `w = S x 2^96 / (D - X)` fixes each position's earnings |
| Contribution `c` | A position's share of `D` at an open |
| Lot | Liquidity added by one position in one block; young for `k` blocks |
| Young exit | Removing a lot before it is `k` blocks old: refund, forfeit, and `W` given back |
| Ghost book | The young liquidity per tick, used to price the joint discount of all young lots in one walk |
| Receipt | A position's cumulative record of depth supplied and actions taken during shortfalls |
| Pip | One millionth: 10,000 pips is 1% |

[commit]: https://github.com/jmakwana0x1/LowTide/commit/9b3b9b4a675af190c7d0cb591c309d3eda218ccf
[hook-create]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/LowtideHook.sol#L369
[hook-open]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/LowtideHook.sol#L629
[hook-settle]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/LowtideHook.sol#L189
[hook-claim]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/LowtideHook.sol#L202
[hook-receipt]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/LowtideHook.sol#L336
[open-open]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/BlockOpen.sol#L89
[edges]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/BandEdges.sol#L38
[meter-walk]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/BandMeter.sol#L111
[meter-contrib]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/BandMeter.sol#L218
[curve-rate]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/RateCurve.sol#L22
[curve-in]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/RateCurve.sol#L45
[curve-out]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/RateCurve.sol#L59
[withheld-decay]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/Withheld.sol#L34
[withheld-consume]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/Withheld.sol#L102
[entry-rate]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/EntryLog.sol#L28
[ledger-earning]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/PositionLedger.sol#L80
[exit-price]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/ExitPricing.sol#L158
[exit-term]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/ExitPricing.sol#L365
[ghost-walk]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/libraries/GhostBook.sol#L215
[inc-register]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/periphery/ReceiptGatedIncentives.sol#L133
[inc-claim]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/src/periphery/ReceiptGatedIncentives.sol#L153
[fork-tests]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/fork/UnichainSepolia.t.sol#L62-L150
[test-r05]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Exit.t.sol#L176
[test-r04-pip]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Exit.t.sol#L134
[test-medusa]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/recon/CryticToFoundry.sol#L124-L153
[test-d03]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Distribution.t.sol#L120
[test-x02]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/invariant/LowtideInvariants.t.sol#L154
[test-x07]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Pointer.t.sol#L102
[test-e04]: https://github.com/jmakwana0x1/LowTide/blob/9b3b9b4a675af190c7d0cb591c309d3eda218ccf/test/unit/Incentives.t.sol#L165
