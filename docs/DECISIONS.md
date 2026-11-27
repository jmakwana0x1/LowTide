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
**Decision.** Aged withdrawals credit their band contribution back as `W`, which decays exponentially with a half-life of `H = 300` blocks (Solady `expWad`, stored as `(W0, b0)` and written only on withdrawals). Young withdrawals are priced by ADR-009 instead.
**Consequences.** Withdrawal neutrality holds at the withdrawal price. Known limitation: `W` does not follow the price (SPEC 14.1).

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
**Decision.** A removal drawn from lots younger than `k = 32` blocks forfeits those lots' earnings and refunds `volume x (rate without its depth - rate with it)` for every block it was present, both taken from the withdrawal and redistributed.
**Consequences.** The refund covers every taker's discount, so spoofing is never profitable (X-02). Honest liquidity that stays 32 blocks pays nothing. The design prices an effect and never classifies an actor, like HYDRA's counterfactual.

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

## ADR-013: Every property has an engine, and every engine has a reason

**Decision.** Pure math goes to Halmos; agreement with independent implementations to differential fuzzing; accounting to handler invariants run by Foundry and, through Chimera, by Echidna and Medusa; test strength to native mutation testing; gas to snapshots with `--check`. See `docs/TESTING.md`.
**Consequences.** The README reports counts per engine and the mutation score, all regenerated by `make report`.

## ADR-014: Unichain Sepolia is the deployment of record

**Decision.** Chain id 1301, the official PoolManager, demo swaps through `PoolSwapTest` and positions through the PositionManager. Every demo step's transaction hash goes in the README.
**Consequences.** The demo is verifiable by anyone with an explorer.
