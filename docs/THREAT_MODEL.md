# Threat Model

Scope: `LowtideHook`, its libraries, and `ReceiptGatedIncentives`, deployed against the canonical Uniswap v4 PoolManager. Out of scope: the PoolManager itself, the PositionManager, token contracts, and chain liveness.

Assets: surcharge custody (the hook's ERC-6909 balances), LP earnings, receipt integrity, swap liveness, LP withdrawal liveness.

Every row names the property that tests it. A threat without a property is an open item for the `v4-security-reviewer` subagent.

## 1. Economic attacks on pricing

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-01 | **Same-block depth spoof.** Add liquidity on the thin side earlier in the block, swap with no surcharge, withdraw. | The open runs at the first hook call of any kind (ADR-002), so same-block liquidity is not in the block's depth. | R-07 | None. |
| T-02 | **Cross-block depth spoof.** Add in the last flashblock of block N, swap at the top of N+1, withdraw. Unichain's priority ordering makes this cheap. | Young exits refund the full discount their presence created, on all takers' volume, at least their share of the joint discount of all young liquidity (ADR-015), and forfeit their earnings (ADR-009). | X-01, X-02 | A spoofer who holds 128 blocks (about two minutes) is providing real, exposed depth. |
| T-03 | **Manufactured scarcity.** Aged LPs withdraw to switch the surcharge on for the LPs who remain. | Aged withdrawals credit their depth back as `W` (ADR-004), up to the M-04 rounding gap, which can switch a toll on by at most 1 pip at any realistic target (SPEC 14.19). An add that consumes `W` stores what it took on its lot, and a young exit gives it back, so adding and removing liquidity, even in one block, cannot erase `W` (SPEC 5.1). | R-04, R-05 | After `W` decays, collective exit raises the rate (SPEC 14.2), capped by `maxRatePips`. |
| T-04 | **W inflation by churn.** Add and remove large liquidity quickly so the removal inflates `W` and suppresses the rate. | Only aged removals add to `W`; young removals are priced by refunds instead. Every add consumes `W` by its own contribution, so depth removed aged and added back, by the same position or another, is counted once, in `D` (SPEC 5.1). | R-05, R-08 | Depth withdrawn and kept away counts in `W` while it decays, by design (R-04). |
| T-05 | **Price push before the open.** Move the price at the end of block N so block N+1 opens thin and the attacker's aged liquidity earns from organic takers. | Arbitrage that restores the price is never charged (directional rate); the attacker pays its own price impact and loses to arbitrage. Rate is capped. | C-01 | Unprofitable except where organic thin-side flow is captive, which is the market the surcharge is meant to price. |
| T-06 | **Rate gaming inside a block.** Change depth mid-block to change the rate. | The rate is fixed at the open (ADR-002) and can only rise: a young exit raises the rest of the block's rate to `rate(P - X)` (SPEC 5.3), so removing young liquidity before the block's swaps cannot leave behind the rate it suppressed. | R-03, X-02 | A young lot cycled out and back in at the top of every block prices as if absent while still filling swaps; takers pay no more than without it (SPEC 14.12). |

## 2. Accounting attacks

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-07 | **Rounding drain.** Combine operations so individually safe roundings over-credit (the Bunni v2 class, about $8.4M lost in September 2025). | One rounding policy (SPEC 13); depth rounds up and contributions down, so payouts per entry never exceed the surcharge; conservation checked across all engines. | D-01, D-02, S-04 | Dust accumulates in the hook, bounded per closed block and side by SPEC 7.5 (`n_e + 1 + ceil(S_e * (k_e + n_e) / D_e)` for `D_e < 2^96`) and measured; it is never paid out. |
| T-08 | **JIT capture of payouts.** Hold liquidity only while surcharged swaps execute. | Earnings use liquidity at the open (ADR-008). | D-03 | Carried surcharge from a block with exact zero depth goes to liquidity at the next exact open, which can arrive after the charged swaps (SPEC 3 step 1, 14.11); from P5 a young exit forfeits it, so capturing it means staying `k` blocks. |
| T-09 | **Forfeit evasion.** Withdraw young liquidity in pieces, or transfer the position NFT, to dodge forfeits. | Lots are matched youngest first at every removal; forfeits and refunds follow the position, not the owner. | X-04 | None. |
| T-10 | **Double claim or claim theft.** Claim another position's earnings, or claim twice. | Owner check through `PositionManager.ownerOf(salt)` or `sender`; `owed` zeroed before transfer; non-reentrant claim. | S-03, S-05 | Positions opened through third-party routers are claimable only by the router. |
| T-11 | **Paging manipulation.** Settle in a particular page pattern to change totals. | Settlement is a pure sum over immutable entries and segments. | D-06 | None. |

## 3. Liveness and gas

| ID | Attack | Mitigation | Property | Residual |
|---|---|---|---|---|
| T-12 | **Tick flooding.** Initialize many ticks to bloat the walk or the young-pointer move. | The walk covers only the band, bounded by `stepBound`, independent of the book (ADR-003). The young pointer moves only while the expiry queue holds unexpired lots, and each open reads at most `POINTER_WORDS_PER_OPEN` distinct bitmap words and crosses at most `POINTER_CROSSINGS_PER_OPEN` initialized ticks, so a few dust ticks in one word cannot force a lag; a longer move lags, stores `Yhat = D` (an overstatement), and finishes through later opens or the permissionless `advancePointer` (SPEC 8.3). | M-03, G-01, X-07 | The first call of a block pays up to `MAX_WALK_STEPS` per side, plus at most `POINTER_WORDS_PER_OPEN` bitmap reads and `POINTER_CROSSINGS_PER_OPEN` `youngNet` reads; the worst case is the gas row `firstCallCrossingCapped`. A flood of initialized ticks across more than `POINTER_CROSSINGS_PER_OPEN` ticks of the young range still lags the pointer, which overstates `Yhat` and so only lowers forfeits until `advancePointer` catches up. |
| T-13 | **Distribution griefing.** Flood ticks and swing the price so payout bookkeeping exceeds the gas limit. | No per-tick payout state on the swap path (ADR-007); settlement is paged and paid by the claimant. | D-07, G-01 | A position with a long unsettled history needs several `settle` calls. |
| T-14 | **Blocking withdrawals.** Make removals revert through settlement or refund logic. | Removals never require settlement; refunds are capped by the withdrawn amount in both currencies, the remainder is waived, and they never revert. | D-07, X-05 | None. |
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
| T-23 | **Single-token withdrawal dodges the refund.** A young position out of range withdraws only the token that is not the short side's input, so a refund capped in that currency collects nothing. | The refund is taken in the side's currency first, and the remainder is converted at each block's open price, rounding up against the remover, and taken in the other currency (SPEC 8.3). | X-01, X-05 | A refund above the withdrawal's total value is waived, so the removal never reverts. |
| T-24 | **Split or moved-in spoof.** Young liquidity is split into lots, across one or many owners, that each leave the rate unchanged alone; or lots are placed just outside the band and a tiny swap moves the price onto them. Every per-lot counterfactual refund is then near zero while takers save the joint discount. | A ghost book of young liquidity is walked at every open, so `Yhat` is measured where the liquidity is; each block's refund is the larger of the per-lot discount and the lot's share of the joint discount `J`, with shares rounded so any split pays at least `J` (ADR-015). | X-06, X-02, X-07 | Honest young LPs who leave inside `k` pay their share of a joint discount they helped create. |
| T-25 | **Expiry backlog.** Many tiny lots bloat the expiry queue so matured liquidity stays in the ghost book and inflates `Yhat`. When the side was not charging at `q`, `J / Yhat` never falls as `Yhat` grows, so this raises joint shares and overcharges honest young exits; when it was charging, each lot's individual term holds its refund, so a backlog changes it by at most rounding (SPEC 8.4). Either way it is no escape for spoofers. | The open expires `EXPIRY_PER_OPEN` lots and anyone can call `expire(poolId, n)`; a backlog never touches the rate or the distribution. | X-07 | Until someone catches the queue up, honest young exits can pay more than their exact share. |

## 5. What a reviewer should try first

1. Spoof across a block boundary with priority ordering, and check the refund against the oracle (X-02).
2. Withdraw aged liquidity, then push the price, and check that the rate reflects the push and not the withdrawal (R-04).
3. Run the conservation invariant with tiny and huge liquidity in the same pool (D-01).
4. Remove every permission flag in turn (S-01).
5. Register a pool whose band barely fits the step bound and flood every tick in the band (M-03, G-01).
6. Split one spoof across 1 to 8 lots and several owners, and check the total refund against the joint discount (X-06, X-02).
7. Place many small lots one tick outside the band, move the price one tick, and exit; then bloat the expiry queue and check refunds under the backlog (X-06, X-07).
