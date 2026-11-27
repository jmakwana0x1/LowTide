# Threat Model

Scope: `LowtideHook`, its libraries, and `ReceiptGatedIncentives`, deployed against the canonical Uniswap v4 PoolManager. Out of scope: the PoolManager itself, the PositionManager, token contracts, and chain liveness.

Assets: surcharge custody (the hook's ERC-6909 balances), LP earnings, receipt integrity, swap liveness, LP withdrawal liveness.

Every row names the property that tests it. A threat without a property is an open item for the `v4-security-reviewer` subagent.

## 1. Economic attacks on pricing

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-01 | **Same-block depth spoof.** Add liquidity on the thin side earlier in the block, swap with no surcharge, withdraw. | The open runs at the first hook call of any kind (ADR-002), so same-block liquidity is not in the block's depth. | R-07 | None. |
| T-02 | **Cross-block depth spoof.** Add in the last flashblock of block N, swap at the top of N+1, withdraw. Unichain's priority ordering makes this cheap. | Young exits refund the full discount their presence created, on all takers' volume, and forfeit their earnings (ADR-009). | X-01, X-02 | A spoofer who holds 32 blocks is providing real, exposed depth. |
| T-03 | **Manufactured scarcity.** Aged LPs withdraw to switch the surcharge on for the LPs who remain. | Aged withdrawals credit their depth back as `W` (ADR-004). | R-04 | After `W` decays, collective exit raises the rate (SPEC 14.2), capped by `maxRatePips`. |
| T-04 | **W inflation by churn.** Add and remove large liquidity quickly so the removal inflates `W` and suppresses the rate. | Only aged removals add to `W`; young removals are priced by refunds instead. | R-05 | None. |
| T-05 | **Price push before the open.** Move the price at the end of block N so block N+1 opens thin and the attacker's aged liquidity earns from organic takers. | Arbitrage that restores the price is never charged (directional rate); the attacker pays its own price impact and loses to arbitrage. Rate is capped. | C-01 | Unprofitable except where organic thin-side flow is captive, which is the market the surcharge is meant to price. |
| T-06 | **Rate gaming inside a block.** Change depth mid-block to change the rate. | The rate is fixed at the open (ADR-002). | R-03 | None. |

## 2. Accounting attacks

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-07 | **Rounding drain.** Combine operations so individually safe roundings over-credit (the Bunni v2 class, about $8.4M lost in September 2025). | One rounding policy (SPEC 13); depth rounds up and contributions down, so payouts per entry never exceed the surcharge; conservation checked across all engines. | D-01, D-02, S-04 | Dust accumulates in the hook, bounded and measured. |
| T-08 | **JIT capture of payouts.** Hold liquidity only while surcharged swaps execute. | Earnings use liquidity at the open (ADR-008). | D-03 | None. |
| T-09 | **Forfeit evasion.** Withdraw young liquidity in pieces, or transfer the position NFT, to dodge forfeits. | Lots are matched youngest first at every removal; forfeits and refunds follow the position, not the owner. | X-04 | None. |
| T-10 | **Double claim or claim theft.** Claim another position's earnings, or claim twice. | Owner check through `PositionManager.ownerOf(salt)` or `sender`; `owed` zeroed before transfer; non-reentrant claim. | S-03, S-05 | Positions opened through third-party routers are claimable only by the router. |
| T-11 | **Paging manipulation.** Settle in a particular page pattern to change totals. | Settlement is a pure sum over immutable entries and segments. | D-06 | None. |

## 3. Liveness and gas

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-12 | **Tick flooding.** Initialize many ticks to bloat the walk. | The walk covers only the band, bounded by `stepBound`, independent of the book (ADR-003). | M-03, G-01 | The first call of a block pays up to `MAX_WALK_STEPS` per side. |
| T-13 | **Distribution griefing.** Flood ticks and swing the price so payout bookkeeping exceeds the gas limit. | No per-tick payout state on the swap path (ADR-007); settlement is paged and paid by the claimant. | D-07, G-01 | A position with a long unsettled history needs several `settle` calls. |
| T-14 | **Blocking withdrawals.** Make removals revert through settlement or refund logic. | Removals never require settlement; refunds are capped by the withdrawn amount and never revert. | D-07, X-05 | None. |
| T-15 | **Swap reverts from the hook.** A fee rounding or delta edge case reverts swaps the bare pool would accept. | Dust waiver, delta-sign tests, handler-level revert classification. | C-04, C-05 | None. |

## 4. Integration and permissions

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-16 | **Permission mismatch.** A bit set without its callback reverts; a callback without its bit never runs; a missing return-delta bit silently zeroes the delta. | Permission table (SPEC 11), mined-address validation test, one failing test per removed flag. | S-01 | None. |
| T-17 | **Foreign pools.** Someone initializes a pool with this hook and hostile parameters. | `beforeInitialize` requires `sender == address(this)` and a registered config. | S-02 | None. |
| T-18 | **Callback spoofing.** A non-PoolManager caller invokes hook callbacks or `unlockCallback`. | `BaseHook` `onlyPoolManager`; `unlockCallback` checks the caller. | S-02, S-05 | None. |
| T-19 | **Identity through `hookData`.** A caller asserts a beneficiary. | Identity comes only from `sender`, `salt` and `ownerOf`; `hookData` is ignored. | S-03 | None. |
| T-20 | **Non-standard tokens.** Fee-on-transfer or rebasing tokens break balance assumptions. | Unsupported and documented (SPEC 14.7). | none | Curators must not register such pools. |
| T-21 | **Block-number assumptions on an L2.** OpenZeppelin's audit warned that block-number logic can over-constrain hooks on chains with unusual block semantics. | LOWTIDE uses `block.number` only as an open key and an age clock; ages are in L2 blocks and the defaults are set for Unichain's 1-second blocks. | R-07 | Parameters must be retuned for chains with different block times. |
| T-22 | **Key squatting.** Someone calls `createPool` first for the canonical pair, fee and spacing, with an in-bounds config or an off-market starting price the intended curator would not choose. | Every config is within SPEC 2.1 bounds and readable through `configOf`; the curator can register the pair under another fee or spacing. Accepted (SPEC 14.9). | none | Integrators and LPs must check `configOf(poolId)` before routing or providing liquidity. |

## 5. What a reviewer should try first

1. Spoof across a block boundary with priority ordering, and check the refund against the oracle (X-02).
2. Withdraw aged liquidity, then push the price, and check that the rate reflects the push and not the withdrawal (R-04).
3. Run the conservation invariant with tiny and huge liquidity in the same pool (D-01).
4. Remove every permission flag in turn (S-01).
5. Register a pool whose band barely fits the step bound and flood every tick in the band (M-03, G-01).
