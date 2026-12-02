# Architecture Decision Records

Each record is short and final. To revisit one, add a new record that supersedes it; never edit history.

---

## ADR-001: The project is called LOWTIDE

**Context.** The working name HOLDFAST collides with a UHI9 submission of the same name in the LP-retention space, and a second candidate, ISOBATH, was too obscure to say or remember. Atrium publishes all prior submissions so AI tools can compare entries; a shared name invites a "derivative" reading on sight.
**Decision.** LOWTIDE. Low tide is when the water is thin and you see who stayed, which is the mechanism in two words. Zero matches, in titles or text, in the 765-entry UHI directory export.
**Consequences.** Contract `LowtideHook`, repo `lowtide`, tagline "The pool that charges for being thin and remembers who stayed."

## ADR-002: Measure at the first hook call of the block, of any kind

**Context.** Measuring at the first swap lets a trader add liquidity earlier in the same block, lift measured depth above target, swap free of surcharge, and withdraw.
**Decision.** The open runs in `beforeAddLiquidity`, `beforeRemoveLiquidity` and `beforeSwap`, whichever comes first in the block.
**Consequences.** Same-block liquidity never affects a block's rate or its payouts. LP actions occasionally pay for the walk. Cross-block spoofing is handled by ADR-009.

## ADR-003: Band of plus or minus 2%, 32 steps per side, enforced at registration

**Context.** KEEL's corpus shows naive in-band USD sums overstate executable depth by up to 1.575x at p99 for a 2% band, so the exact meter matters at this width. An unbounded walk is a gas liability; a capped walk is a correctness liability.
**Decision.** Default `bandBps = 200`, `MAX_WALK_STEPS = 32`, and `createPool` rejects any band and spacing whose `stepBound` exceeds it.
**Consequences.** Every registered walk completes; the capped branch is unreachable and proven so. Pools with tick spacing below 7 cannot register a 2% band.

## ADR-004: Priced depth is measured depth plus decaying withheld depth

**Context.** If withdrawals could switch the surcharge on, LPs could manufacture scarcity and be paid for it.
**Decision.** Aged withdrawals credit their band contribution back as `W`, which decays exponentially with a half-life of `H = 60` blocks, about one minute on Unichain (Solady `expWad`, stored as `(W0, b0)` and written only on withdrawals). Young withdrawals are priced by ADR-009 instead.
**Consequences.** Withdrawal neutrality holds at the withdrawal price. `W` only has to stop an instant leave-and-surcharge trick; a real departure should be priced within a minute, because gaming it requires LPs to stay out and forgo fees, which is genuine scarcity. Hence 60 blocks, not 300. Known limitation: `W` does not follow the price (SPEC 14.1).

## ADR-005: A directional linear ramp

**Context.** StableSurge's production shape (zero below a threshold, linear to a maximum, only on the worsening direction) is battle-tested and easy to reason about.
**Decision.** Same shape, new input: `r` rises linearly from the threshold shortfall to `maxRatePips` at zero priced depth, and applies only to swaps that consume the short side.
**Consequences.** Arbitrage that restores depth is never charged. We cite StableSurge as the precedent for the shape.

## ADR-006: Collect through return deltas into ERC-6909, never through the LP fee

**Context.** Routing the surcharge through the LP fee pays whoever is in range at execution, which is exactly what JIT liquidity optimizes for, and it cannot be attributed by depth contribution.
**Decision.** `beforeSwapReturnDelta` for exact input, `afterSwapReturnDelta` for exact output, minted to the hook as ERC-6909 claims (the pattern OpenZeppelin's `BaseDynamicAfterFee` documents).
**Consequences.** The hook custodies the surcharge and must prove solvency (D-01, D-02).

## ADR-007: An entry list with paged pull settlement, not a moving-band accumulator, ships first

**Context.** A fee-growth-style accumulator over a moving band needs per-tick flips whenever the band crosses initialized ticks. An attacker who floods the book with positions and swings the price can push one block's bookkeeping past the gas limit.
**Decision.** One entry per surcharged block; each position's earnings are the exact sum over entries, computed when it settles, paged by the caller. No swap ever pays for distribution. The accumulator is a stretch phase that must equal the entry list (SPEC Appendix A).
**Consequences.** Settlement is linear in surcharged blocks since a position last settled. The receipt gets "depth supplied during stress" for free.

## ADR-008: Liquidity earns a block only if it was there at the open

**Context.** The rate is computed from depth at the open; payouts should be computed from the same liquidity.
**Decision.** Earnings for block `q` use each position's liquidity at the open of `q`, tracked with segments.
**Consequences.** Same-block JIT earns zero by construction. Liquidity that leaves during a block still earns that block, because it was counted in that block's depth.

## ADR-009: Young exits refund the discount they created and forfeit what they earned

**Context.** Unichain orders by priority fee within 200 ms flashblocks, so liquidity can sit across one block boundary with under a second of exposure, suppress the next block's rate, and leave.
**Decision.** A removal drawn from lots younger than `k = 128` blocks (about two minutes) forfeits those lots' earnings and refunds `volume x (rate without its depth - rate with it)` for every block it was present, both taken from the withdrawal and redistributed.
**Consequences.** The refund covers every taker's discount, so spoofing never profits (X-02); ADR-015 extends this to split spoofs. Honest liquidity that stays 128 blocks pays nothing. A young removal reads up to `k` ring records, which is why its gas is published as its own row (ARCHITECTURE 5). The design prices an effect and never classifies an actor, like HYDRA's counterfactual.

## ADR-010: Receipts are cumulative, settled and composable

**Context.** A receipt that a consumer cannot trust without trusting an off-chain script is not a primitive.
**Decision.** Cumulative fields, updated only by callbacks and settlement, exposed through `IDepthReceipt`; consumers compare two settled snapshots. A reference consumer, `ReceiptGatedIncentives`, ships with the hook.
**Consequences.** The receipt is the Original Idea and Impact story; its correctness is property-tested like the money.

## ADR-011: No oracles, no keepers, no off-chain inputs

**Decision.** Every input is the pool's own state or the hook's own records. Settlement and the accelerator's `advance` are permissionless calls anyone may make.
**Consequences.** Nothing to trust, nothing to feed. Liveness of payouts depends on someone calling `settle`, which claimants do themselves.

## ADR-012: OpenZeppelin uniswap-hooks v1.1.1 `BaseHook`, pinned by commit

**Decision.** Inherit `BaseHook` from `OpenZeppelin/uniswap-hooks` v1.1.1, pinned by commit hash; port KEEL's meter rather than rewrite it; mine the address with v4-periphery `HookMiner` and deploy through the CREATE2 deployer directly with salt and initcode.
**Consequences.** Audited entrypoints; one fewer novelty to defend. The UHI11 template's warning applies: a plain `new Hook{salt}` sent as CREATE can land at an unmined address, so deployment goes through the deployer contract.
**Pins (Phase 0, 2026-11-27).** Template `Uniswap/v4-template` at `1fbf95547791f0821a170b88c750cb2e04e6818b`; only its layout is taken, not its sample hook, its hookmate dependency, its solc 0.8.30 or its uniswap-hooks v1.1.0. Toolchain: Foundry 1.8.3 (`cae51ad`), locally and in CI. Dependencies, in `foundry.lock`:

| Path | Source | Rev |
|---|---|---|
| `lib/v4-core` | `uniswap/v4-core` | `59d3ecf53afa9264a16bba0e38f4c5d2231f80bc` (v4-core 1.0.2) |
| `lib/v4-periphery` | `uniswap/v4-periphery` | `7ebd04b161745b75ed0c24ba2df3bc7c25f65606` |
| `lib/uniswap-hooks` | `OpenZeppelin/uniswap-hooks` | v1.1.1, `bd5287c4a9f5c22c2393f7587a9b357662916115` |
| `lib/solady` | `Vectorized/solady` | v0.1.27, `ca783f241435e5c4662b0175a1fae58f8cf7e3c5` |
| `lib/forge-std` | `foundry-rs/forge-std` | v1.17.0, `f3dae6e6ee381f25eb6a246f7da9b85c91a68219` |
| `lib/halmos-cheatcodes` | `a16z/halmos-cheatcodes` | `6da4e692c357ba6d641a2e677a28298cac9f76ab` |
| `lib/chimera` | `Recon-Fuzz/chimera` | `463c0d4134931de315234be94eb21f1f032ea138` |

One copy of v4-core: uniswap-hooks v1.1.1 vendors v4-core at `d153b04`, which is `59d3ecf` plus CI-only commits, and v4-periphery at `7ebd04b` vendors `59d3ecf` itself. `remappings.txt` sends every `@uniswap/v4-core/` import to `lib/v4-core`, so `PoolKey` and the other v4 types exist once. `59d3ecf` is also the v4-core KEEL was built on, which Phase 1 ports from. `permit2/` and `solmate/` remap to the copies under v4-periphery and v4-core, for the PositionManager and the test fixture's Permit2 and tokens.

## ADR-013: Every property has an engine, and every engine has a reason

**Decision.** Pure math goes to Halmos; agreement with independent implementations to differential fuzzing; accounting to handler invariants run by Foundry and, through Chimera, by Echidna and Medusa; test strength to native mutation testing; gas to snapshots with `--check`. See `docs/TESTING.md`.
**Consequences.** The README reports counts per engine and the mutation score, all regenerated by `make report`.

## ADR-014: Unichain Sepolia is the deployment of record

**Decision.** Chain id 1301, the official PoolManager, demo swaps through `PoolSwapTest` and positions through the PositionManager. Every demo step's transaction hash goes in the README.
**Consequences.** The demo is verifiable by anyone with an explorer.

## ADR-015: Young exits refund at least their share of the joint discount

**Context.** A per-lot counterfactual can be split. Two young lots of 15,000 lift depth from 60,000 to 90,000; removing either alone leaves 75,000, exactly at the threshold, so each per-lot refund is zero while takers saved 100 (Appendix B.6). The same split works across owners.
**Decision.** The hook keeps a ghost book of young liquidity (`youngNet` per tick, a young pointer at the last open price, and a FIFO expiry queue), and every open with young lots walks it alongside the pool, so `Yhat_s(q)` is young liquidity's band depth where it is at `q`, not where it was added. A young amount pays, per block, the larger of its individual discount and `ceil(J * cup_x(q) / Yhat)`, its share of the joint discount `J` (SPEC 8.3). The ghost walk rounds down and `cup` rounds up, so any split pays at least `J`. Refunds are taken in the side's currency first and the remainder in the other token at each block's open price, so an out-of-range position cannot dodge them. An add-time measurement was rejected: lots placed one tick outside the band and moved in by a tiny swap would escape it.
**Consequences.** Spoofing never profits, split or not (X-02, X-06): the net is at most zero before gas, up to one base unit (1 wei of the token) per swap and per block, far below one swap's gas, and the spoofer also forfeits its earnings. Honest young LPs who leave inside `k` pay their share of a joint discount they helped create; liquidity that stays `k` blocks still pays nothing (X-03). The open costs one extra read per walk step and per young-pointer crossing while young lots exist, and up to `EXPIRY_PER_OPEN` expiries; a lagging expiry queue only overstates `Yhat`, which raises joint shares when the side was not charging (overcharging honest young exits until someone calls `expire`), changes refunds by at most rounding when it was, and never touches the rate or the distribution.

## ADR-016: The meter walk and settlement are linked libraries

**Context.** With P4's entries, segments, settlement and claims, `LowtideHook` reached 25,475 bytes of runtime code, over the 24,576-byte limit of EIP-170, at `optimizer_runs = 10,000`. P5 adds exit pricing, receipts and the ghost book. Lowering `optimizer_runs` to 200 would fit P4 with 2.7 KB to spare but leave P5 no room.
**Decision.** `BandMeter.walk` and `PositionLedger.settle` are `external` library functions, so the hook reaches them by `delegatecall` against its own storage; every other library function stays `internal`. The hook remains the only contract that holds funds or state, and `optimizer_runs` stays at 10,000. P5 starts `ExitPricing` the same way.
**Consequences.** The hook drops to about 21.7 KB. Each open pays a `delegatecall` per walk and each settlement one more, a few thousand gas, published in the gas rows. Deployment deploys `BandMeter` and `PositionLedger` before the hook and links them; Foundry links them automatically in tests and scripts, and `script/Deploy.s.sol` (P7) must deploy them first.
**P5 update.** Exit pricing and receipts took the hook back to 28.7 KB, so P5a moved whole operations, not helpers, into linked libraries: `ExitPricing.priceExit` (lots, forfeits, forfeited depth, withheld accrual, the take from the withdrawal), `EntryLog.close` (closing a block into its entry), and `PositionLedger.settle` with the receipt, `previewReceipt`, `recordAdd` and `recordSegment`. Events these emit are declared on `ILowtide` and emitted from the library, so they carry the hook's address. The hook was 24,554 bytes after P5a. P5b moved the open into `BlockOpen.open` (close, withheld, both walks, rates, the store and its events), leaving `_openBlock` in the hook as the first-call guard (R-07); the hook dropped to 20,193 bytes before the ghost book. The ghost book added `GhostBook.expire` and `GhostBook.advancePointer` as linked entry points; its other functions are internal and compile into `BlockOpen`, `PositionLedger` and `ExitPricing`. Deployment deploys `BandMeter`, `BlockOpen`, `EntryLog`, `ExitPricing`, `GhostBook` and `PositionLedger` before the hook.

## ADR-017: Static analysis tools are pinned and gate CI

**Context.** Phase 0 ran Slither unpinned and Aderyn through `npm install -g @cyfrin/aderyn`, both advisory. By P6 the npm package no longer exists (404), so Aderyn never ran, and an unpinned Slither can change its findings under the gate.
**Decision.** CI installs `slither-analyzer==0.11.6`, the version that produced the P6 triage, and Aderyn from its v0.6.8 release installer. Slither gates the job at `fail_on: medium`; every medium finding in `src/` is either fixed or suppressed at its function with `slither-disable-next-line` and a reason in `docs/STATIC_ANALYSIS.md`. Aderyn's report is uploaded as an artifact and triaged in the same document.
**Consequences.** A new medium Slither finding fails CI. A tool upgrade is a deliberate change with its own triage, as for any pinned dependency.
**Update (P6a, 0859b4d).** Aderyn has been retired upstream: the v0.6.8 installer now prints "Aderyn has been retired and is no longer maintained. Official CLI installation and update downloads have been withdrawn." and installs nothing (CI run 46812856893). Aderyn is removed from CI and `make static`; it is not replaced. Slither alone gates the static job, and the security review against `docs/THREAT_MODEL.md` covers what a second static tool would.

