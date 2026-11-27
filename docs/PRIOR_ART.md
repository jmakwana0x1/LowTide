# Prior Art

Checked against the Atrium UHI Hook Directory export (765 entries, UHI1 to UHI10), the UHI11 repositories we could find, and the production systems below, on 2026-11-27. "Not found" means not found in these sources, not proof of absence. Rerun `reference/prior_art_scan.py` against a fresh export before recording the pitch.

## The neighbours, one line each

| Project | What it does | How LOWTIDE differs |
|---|---|---|
| **LOYAL** (UHI directory, UHI8) | Skims 0.10% of every swap as ERC-6909 claims and pays it to LPs weighted by tenure; same-block exits earn zero. | LOYAL's fee is constant and its weight is time. LOWTIDE charges only when measured depth is short, only on the side being consumed, and weights payouts by each position's exact share of that depth. |
| **sentry** (UHI7) | Taxes short-lived positions on a decay curve, pays LPs held over 24 hours, and keeps an LP reputation of capital times time via Reactive. | sentry penalizes age. LOWTIDE prices the effect a short stay had on the rate (a counterfactual refund) and records depth supplied during shortfalls, not capital-seconds. |
| **DepthBond** (UHI9) | Rewards durable in-range liquidity per epoch; LPs post bonds and forfeit 25% on early exit. | Same problem statement. DepthBond measures participation and uses bonds; LOWTIDE measures executable depth and uses no bonds or epochs. |
| **LongTailHook** (UHI8) | Raises fees for illiquid markets using trade size, liquidity and velocity. | A fee that rises when liquidity is low. LOWTIDE's trigger is exact band depth against a target, isolates withdrawals, and pays the surcharge to depth rather than to the LP fee. |
| **Holdfast** (UHI9) | LP retention: IL compensation, retention scores, NFT badges, Aave yield. | Our former working name. Different mechanism; we renamed to avoid the collision (ADR-001). |
| **WindWard** (UHI10) | Raises the swap fee when the pool's recent price history is volatile. | Volatility, not depth. |
| **Nezlobin directional fee** hooks (UHI2, UHI3) | Raise the fee in the direction of recent price movement, following Alex Nezlobin's proposal. | Directional fees are precedented. LOWTIDE's direction comes from which side's measured depth is short, not from the price path. |
| **Tenure** (UHI10) | Caps how much of the pool's depth one transaction may take, based on ZK-proven trading history. | Treats depth as a scarce resource, rationed by identity. LOWTIDE prices depth consumption for everyone and pays the liquidity that supplied it. |
| **Haze** (UHI10) | Routes high-impact swaps through commit and settle with VRF-drawn price limits inside a "price band". | The band bounds execution prices; it is not a depth measurement. |
| **Balancer v3 StableSurge** | Fee rises linearly above an imbalance threshold, charged only on imbalance-worsening trades, paid to LPs. | Same curve shape and directionality (cited in ADR-005). The input is a token-balance ratio, not executable depth, and the fee goes to the pool's LPs, not to block-open depth. |
| **Bunni v2 surge fee** | Surge fee after autonomous liquidity-distribution shifts or vault share-price jumps, decaying with a half-life; dynamic fee keyed to price versus TWAP. | Triggered by the hook's own rebalancing and by price movement; LOWTIDE's trigger is measured depth versus a target. |
| **OpenZeppelin `LiquidityPenaltyHook`** | Withholds fees from liquidity added and removed within a block offset and donates them back. | A flat penalty on young liquidity. LOWTIDE's young-exit charge equals the discount the liquidity caused, and is zero when it caused none. OpenZeppelin's own audits found bypasses through fee-collection sequences; our exit pricing keys on lots and segments, not on fee collection. |
| **OpenZeppelin `BaseDynamicAfterFee`** | Hook fee in `afterSwap`, minted as ERC-6909 claims. | We use the same collection pattern and say so. It is engineering, not novelty. |
| **OpenZeppelin `AntiSandwichHook`**, **Oorka** (UHI11), **Hurdle** (UHI11) | Block-open checkpoints or reference ticks for manipulation resistance. Oorka contests a curator seat for one vault and never touches swap pricing. | Block-open anchoring is precedented. We use it; we do not claim it. |
| **Afterbell** (UHI11) | Decaying surge fee when a market reopens. | Time-triggered, not depth-triggered. |
| **Merkl** | Off-chain incentive distribution, including time-weighted and band-restricted campaigns. | Off-chain computation paid on a lag. LOWTIDE's receipt is an on-chain input such a distributor or a DAO could consume. |

## What is new

1. **Exact executable depth as the trigger.** The surcharge fires on measured band depth plus withheld depth against a target. No directory entry measures depth inside a price band.
2. **Exact band-depth contribution as the payout weight.** Each block's surcharge goes to liquidity present at that block's open, pro rata to its closed-form contribution to the short side. No directory entry splits payouts by share of depth.
3. **Counterfactual exit pricing.** Young exits refund the rate discount their presence created, computed from stored block records. Penalties on young liquidity exist; pricing the effect does not, in the sources surveyed.
4. **A stress-conditioned, composable receipt.** Per position: depth supplied during surcharged blocks, depth added and withdrawn during shortfalls, earnings, refunds and forfeits, readable by contracts. LP reputation scores exist (sentry); a depth record conditioned on shortfalls does not, in the sources surveyed.

## What is not new, and we say so

Block-open anchoring, the directional linear surge shape, directional fees in general, hook fees minted as ERC-6909 claims, penalties on short-lived liquidity, and paying LPs who stay. The pitch credits these in one slide.

Our own lineage: HYDRA (UHI10 Alumni Prize) priced a counterfactual replay from the block-open price. LOWTIDE's exit pricing reuses that idea on a different quantity, and its meter and closed-form contribution are ported from KEEL. Both are cited as ours, not claimed as new.
