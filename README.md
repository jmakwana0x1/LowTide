# LOWTIDE

### The pool that pays you to stay at low tide.

A Uniswap v4 hook that prices thin books. Built for the UHI11 Hookathon, theme: Active Management and Curated Liquidity.

[![CI](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml/badge.svg)](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml)
[![UHI11](https://img.shields.io/badge/UHI11-Active%20Management%20%26%20Curated%20Liquidity-43c1b4)](https://atrium.academy/uniswap)
[![Deployed](https://img.shields.io/badge/deployed-Unichain%20Sepolia-111111)](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd)

<!-- report:begin badges -->
[![spec first: 46 numbered properties](https://img.shields.io/badge/spec%20first-46%20numbered%20properties-8957e5)](docs/PROPERTIES.md)
[![tests: 260 functions](https://img.shields.io/badge/tests-260%20functions-2ea36b)](#security-how-it-is-tested-and-what-testing-found)
[![halmos: 10 proofs on every push](https://img.shields.io/badge/halmos-10%20proofs%20on%20every%20push-8957e5)](test/symbolic/)
[![invariants: 500,000 calls per suite](https://img.shields.io/badge/invariants-500%2C000%20calls%20per%20suite-3b7dd8)](test/invariant/)
[![demo: 6 steps, 18 transactions on chain](https://img.shields.io/badge/demo-6%20steps%2C%2018%20transactions%20on%20chain-2ea36b)](#live-on-unichain-sepolia)
[![ledger: 8.0028 in = 8.0028 out](https://img.shields.io/badge/ledger-8.0028%20in%20%3D%208.0028%20out-2ea36b)](#the-money-adds-up)
[![claims: 15 of 16 backed by a test](https://img.shields.io/badge/claims-15%20of%2016%20backed%20by%20a%20test-3b7dd8)](#claims-ledger)
<!-- report:end badges -->

LOWTIDE makes executable depth the unit of both price and pay. At the first hook call of each block it measures exactly how much input moves the price to 2% above and 2% below the block-open price. When one side's depth is short of a curator's target, swaps that consume that side pay a surcharge. Each block's surcharge goes to the liquidity present at that block's open, pro rata to its exact contribution to that depth. Liquidity that leaves young pays back the discount it created, and every position keeps a receipt that other contracts can read.

**Live on Unichain Sepolia.** The hook is deployed and verified at [`0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd`](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd), and all six demo steps ran on chain. [See the deployment and every demo transaction](#live-on-unichain-sepolia).

**The short version, with receipts.**

- **It prices the one thing a thin pool is short of.** The dynamic fee hooks we found react to volatility, price movement, trade size, token balances or a pool's total liquidity. None measures executable depth inside a price band. LOWTIDE reads that depth exactly, at the first hook call of every block. When a side is short of the curator's target, only the swaps that drain that side pay, and the toll goes to the liquidity that was there at the block's open, by its share of that depth. → [How it works](#how-it-works-in-one-screen) · [What is new](#what-is-new-and-what-is-not)
- **Faking depth loses money, and nobody has to judge who is faking.** Liquidity that leaves within 128 blocks pays back the discount its depth gave every trader, so a spoof ends behind. There is no classifier and no list of bad actors. → [Can't I just fake the depth?](#cant-i-just-fake-the-depth)
- **Curated liquidity that manages itself.** A curator sets one number per side, the depth the pool should hold near its price, and keeps no other power. From then on the pool does the managing every block: it measures, prices the shortfall, pays the depth that held and charges the depth that faked it. No owner, no setters, no oracle, no governance. → [The theme](#the-theme-active-management-and-curated-liquidity)
- **Tested like it moves money, because it does.** Every rule in the spec is a numbered property, every test is named after the property it checks, and each property is attacked by several independent engines: unit, fuzz, deep stateful invariants, a differential check against an independent Python reference at zero tolerance, Halmos proofs, Echidna and Medusa, and a fork test against the live hook. → [Security](#security-how-it-is-tested-and-what-testing-found) · [Claims Ledger](#claims-ledger)
- **Thin water is common on real pools.** On 90 days of exact book readings from 23 mainnet pools, a 2% band ran short of its own usual depth in about one reading in six for blue chips and one in five for the rest. → [Who it is for](#who-it-is-for)
- **Live, and every claim reruns.** Deployed and verified on Unichain Sepolia, with six demo steps on chain and every transaction linked. The same six claims are asserted against the live hook on a fork, and one command regenerates every table in this file. → [Live on Unichain Sepolia](#live-on-unichain-sepolia) · [Verify it yourself](#verify-it-yourself)

**Reviewing with a model, or want every formula and worked number?** [docs/DEEP_DIVE.md](docs/DEEP_DIVE.md) is the whole project in one file, and [llms.txt](llms.txt) indexes the rest. This page is the tour.

---

Every pool reports its TVL, and most liquidity incentives pay for it. But a trade never touches TVL. It touches the liquidity near the price. Put a million dollars within 2% of the price, and a trade can buy about half of it before the price moves 2%. Spread the same million over every price, and the same move buys about five thousand dollars. **Same TVL, a hundred times apart.**

So when a pool runs thin, three things go wrong.

- **Nobody charges the trades that drain it.** The LP fee is the same whether the band is full or nearly empty.
- **Nobody pays the LPs who stay.** Incentives pay for TVL wherever it sits, so mercenary liquidity leaves when depth is scarce, and for good when the incentives stop.
- **Anyone can fake depth** for the one block that matters.

Depth itself is usually counted wrong, too. On the same 90 days of readings, adding up the liquidity inside a 2% band overstated what a trade could actually get through it by more than half in the worst one percent of readings. A toll built on that shortcut would stay off exactly when the book is thinnest.

LOWTIDE prices the shortfall itself. The swaps that drain a thin side pay, the liquidity that was there gets paid, and liquidity that only pretended to be there pays it back. It is for issuers and DAOs who pay for liquidity and want depth rather than TVL, and for LPs who stay when a market runs thin and want to be paid for it.

## "Can't I just fake the depth?"

It is the first question everyone asks, and the right one.

> *Add liquidity at the end of one block, trade at the top of the next against the deeper book, and pull it straight out.*

**LOWTIDE never decides who is faking.** There is no classifier, no list of bad actors and no check on who you are. It prices what your liquidity did.

Liquidity that leaves within 128 blocks, about two minutes on Unichain, is a young exit. It keeps nothing it earned, and it refunds the discount its depth gave **every** trader in **every** block it was there: the toll each block would have charged without its depth, minus what it did charge (X-01). The spoofer saves the toll on its own trades but refunds the discount on everyone's, so the fake ends behind. In the worked numbers of [SPEC Appendix B.4](docs/SPEC.md), a spoof saves 80, refunds 100 and ends 20 down (X-02).

- **Splitting does not help.** Young lots pay jointly, however the fake is split and wherever it was added (X-06).
- **Honest LPs pay nothing to leave.** Liquidity older than 128 blocks exits free (X-03).
- **Leaving cannot switch the toll on either.** Established liquidity that leaves still counts as withheld depth, fading with a 60-block half-life, so pulling out to trigger the toll does not work (R-04, R-05, R-08).

So there is no verdict to get wrong. A measured effect gets a price.

## How it works, in one screen

```mermaid
flowchart LR
    A["A block opens:<br/>its first hook call"] --> B["Measure exact depth<br/>2% down and 2% up"]
    B --> C{"A side below 75%<br/>of its target?"}
    C -- no --> D["Swaps pay only<br/>the usual LP fee"]
    C -- yes --> E["Swaps that drain that side<br/>pay a toll, up to 1%"]
    E --> F["Each block's toll goes to the<br/>liquidity present at its open,<br/>by share of depth"]
    G["Liquidity leaves<br/>within 128 blocks"] --> H["It refunds the discount it gave<br/>and forfeits what it earned"]
    H --> F
    F --> R["Every position's receipt<br/>records the depth it supplied"]
```

The diagram, in words: every block starts with one exact reading of the depth within 2% of the price. If a side is below three quarters of its target, the swaps that drain it pay a toll; otherwise they pay only the usual LP fee. The block's toll goes to the liquidity that was there when the block opened, liquidity that leaves young pays its discount back into that pool of payouts, and every position's receipt records what it did.

1. **Measure.** At the first hook call of each block, the hook walks the pool's own ticks 2% down and 2% up and records exactly how much input that takes: the same number the PoolManager would charge, to the unit (M-01). One reading per block, so nothing later in the block can move it (R-07).
2. **Price.** Priced depth is the measured depth plus withheld depth. Below 75% of the curator's target, swaps that drain that side pay a toll that rises in a straight line to 1% at empty (R-01). Only the side being drained pays (C-01), and the LP fee never changes.
3. **Collect and pay.** The toll is taken through return deltas and held as ERC-6909 claims. Each block's toll goes to the liquidity present at that block's open, by its exact share of the short side's depth (D-05), so JIT, which arrives after the reading, earns nothing (D-03). Every token is accounted for (D-01).
4. **Price young exits.** A young exit refunds the discount it created and forfeits what it earned (X-01, X-04), as above.
5. **Keep a receipt.** Every position records the depth it supplied while a side was short, what it earned, refunded and forfeited, and whether it pulled out during a shortfall or left young (E-01). Any contract can read it through `IDepthReceipt`.

Defaults: a 2% band, a toll from 75% of target, a 1% cap, withheld depth that halves every 60 blocks, and liquidity that is young for 128 blocks. The formulas and worked numbers are in [docs/SPEC.md](docs/SPEC.md), and the deep dive walks through each one ([section 4](docs/DEEP_DIVE.md#4-how-it-works)).

## The theme: Active Management and Curated Liquidity

**Curated liquidity.** A curator creates a LOWTIDE pool and sets one number per side: the depth the pool should hold within 2% of its price. That is the whole act of curation. The curator keeps no privileges afterwards; there is no owner, there are no setters, and anyone can curate a pool (S-02). From then on the pool curates its own liquidity by price: depth that was present at the open gets paid, same-block JIT earns nothing, and depth that arrives to fake a reading pays back the discount it created.

**Active management, by the pool itself.** Every block, at its first call, the pool measures its depth again, prices the shortfall again and closes the last block's payouts. Nobody has to watch it: no keeper, oracle or vote decides when the toll turns on.

**Curation others can build on.** `ReceiptGatedIncentives` shows the use: a sponsor pays for depth supplied when it was needed, and a window with a refund, a forfeit, a withdrawal during a shortfall or a young exit pays nothing (E-04). An issuer, a DAO or an active liquidity manager can use the same receipt to pay for depth under stress, or to prove it, instead of counting TVL.

## Live on Unichain Sepolia

The hook was deployed through the canonical CREATE2 deployer at an address mined for exactly its permission flags, with its six linked libraries, and its source is verified on [Uniscan](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd#code). A demo pool at a 2% band then ran the six steps below on chain, and the same six claims are asserted again against the live hook on a fork (`test/fork/UnichainSepolia.t.sol`).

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

### The six demo steps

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

### The money adds up

Every token the demo collected, two tolls and one refund, went back out to the two LPs in proportion to the depth each held at the opens, with only rounding dust left in the hook.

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

The diagram, in words: the two tolls and the spoof's refund flow into the hook's ledger, the ledger settles them out to LP A and LP B, and the few base units of rounding dust that conservation allows stay in the hook (D-01).

### See it live

`dashboard/index.html` draws the depth bar from the hook's live state: priced depth on each side against the curator's target and threshold, red with its rate when a side is short. It is one static file with no build step.

```bash
python3 -m http.server 8000   # then open http://localhost:8000/dashboard/
```

Or read the hook directly:

```bash
RPC=https://sepolia.unichain.org
HOOK=0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd
POOL=0xd9fd204ff924fbe01c23c974e84b85204b321fd43478fbfb27870c88a136134e
cast call $HOOK "openOf(bytes32)((uint48,uint24,uint24,uint8,uint160,uint128,uint128,uint128,uint128,uint128,uint128,uint128,uint128))" $POOL --rpc-url $RPC
cast call $HOOK "configOf(bytes32)((uint16,uint16,uint24,uint32,uint16,uint128,uint128,address))" $POOL --rpc-url $RPC
```

## Security: how it is tested, and what testing found

LOWTIDE moves money on a measurement. Every swap's toll and every LP's payout depend on one number, the exact depth inside the band, so a meter that is slightly off charges the wrong traders and pays the wrong LPs. Spoofers, JIT, churners and split lots are strategies, not inputs, and the state that matters runs across many blocks. So every rule in [docs/SPEC.md](docs/SPEC.md) is a numbered property in [docs/PROPERTIES.md](docs/PROPERTIES.md), every test is named after the property it checks, and each property is attacked by engines that share no code with each other.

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

Counted by `make report` from the rows of [docs/PROPERTIES.md](docs/PROPERTIES.md); D-05b is a stretch goal and not counted.
<!-- report:end properties -->

The chart, in words: the meter and pricing families carry the most properties, because every payout stands on the measurement and the rate; the budgets family carries the fewest.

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

The chart, in words: most test functions are unit tests on a real PoolManager and PositionManager, and the rest are spread across fuzz, invariant, Chimera, Halmos and differential suites, each built to catch what the others miss.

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

The invariant handler drives honest LPs, JIT, single and split spoofers, aged withdrawers, traders, settlers, claimers and a keeper in random order against a real PoolManager and PositionManager, and checks every settlement and claim against a brute-force ledger oracle. The same handler actions run on Foundry, Echidna and Medusa through Chimera (`test/recon/`).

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

### How the suite guards against itself

- **No silent passes.** After every run, each invariant suite asserts that it actually exercised what its properties are about, such as swaps, surcharged swaps, adds, removals, block rolls and spoofs. A run that never reached a property fails instead of passing on zeros.
- **An oracle, not the code's own bookkeeping.** Every settlement and claim is checked against a brute-force ledger computed independently inside the test (D-05).
- **Names that lead back to the rule.** Every test carries its property's ID, so `grep -rn "X02" test/` finds every check of "spoofing never profits".
- **Spec first.** Every mechanism change landed as its own `spec:` commit, in this order: SPEC, PROPERTIES, the Python reference, then the code.

### What is not proven, and the known limits

- **Mutation score: not measured.** One via-IR rebuild per mutant does not fit CI limits ([docs/MUTATION.md](docs/MUTATION.md), G-02).
- **Seven Halmos checks and `LedgerModel` did not close** on CI (timeouts, or a runner out of memory) and found no counterexample. They run by hand; each property names the fuzz or invariant test that carries it.
- **Aggregators can route around the toll** on contested pairs. The toll then protects the depth that is left; revenue is a primary-venue story (SPEC 14.3).
- **Existing pools cannot adopt it,** because a hook is part of the `PoolKey`; new pools can (SPEC 14.6).
- **The young-depth pointer can lag** after a very large price move or a dense tick flood. When it lags, young depth is overstated, the safe direction (SPEC 8.3).

Every attack considered, from same-block spoofs to tick flooding, is in [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md) with its mitigation and the properties that test it. Every known limit is in [SPEC 14](docs/SPEC.md), and every Slither finding is triaged in [docs/STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md).

## Claims Ledger

Each claim has a property, a commit-pinned permalink to its test, and the command that reruns it. `make report` generates this table from [docs/claims.json](docs/claims.json) and fails if a test is missing or its status does not fit its engine.

<!-- report:begin claims -->
| # | Claim | Property | Status | Evidence | Command |
|---|---|---|---|---|---|
| 1 | Measured depth equals the input the PoolManager itself charges to swap to the band edge, at zero tolerance. | M-01 | fuzzed | [`testDiff_M01_meterEqualsPoolSwap_ask`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/diff/MeterVsPool.t.sol#L57) | `make diff` |
| 2 | Both band edges bracket the open price: proved by Halmos on low, mid and high price ranges, and fuzzed over the whole domain. | M-06 | proved | [`check_M06_edgesBracketPrice_mid`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/symbolic/BandSymbolic.t.sol#L81) | `make halmos` |
| 3 | The rate is zero at or above the threshold and follows the ramp below it: proved by Halmos for every config in the SPEC 2.1 ranges on 16-bit depths, and fuzzed over the whole domain. | R-01 | proved | [`check_R01_zeroAtOrAboveThreshold`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/symbolic/RateSymbolic.t.sol#L41) | `make halmos` |
| 4 | An aged withdrawal does not switch the surcharge on: at the next open, before decay, priced depth moves by less than the M-04 rounding gap, which raises the rate by at most 1 pip at any realistic target (SPEC 14.19). | R-04 | fuzzed | [`invariant_R04_withdrawalNeverRaisesRate`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L193) | `make invariant` |
| 5 | Adding and removing liquidity, even in one block, cannot erase withheld depth. | R-05 | unit | [`test_R05_flashAddKeepsWithheld`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/unit/Exit.t.sol#L176) | `forge test --match-test test_R05_flashAddKeepsWithheld` |
| 6 | Only a side whose depth is short of its target pays a surcharge. | C-01 | fuzzed | [`invariant_C01_onlyShortSidePays`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L41) | `make invariant` |
| 7 | Per currency, collected equals claimed plus owed plus pending plus open plus dust, with the dust bounded. | D-01 | fuzzed | [`invariant_D01_conservation`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L92) | `make invariant` |
| 8 | The hook's claims always cover what it owes. | D-02 | fuzzed | [`property_D02_solvency`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/recon/Properties.sol#L120) | `make recon` |
| 9 | Liquidity added and removed within one block earns nothing. | D-03 | fuzzed | [`invariant_D03_presentAtOpen`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L120) | `make invariant` |
| 10 | Every position's earnings equal a brute-force reference over entries and segments. | D-05 | fuzzed | [`invariant_D05_matchesOracle`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L126) | `make invariant` |
| 11 | Spoofing never profits: a spoofer's saving never exceeds what its exit pays back, within one base unit of rounding per swap and per block. | X-02 | fuzzed | [`invariant_X02_spoofNeverProfits`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L154) | `make invariant` |
| 12 | Removing liquidity older than k blocks never pays a refund or a forfeit. | X-03 | fuzzed | [`invariant_X03_agedExitsFree`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L142) | `make invariant` |
| 13 | Every receipt field only grows. | E-01 | fuzzed | [`invariant_E01_receiptsMonotone`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L175) | `make invariant` |
| 14 | ReceiptGatedIncentives pays the formula on a clean window and nothing on a window with a refund, forfeit, shortfall withdrawal or young exit. | E-04 | unit | [`test_E04_gatedByReceipt`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/unit/Incentives.t.sol#L76) | `forge test --match-test test_E04_gatedByReceipt` |
| 15 | On a fork of Unichain Sepolia with the real v4 contracts, the demo's incentive step pays LP A and pays LP B nothing. | E-04 | demo | [`test_E04_demoIncentivesGated`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/fork/UnichainSepolia.t.sol#L133) | `forge test --match-path test/fork/UnichainSepolia.t.sol` |
| 16 | The mutation score on src/ meets the target. | G-02 | open | none yet | `make mutate` |

Permalinks are pinned to commit `a9e0473`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property is defined in [docs/PROPERTIES.md](docs/PROPERTIES.md).
<!-- report:end claims -->

## Who it is for

| Who | What they do | What they get |
|---|---|---|
| A curator: a token issuer, a DAO or a treasury | Creates the pool once, with a target per side | A pool that pays for depth when it is scarce, with nothing to run afterwards |
| Passive LPs | Provide liquidity as usual | The toll from every short block they stayed through, by depth share |
| Active managers and vaults | Hold depth in the band during stress | More pay exactly when holding is hardest, and a receipt that proves it |
| Traders | Swap as usual | No toll while the book is healthy; a priced, predictable toll only on the side they drain |
| Sponsors and incentive programs | Fund `ReceiptGatedIncentives` or read `IDepthReceipt` | Incentives paid for depth supplied under stress instead of for TVL |

It matters most where the curated pool is the main market: issuer-curated pools, launches, and pairs whose main market is that pool.

### Thin water is common

`reference/backtest/run.py` replays 90 days of exact book readings from 23 mainnet Uniswap v3 pools. Each side's target is its own 90-day median depth, and a reading is short below 75% of it. A 2% band ran short in about one reading in six for blue chips and one in five for the rest; `make backtest` reruns it and fails if the data stop reproducing its numbers.

<details>
<summary>The backtest, pool by pool</summary>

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

Readings are daily samples, so these are shares of sampled blocks, not of every block. Two questions stay open because daily readings cannot answer them: the toll collected under routing, and the share paid to liquidity present at the open.

</details>

## What is new, and what is not

Checked against the Atrium UHI Hook Directory export (765 entries, UHI1 to UHI10), the UHI11 repositories we could find, and production systems including Balancer v3, Bunni v2, OpenZeppelin's hooks library and Merkl. "Not found" means not found in those sources. Every neighbour and how LOWTIDE differs is in [docs/PRIOR_ART.md](docs/PRIOR_ART.md).

**New, in the sources surveyed**

1. **Exact executable depth as the trigger.** The toll fires on measured band depth plus withheld depth against a target. No directory entry measures depth inside a price band.
2. **Depth share as the payout weight.** Each block's toll goes to the liquidity present at that block's open, pro rata to its exact contribution to the short side.
3. **Counterfactual exit pricing.** A young exit refunds the rate discount its presence created, computed from stored block records. Penalties on young liquidity exist; pricing the effect does not.
4. **A stress-conditioned, composable receipt.** Per position: depth supplied while a side was short, withdrawals during shortfalls, earnings, refunds and forfeits, readable by contracts.

**Not new, and credited.** Block-open anchoring (OpenZeppelin `AntiSandwichHook` and others), the directional linear surge shape (Balancer v3 StableSurge), directional fees (Alex Nezlobin's proposal), hook fees minted as ERC-6909 claims (OpenZeppelin `BaseDynamicAfterFee`), penalties on short-lived liquidity (OpenZeppelin `LiquidityPenaltyHook`, sentry) and paying LPs who stay (LOYAL, DepthBond). Pricing a counterfactual from the block-open price comes from [my previous project HYDRA](https://github.com/jmakwana0x1/hydra); LOWTIDE applies it to a different quantity.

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

## Going deeper

- **[docs/DEEP_DIVE.md](docs/DEEP_DIVE.md): start here for the full picture.** The whole project in one file, for people and models: the mechanism with its formulas and worked numbers, every attack and the property that stops it, the demo's money down to the base unit, test counts per engine, gas per path, the code map, prior art, known limits and the questions a judge would ask. Its tables come from `make report`, like the ones here.
- **[llms.txt](llms.txt)** indexes the repository for models.
- **The rules.** [SPEC.md](docs/SPEC.md) is the normative mechanism, [PROPERTIES.md](docs/PROPERTIES.md) every rule as a numbered property, and [DECISIONS.md](docs/DECISIONS.md) the architecture decision records.
- **The code.** [ARCHITECTURE.md](docs/ARCHITECTURE.md) maps each part of the spec to its file, with the storage layout and call flows; the hook itself is [src/LowtideHook.sol](src/LowtideHook.sol), and its permissions are in [SPEC 11](docs/SPEC.md).
- **The evidence.** [TESTING.md](docs/TESTING.md) describes how the tests are set up, [THREAT_MODEL.md](docs/THREAT_MODEL.md) the attacks, [STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md) the Slither triage, and [claims.json](docs/claims.json) and [summary.json](docs/summary.json) are machine-readable copies of the tables here.
- **The build.** [PHASES.md](docs/PHASES.md) is the build plan and the gate each phase passed.

## How this was built

Built by Jay Makwana with AI coding agents working from the written spec, the property catalogue and the phase plan. Every spec change landed as its own `spec:` commit before any code, and every phase closed on a gate run locally and in CI. Agent instructions are in [AGENTS.md](AGENTS.md).# LOWTIDE

### The pool that pays you to stay at low tide.

A Uniswap v4 hook that prices thin books. Built for the UHI11 Hookathon, theme: Active Management and Curated Liquidity.

[![CI](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml/badge.svg)](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml)
[![UHI11](https://img.shields.io/badge/UHI11-Active%20Management%20%26%20Curated%20Liquidity-43c1b4)](https://atrium.academy/uniswap)
[![Deployed](https://img.shields.io/badge/deployed-Unichain%20Sepolia-111111)](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd)

<!-- report:begin badges -->
[![spec first: 46 numbered properties](https://img.shields.io/badge/spec%20first-46%20numbered%20properties-8957e5)](docs/PROPERTIES.md)
[![tests: 260 functions](https://img.shields.io/badge/tests-260%20functions-2ea36b)](#security-how-it-is-tested-and-what-testing-found)
[![halmos: 10 proofs on every push](https://img.shields.io/badge/halmos-10%20proofs%20on%20every%20push-8957e5)](test/symbolic/)
[![invariants: 500,000 calls per suite](https://img.shields.io/badge/invariants-500%2C000%20calls%20per%20suite-3b7dd8)](test/invariant/)
[![demo: 6 steps, 18 transactions on chain](https://img.shields.io/badge/demo-6%20steps%2C%2018%20transactions%20on%20chain-2ea36b)](#live-on-unichain-sepolia)
[![ledger: 8.0028 in = 8.0028 out](https://img.shields.io/badge/ledger-8.0028%20in%20%3D%208.0028%20out-2ea36b)](#the-money-adds-up)
[![claims: 15 of 16 backed by a test](https://img.shields.io/badge/claims-15%20of%2016%20backed%20by%20a%20test-3b7dd8)](#claims-ledger)
<!-- report:end badges -->

LOWTIDE makes executable depth the unit of both price and pay. At the first hook call of each block it measures exactly how much input moves the price to 2% above and 2% below the block-open price. When one side's depth is short of a curator's target, swaps that consume that side pay a surcharge. Each block's surcharge goes to the liquidity present at that block's open, pro rata to its exact contribution to that depth. Liquidity that leaves young pays back the discount it created, and every position keeps a receipt that other contracts can read.

**Live on Unichain Sepolia.** The hook is deployed and verified at [`0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd`](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd), and all six demo steps ran on chain. [See the deployment and every demo transaction](#live-on-unichain-sepolia).

**The short version, with receipts.**

- **It prices the one thing a thin pool is short of.** The dynamic fee hooks we found react to volatility, price movement, trade size, token balances or a pool's total liquidity. None measures executable depth inside a price band. LOWTIDE reads that depth exactly, at the first hook call of every block. When a side is short of the curator's target, only the swaps that drain that side pay, and the toll goes to the liquidity that was there at the block's open, by its share of that depth. → [How it works](#how-it-works-in-one-screen) · [What is new](#what-is-new-and-what-is-not)
- **Faking depth loses money, and nobody has to judge who is faking.** Liquidity that leaves within 128 blocks pays back the discount its depth gave every trader, so a spoof ends behind. There is no classifier and no list of bad actors. → [Can't I just fake the depth?](#cant-i-just-fake-the-depth)
- **Curated liquidity that manages itself.** A curator sets one number per side, the depth the pool should hold near its price, and keeps no other power. From then on the pool does the managing every block: it measures, prices the shortfall, pays the depth that held and charges the depth that faked it. No owner, no setters, no oracle, no governance. → [The theme](#the-theme-active-management-and-curated-liquidity)
- **Tested like it moves money, because it does.** Every rule in the spec is a numbered property, every test is named after the property it checks, and each property is attacked by several independent engines: unit, fuzz, deep stateful invariants, a differential check against an independent Python reference at zero tolerance, Halmos proofs, Echidna and Medusa, and a fork test against the live hook. → [Security](#security-how-it-is-tested-and-what-testing-found) · [Claims Ledger](#claims-ledger)
- **Thin water is common on real pools.** On 90 days of exact book readings from 23 mainnet pools, a 2% band ran short of its own usual depth in about one reading in six for blue chips and one in five for the rest. → [Who it is for](#who-it-is-for)
- **Live, and every claim reruns.** Deployed and verified on Unichain Sepolia, with six demo steps on chain and every transaction linked. The same six claims are asserted against the live hook on a fork, and one command regenerates every table in this file. → [Live on Unichain Sepolia](#live-on-unichain-sepolia) · [Verify it yourself](#verify-it-yourself)

**Reviewing with a model, or want every formula and worked number?** [docs/DEEP_DIVE.md](docs/DEEP_DIVE.md) is the whole project in one file, and [llms.txt](llms.txt) indexes the rest. This page is the tour.

---

Every pool reports its TVL, and most liquidity incentives pay for it. But a trade never touches TVL. It touches the liquidity near the price. Put a million dollars within 2% of the price, and a trade can buy about half of it before the price moves 2%. Spread the same million over every price, and the same move buys about five thousand dollars. **Same TVL, a hundred times apart.**

So when a pool runs thin, three things go wrong.

- **Nobody charges the trades that drain it.** The LP fee is the same whether the band is full or nearly empty.
- **Nobody pays the LPs who stay.** Incentives pay for TVL wherever it sits, so mercenary liquidity leaves when depth is scarce, and for good when the incentives stop.
- **Anyone can fake depth** for the one block that matters.

Depth itself is usually counted wrong, too. On the same 90 days of readings, adding up the liquidity inside a 2% band overstated what a trade could actually get through it by more than half in the worst one percent of readings. A toll built on that shortcut would stay off exactly when the book is thinnest.

LOWTIDE prices the shortfall itself. The swaps that drain a thin side pay, the liquidity that was there gets paid, and liquidity that only pretended to be there pays it back. It is for issuers and DAOs who pay for liquidity and want depth rather than TVL, and for LPs who stay when a market runs thin and want to be paid for it.

## "Can't I just fake the depth?"

It is the first question everyone asks, and the right one.

> *Add liquidity at the end of one block, trade at the top of the next against the deeper book, and pull it straight out.*

**LOWTIDE never decides who is faking.** There is no classifier, no list of bad actors and no check on who you are. It prices what your liquidity did.

Liquidity that leaves within 128 blocks, about two minutes on Unichain, is a young exit. It keeps nothing it earned, and it refunds the discount its depth gave **every** trader in **every** block it was there: the toll each block would have charged without its depth, minus what it did charge (X-01). The spoofer saves the toll on its own trades but refunds the discount on everyone's, so the fake ends behind. In the worked numbers of [SPEC Appendix B.4](docs/SPEC.md), a spoof saves 80, refunds 100 and ends 20 down (X-02).

- **Splitting does not help.** Young lots pay jointly, however the fake is split and wherever it was added (X-06).
- **Honest LPs pay nothing to leave.** Liquidity older than 128 blocks exits free (X-03).
- **Leaving cannot switch the toll on either.** Established liquidity that leaves still counts as withheld depth, fading with a 60-block half-life, so pulling out to trigger the toll does not work (R-04, R-05, R-08).

So there is no verdict to get wrong. A measured effect gets a price.

## How it works, in one screen

```mermaid
flowchart LR
    A["A block opens:<br/>its first hook call"] --> B["Measure exact depth<br/>2% down and 2% up"]
    B --> C{"A side below 75%<br/>of its target?"}
    C -- no --> D["Swaps pay only<br/>the usual LP fee"]
    C -- yes --> E["Swaps that drain that side<br/>pay a toll, up to 1%"]
    E --> F["Each block's toll goes to the<br/>liquidity present at its open,<br/>by share of depth"]
    G["Liquidity leaves<br/>within 128 blocks"] --> H["It refunds the discount it gave<br/>and forfeits what it earned"]
    H --> F
    F --> R["Every position's receipt<br/>records the depth it supplied"]
```

The diagram, in words: every block starts with one exact reading of the depth within 2% of the price. If a side is below three quarters of its target, the swaps that drain it pay a toll; otherwise they pay only the usual LP fee. The block's toll goes to the liquidity that was there when the block opened, liquidity that leaves young pays its discount back into that pool of payouts, and every position's receipt records what it did.

1. **Measure.** At the first hook call of each block, the hook walks the pool's own ticks 2% down and 2% up and records exactly how much input that takes: the same number the PoolManager would charge, to the unit (M-01). One reading per block, so nothing later in the block can move it (R-07).
2. **Price.** Priced depth is the measured depth plus withheld depth. Below 75% of the curator's target, swaps that drain that side pay a toll that rises in a straight line to 1% at empty (R-01). Only the side being drained pays (C-01), and the LP fee never changes.
3. **Collect and pay.** The toll is taken through return deltas and held as ERC-6909 claims. Each block's toll goes to the liquidity present at that block's open, by its exact share of the short side's depth (D-05), so JIT, which arrives after the reading, earns nothing (D-03). Every token is accounted for (D-01).
4. **Price young exits.** A young exit refunds the discount it created and forfeits what it earned (X-01, X-04), as above.
5. **Keep a receipt.** Every position records the depth it supplied while a side was short, what it earned, refunded and forfeited, and whether it pulled out during a shortfall or left young (E-01). Any contract can read it through `IDepthReceipt`.

Defaults: a 2% band, a toll from 75% of target, a 1% cap, withheld depth that halves every 60 blocks, and liquidity that is young for 128 blocks. The formulas and worked numbers are in [docs/SPEC.md](docs/SPEC.md), and the deep dive walks through each one ([section 4](docs/DEEP_DIVE.md#4-how-it-works)).

## The theme: Active Management and Curated Liquidity

**Curated liquidity.** A curator creates a LOWTIDE pool and sets one number per side: the depth the pool should hold within 2% of its price. That is the whole act of curation. The curator keeps no privileges afterwards; there is no owner, there are no setters, and anyone can curate a pool (S-02). From then on the pool curates its own liquidity by price: depth that was present at the open gets paid, same-block JIT earns nothing, and depth that arrives to fake a reading pays back the discount it created.

**Active management, by the pool itself.** Every block, at its first call, the pool measures its depth again, prices the shortfall again and closes the last block's payouts. Nobody has to watch it: no keeper, oracle or vote decides when the toll turns on.

**Curation others can build on.** `ReceiptGatedIncentives` shows the use: a sponsor pays for depth supplied when it was needed, and a window with a refund, a forfeit, a withdrawal during a shortfall or a young exit pays nothing (E-04). An issuer, a DAO or an active liquidity manager can use the same receipt to pay for depth under stress, or to prove it, instead of counting TVL.

## Live on Unichain Sepolia

The hook was deployed through the canonical CREATE2 deployer at an address mined for exactly its permission flags, with its six linked libraries, and its source is verified on [Uniscan](https://sepolia.uniscan.xyz/address/0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd#code). A demo pool at a 2% band then ran the six steps below on chain, and the same six claims are asserted again against the live hook on a fork (`test/fork/UnichainSepolia.t.sol`).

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

### The six demo steps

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

### The money adds up

Every token the demo collected, two tolls and one refund, went back out to the two LPs in proportion to the depth each held at the opens, with only rounding dust left in the hook.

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

The diagram, in words: the two tolls and the spoof's refund flow into the hook's ledger, the ledger settles them out to LP A and LP B, and the few base units of rounding dust that conservation allows stay in the hook (D-01).

### See it live

`dashboard/index.html` draws the depth bar from the hook's live state: priced depth on each side against the curator's target and threshold, red with its rate when a side is short. It is one static file with no build step.

```bash
python3 -m http.server 8000   # then open http://localhost:8000/dashboard/
```

Or read the hook directly:

```bash
RPC=https://sepolia.unichain.org
HOOK=0xad03942a0FEdC9aAF2C38C5c637964983e4c6Fcd
POOL=0xd9fd204ff924fbe01c23c974e84b85204b321fd43478fbfb27870c88a136134e
cast call $HOOK "openOf(bytes32)((uint48,uint24,uint24,uint8,uint160,uint128,uint128,uint128,uint128,uint128,uint128,uint128,uint128))" $POOL --rpc-url $RPC
cast call $HOOK "configOf(bytes32)((uint16,uint16,uint24,uint32,uint16,uint128,uint128,address))" $POOL --rpc-url $RPC
```

## Security: how it is tested, and what testing found

LOWTIDE moves money on a measurement. Every swap's toll and every LP's payout depend on one number, the exact depth inside the band, so a meter that is slightly off charges the wrong traders and pays the wrong LPs. Spoofers, JIT, churners and split lots are strategies, not inputs, and the state that matters runs across many blocks. So every rule in [docs/SPEC.md](docs/SPEC.md) is a numbered property in [docs/PROPERTIES.md](docs/PROPERTIES.md), every test is named after the property it checks, and each property is attacked by engines that share no code with each other.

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

Counted by `make report` from the rows of [docs/PROPERTIES.md](docs/PROPERTIES.md); D-05b is a stretch goal and not counted.
<!-- report:end properties -->

The chart, in words: the meter and pricing families carry the most properties, because every payout stands on the measurement and the rate; the budgets family carries the fewest.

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

The chart, in words: most test functions are unit tests on a real PoolManager and PositionManager, and the rest are spread across fuzz, invariant, Chimera, Halmos and differential suites, each built to catch what the others miss.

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

The invariant handler drives honest LPs, JIT, single and split spoofers, aged withdrawers, traders, settlers, claimers and a keeper in random order against a real PoolManager and PositionManager, and checks every settlement and claim against a brute-force ledger oracle. The same handler actions run on Foundry, Echidna and Medusa through Chimera (`test/recon/`).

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

### How the suite guards against itself

- **No silent passes.** After every run, each invariant suite asserts that it actually exercised what its properties are about, such as swaps, surcharged swaps, adds, removals, block rolls and spoofs. A run that never reached a property fails instead of passing on zeros.
- **An oracle, not the code's own bookkeeping.** Every settlement and claim is checked against a brute-force ledger computed independently inside the test (D-05).
- **Names that lead back to the rule.** Every test carries its property's ID, so `grep -rn "X02" test/` finds every check of "spoofing never profits".
- **Spec first.** Every mechanism change landed as its own `spec:` commit, in this order: SPEC, PROPERTIES, the Python reference, then the code.

### What is not proven, and the known limits

- **Mutation score: not measured.** One via-IR rebuild per mutant does not fit CI limits ([docs/MUTATION.md](docs/MUTATION.md), G-02).
- **Seven Halmos checks and `LedgerModel` did not close** on CI (timeouts, or a runner out of memory) and found no counterexample. They run by hand; each property names the fuzz or invariant test that carries it.
- **Aggregators can route around the toll** on contested pairs. The toll then protects the depth that is left; revenue is a primary-venue story (SPEC 14.3).
- **Existing pools cannot adopt it,** because a hook is part of the `PoolKey`; new pools can (SPEC 14.6).
- **The young-depth pointer can lag** after a very large price move or a dense tick flood. When it lags, young depth is overstated, the safe direction (SPEC 8.3).

Every attack considered, from same-block spoofs to tick flooding, is in [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md) with its mitigation and the properties that test it. Every known limit is in [SPEC 14](docs/SPEC.md), and every Slither finding is triaged in [docs/STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md).

## Claims Ledger

Each claim has a property, a commit-pinned permalink to its test, and the command that reruns it. `make report` generates this table from [docs/claims.json](docs/claims.json) and fails if a test is missing or its status does not fit its engine.

<!-- report:begin claims -->
| # | Claim | Property | Status | Evidence | Command |
|---|---|---|---|---|---|
| 1 | Measured depth equals the input the PoolManager itself charges to swap to the band edge, at zero tolerance. | M-01 | fuzzed | [`testDiff_M01_meterEqualsPoolSwap_ask`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/diff/MeterVsPool.t.sol#L57) | `make diff` |
| 2 | Both band edges bracket the open price: proved by Halmos on low, mid and high price ranges, and fuzzed over the whole domain. | M-06 | proved | [`check_M06_edgesBracketPrice_mid`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/symbolic/BandSymbolic.t.sol#L81) | `make halmos` |
| 3 | The rate is zero at or above the threshold and follows the ramp below it: proved by Halmos for every config in the SPEC 2.1 ranges on 16-bit depths, and fuzzed over the whole domain. | R-01 | proved | [`check_R01_zeroAtOrAboveThreshold`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/symbolic/RateSymbolic.t.sol#L41) | `make halmos` |
| 4 | An aged withdrawal does not switch the surcharge on: at the next open, before decay, priced depth moves by less than the M-04 rounding gap, which raises the rate by at most 1 pip at any realistic target (SPEC 14.19). | R-04 | fuzzed | [`invariant_R04_withdrawalNeverRaisesRate`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L193) | `make invariant` |
| 5 | Adding and removing liquidity, even in one block, cannot erase withheld depth. | R-05 | unit | [`test_R05_flashAddKeepsWithheld`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/unit/Exit.t.sol#L176) | `forge test --match-test test_R05_flashAddKeepsWithheld` |
| 6 | Only a side whose depth is short of its target pays a surcharge. | C-01 | fuzzed | [`invariant_C01_onlyShortSidePays`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L41) | `make invariant` |
| 7 | Per currency, collected equals claimed plus owed plus pending plus open plus dust, with the dust bounded. | D-01 | fuzzed | [`invariant_D01_conservation`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L92) | `make invariant` |
| 8 | The hook's claims always cover what it owes. | D-02 | fuzzed | [`property_D02_solvency`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/recon/Properties.sol#L120) | `make recon` |
| 9 | Liquidity added and removed within one block earns nothing. | D-03 | fuzzed | [`invariant_D03_presentAtOpen`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L120) | `make invariant` |
| 10 | Every position's earnings equal a brute-force reference over entries and segments. | D-05 | fuzzed | [`invariant_D05_matchesOracle`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L126) | `make invariant` |
| 11 | Spoofing never profits: a spoofer's saving never exceeds what its exit pays back, within one base unit of rounding per swap and per block. | X-02 | fuzzed | [`invariant_X02_spoofNeverProfits`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L154) | `make invariant` |
| 12 | Removing liquidity older than k blocks never pays a refund or a forfeit. | X-03 | fuzzed | [`invariant_X03_agedExitsFree`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L142) | `make invariant` |
| 13 | Every receipt field only grows. | E-01 | fuzzed | [`invariant_E01_receiptsMonotone`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/invariant/LowtideInvariants.t.sol#L175) | `make invariant` |
| 14 | ReceiptGatedIncentives pays the formula on a clean window and nothing on a window with a refund, forfeit, shortfall withdrawal or young exit. | E-04 | unit | [`test_E04_gatedByReceipt`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/unit/Incentives.t.sol#L76) | `forge test --match-test test_E04_gatedByReceipt` |
| 15 | On a fork of Unichain Sepolia with the real v4 contracts, the demo's incentive step pays LP A and pays LP B nothing. | E-04 | demo | [`test_E04_demoIncentivesGated`](https://github.com/jmakwana0x1/LowTide/blob/a9e04739c839adf5e5dda1c5030c5532b08246a3/test/fork/UnichainSepolia.t.sol#L133) | `forge test --match-path test/fork/UnichainSepolia.t.sol` |
| 16 | The mutation score on src/ meets the target. | G-02 | open | none yet | `make mutate` |

Permalinks are pinned to commit `a9e0473`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property is defined in [docs/PROPERTIES.md](docs/PROPERTIES.md).
<!-- report:end claims -->

## Who it is for

| Who | What they do | What they get |
|---|---|---|
| A curator: a token issuer, a DAO or a treasury | Creates the pool once, with a target per side | A pool that pays for depth when it is scarce, with nothing to run afterwards |
| Passive LPs | Provide liquidity as usual | The toll from every short block they stayed through, by depth share |
| Active managers and vaults | Hold depth in the band during stress | More pay exactly when holding is hardest, and a receipt that proves it |
| Traders | Swap as usual | No toll while the book is healthy; a priced, predictable toll only on the side they drain |
| Sponsors and incentive programs | Fund `ReceiptGatedIncentives` or read `IDepthReceipt` | Incentives paid for depth supplied under stress instead of for TVL |

It matters most where the curated pool is the main market: issuer-curated pools, launches, and pairs whose main market is that pool.

### Thin water is common

`reference/backtest/run.py` replays 90 days of exact book readings from 23 mainnet Uniswap v3 pools. Each side's target is its own 90-day median depth, and a reading is short below 75% of it. A 2% band ran short in about one reading in six for blue chips and one in five for the rest; `make backtest` reruns it and fails if the data stop reproducing its numbers.

<details>
<summary>The backtest, pool by pool</summary>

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

Readings are daily samples, so these are shares of sampled blocks, not of every block. Two questions stay open because daily readings cannot answer them: the toll collected under routing, and the share paid to liquidity present at the open.

</details>

## What is new, and what is not

Checked against the Atrium UHI Hook Directory export (765 entries, UHI1 to UHI10), the UHI11 repositories we could find, and production systems including Balancer v3, Bunni v2, OpenZeppelin's hooks library and Merkl. "Not found" means not found in those sources. Every neighbour and how LOWTIDE differs is in [docs/PRIOR_ART.md](docs/PRIOR_ART.md).

**New, in the sources surveyed**

1. **Exact executable depth as the trigger.** The toll fires on measured band depth plus withheld depth against a target. No directory entry measures depth inside a price band.
2. **Depth share as the payout weight.** Each block's toll goes to the liquidity present at that block's open, pro rata to its exact contribution to the short side.
3. **Counterfactual exit pricing.** A young exit refunds the rate discount its presence created, computed from stored block records. Penalties on young liquidity exist; pricing the effect does not.
4. **A stress-conditioned, composable receipt.** Per position: depth supplied while a side was short, withdrawals during shortfalls, earnings, refunds and forfeits, readable by contracts.

**Not new, and credited.** Block-open anchoring (OpenZeppelin `AntiSandwichHook` and others), the directional linear surge shape (Balancer v3 StableSurge), directional fees (Alex Nezlobin's proposal), hook fees minted as ERC-6909 claims (OpenZeppelin `BaseDynamicAfterFee`), penalties on short-lived liquidity (OpenZeppelin `LiquidityPenaltyHook`, sentry) and paying LPs who stay (LOYAL, DepthBond). Pricing a counterfactual from the block-open price comes from [my previous project HYDRA](https://github.com/jmakwana0x1/hydra); LOWTIDE applies it to a different quantity.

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

## Going deeper

- **[docs/DEEP_DIVE.md](docs/DEEP_DIVE.md): start here for the full picture.** The whole project in one file, for people and models: the mechanism with its formulas and worked numbers, every attack and the property that stops it, the demo's money down to the base unit, test counts per engine, gas per path, the code map, prior art, known limits and the questions a judge would ask. Its tables come from `make report`, like the ones here.
- **[llms.txt](llms.txt)** indexes the repository for models.
- **The rules.** [SPEC.md](docs/SPEC.md) is the normative mechanism, [PROPERTIES.md](docs/PROPERTIES.md) every rule as a numbered property, and [DECISIONS.md](docs/DECISIONS.md) the architecture decision records.
- **The code.** [ARCHITECTURE.md](docs/ARCHITECTURE.md) maps each part of the spec to its file, with the storage layout and call flows; the hook itself is [src/LowtideHook.sol](src/LowtideHook.sol), and its permissions are in [SPEC 11](docs/SPEC.md).
- **The evidence.** [TESTING.md](docs/TESTING.md) describes how the tests are set up, [THREAT_MODEL.md](docs/THREAT_MODEL.md) the attacks, [STATIC_ANALYSIS.md](docs/STATIC_ANALYSIS.md) the Slither triage, and [claims.json](docs/claims.json) and [summary.json](docs/summary.json) are machine-readable copies of the tables here.
- **The build.** [PHASES.md](docs/PHASES.md) is the build plan and the gate each phase passed.

## How this was built

Built by Jay Makwana with AI coding agents working from the written spec, the property catalogue and the phase plan. Every spec change landed as its own `spec:` commit before any code, and every phase closed on a gate run locally and in CI. Agent instructions are in [AGENTS.md](AGENTS.md).
