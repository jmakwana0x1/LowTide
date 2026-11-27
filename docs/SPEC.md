# LOWTIDE Mechanism Specification

Version 1.0.2, 2026-11-27. Status: normative.

Code, tests, scripts and documentation conform to this file. Where they disagree, this file is right until it is amended through the process in section 15. Every rule here has a property ID in `docs/PROPERTIES.md`; a rule without a property is a bug in this spec.

## 0. The mechanism in one paragraph

LOWTIDE is a Uniswap v4 hook that makes executable depth the unit of both price and pay. At the first hook call of every block it measures, exactly, how much input it takes to move the pool's price 2% up and 2% down. When that depth, plus depth recently withdrawn by established LPs, falls short of a curator's target, swaps that consume the short side pay a surcharge. The surcharge is collected as hook-owned ERC-6909 claims and paid, block by block, to the liquidity that was present at that block's open, pro rata to each position's exact contribution to the short side's band depth. Liquidity that leaves within `k` blocks keeps nothing it earned and refunds the surcharge discount its presence created. Every position carries an on-chain receipt of what it supplied, earned, withdrew and refunded during shortfalls, which other contracts can read.

## 1. Terms

| Term | Definition |
|---|---|
| Side | `BID`: the price falls, `zeroForOne` swaps, token0 is the input. `ASK`: the price rises, `oneForZero` swaps, token1 is the input. |
| Open | The first hook callback for a pool in a block (`beforeAddLiquidity`, `beforeRemoveLiquidity` or `beforeSwap`). Nothing in the block precedes it. |
| Open price `p_b` | `slot0.sqrtPriceX96` read at the open of block `b`. |
| Band | `[p_b * sqrt(1 - x), p_b * sqrt(1 + x)]` in sqrt-price, `x = bandBps / 10_000`. The bid edge is `e_bid(b) = p_b * sqrt(1 - x)`, the ask edge `e_ask(b) = p_b * sqrt(1 + x)`. |
| Depth `D_s(b)` | The pre-fee input, in side `s`'s input currency, that moves the price from `p_b` to `e_s(b)` through the live tick book, computed with v4-core's own swap-step arithmetic (section 4). |
| Withheld `W_s` | Band contribution of aged liquidity withdrawn recently, decaying with half-life `H` (section 5). |
| Priced depth `P_s(b)` | `D_s(b) + W_s(b)`. The quantity the rate is computed from. |
| Target `T_s` | The curator's required depth for side `s`, in that side's input currency. |
| Rate `r_s(b)` | The surcharge rate for side `s` during block `b`, in pips (1,000,000 = 100%). |
| Contribution `c(L, [l, u), b, s)` | The closed-form share of `D_s(b)` supplied by liquidity `L` on ticks `[l, u)`, rounded down (section 4.4). |
| Entry | The record of a closed block that collected surcharge: `(block, p_b, w_bid, w_ask)`. |
| Lot | Liquidity added to a position in one block. A lot is young while `block.number - addBlock < k`. |
| Refund | What a young exit pays back: the surcharge discount its presence created (section 8.3). |
| Forfeit | What a young exit gives up: everything it earned while young (section 8.2). |
| Receipt | The cumulative per-position record of section 9. |

## 2. Parameters

### 2.1 Per pool, fixed at `createPool`

| Name | Type | Default | Bounds | Meaning |
|---|---|---|---|---|
| `bandBps` | `uint16` | 200 | 50 to 1,000 | Half-width `x` of the band. 200 is the industry's plus or minus 2% depth. |
| `thresholdBps` | `uint16` | 2,500 | 0 to 9,000 | Shortfall `s0` below which the rate is zero. |
| `maxRatePips` | `uint24` | 10,000 | 1 to 50,000 | Rate at zero priced depth. 10,000 pips is 1.00%. |
| `halfLifeBlocks` | `uint32` | 300 | 1 to 2^24 | Half-life `H` of withheld depth. 300 blocks is five minutes on Unichain. |
| `minStayBlocks` | `uint16` | 32 | 1 to 64 | `k`, the age below which liquidity is young. |
| `targetBid` | `uint128` | none | greater than 0 | `T_bid`, in token0. |
| `targetAsk` | `uint128` | none | greater than 0 | `T_ask`, in token1. |
| `curator` | `address` | caller | any | Recorded for receipts and events. Holds no privileges in v1. |

### 2.2 Global constants

| Name | Value | Meaning |
|---|---|---|
| `MAX_WALK_STEPS` | 32 | Steps per side the meter may take. Registration guarantees a full walk fits (section 2.3). |
| `RING_SIZE` | 64 | Block records kept for exit pricing. Must be at least the largest `minStayBlocks`. |
| `RATE_SCALE` | 2^96 | Fixed-point scale of entry rates `w`. |
| `PIPS` | 1,000,000 | Rate denominator. |

### 2.3 Pool registration

`createPool(PoolKey key, uint160 sqrtPriceX96, PoolConfig cfg)` is the only way to bind a pool to LOWTIDE. It:

1. requires `key.hooks == address(this)` (else `NotRegistered`) and a static LP fee (else `DynamicFeeRejected`; LOWTIDE never touches the LP fee);
2. validates every bound in 2.1 (else `ConfigOutOfBounds(field)`, naming the first field that fails, in table order);
3. requires `key.tickSpacing` within v4-core's `[MIN_TICK_SPACING, MAX_TICK_SPACING]` (else v4-core's own `TickSpacingTooSmall` or `TickSpacingTooLarge`, raised before `stepBound` divides by it), then `stepBound(bandBps, key.tickSpacing) <= MAX_WALK_STEPS` (else `BandTooWideForSpacing(stepBound, MAX_WALK_STEPS)`), where `stepBound` is ported unchanged from KEEL `MandateLib.stepBound` (commit `c9a5533`): the wider, downward side spans `R` ticks, and a walk takes at most `R / tickSpacing + 3` steps whatever the book contains;
4. stores `cfg` under the pool id, with `curator` set to the caller when it is the zero address, emits `PoolRegistered`, and calls `poolManager.initialize(key, sqrtPriceX96)`. A second `createPool` for an initialized key reverts inside the PoolManager and leaves the stored config unchanged.

`beforeInitialize` reverts unless `sender == address(this)` and a config exists for the pool. Consequence: a registered pool's walk always completes, so the capped branch of the meter is unreachable (property M-03). At plus or minus 2%, any tick spacing of 7 or more registers.

## 3. The open

`_openBlock(PoolKey key)` runs inside `beforeAddLiquidity`, `beforeRemoveLiquidity` and `beforeSwap` whenever the pool's stored open is from an earlier block. It is the only code path that walks the tick book. In order:

1. **Close the previous open block `q`.** For each side with `S_s(q) > 0`: if `D_s(q)` is exact and nonzero, set `w_s(q) = floor(S_s(q) * RATE_SCALE / D_s(q))`; otherwise carry `S_s(q)` forward into block `b`'s `S_s`. If either `w_s(q)` is nonzero, append `Entry{q, p_q, w_bid, w_ask}` and write its index into `q`'s ring record when one exists.
2. **Read the open price** `p_b` and the active liquidity from the PoolManager through `StateLibrary`.
3. **Read withheld depth** at block `b` (section 5.2). The open reads the decayed value; it never writes it back.
4. **Measure both sides** (section 4). The walk is `FULL` when the ring is active (some lot is younger than `k`, section 8) and `EARLY_STOP` otherwise. An early-stop walk ends as soon as accumulated depth reaches `T_s * (1 - s0) - W_s`, which proves the rate is zero without walking the rest of the band.
5. **Price both sides** (section 5.3). A declined measurement (section 4.3) prices its side at zero.
6. **Store the open**: `{block, p_b, D_bid, D_ask, exactness flags, P_bid, P_ask, r_bid, r_ask, S_bid, S_ask}`, and, when the ring is active, a ring record `{block, p_b, P_bid, P_ask, V_bid = 0, V_ask = 0, entryIndex = none}` at slot `b % RING_SIZE`.

The cache lives in storage keyed by block number. Transient storage resets per transaction, so it cannot carry a per-block measurement.

## 4. The meter

### 4.1 Quantity

`D_s(b)` is the sum, over the steps of an exact-input replay with an unbounded amount from `p_b` to `e_s(b)`, of each step's pre-fee `amountIn` from `SwapMath.computeSwapStep`. Every step reaches its step target, so the sum equals `getAmount0Delta` (bid) or `getAmount1Delta` (ask) summed per interval with the pool's rounding (up). Zero-liquidity intervals cost nothing to cross; that is pool semantics.

### 4.2 Implementation

Port KEEL `DepthLib.walk` (commit `c9a5533`) with its step accounting, its `anchorMismatch` and `exhausted` states and its early stop at `depthTarget`. Replace the external `ITickSource` calls with internal `StateLibrary.getTickBitmap` and `StateLibrary.getTickLiquidity` reads (`extsload`), which saves an external call per step. The band edges come from one function, `_bandEdges(p_b, bandBps)`, used by the meter, the closed form and every test.

### 4.3 Decline, never guess

If a walk reports `anchorMismatch`, `exhausted` or `capped`, the side's rate for the block is zero, its depth is marked inexact, and the hook emits `MeasurementDeclined(poolId, side, reason)`. No price is ever computed from a partial walk. `capped` is unreachable for registered pools (section 2.3); the branch stays as defense in depth, and property M-03 shows it cannot fire on any registered configuration.

### 4.4 Contribution, closed form

`c(L, [l, u), b, s) = contributionAt(L, sqrtAt(l), sqrtAt(u), p_b, e_s(b))`, ported from KEEL `DepthLib.contributionAt`: `L * (sqrt(min(e, upper)) - sqrt(max(p, lower)))` in token1 upward, `L * (1/sqrt(max(e, lower)) - 1/sqrt(min(p, upper)))` in token0 downward, one rounding, down. Because the meter rounds up per step and the closed form rounds down once, the sum of all positions' contributions never exceeds `D_s(b)`, and the gap is at most one unit per step (property M-04). That inequality is what makes every payout in section 7 solvent.

## 5. Pricing

### 5.1 Withheld depth

When aged liquidity `x` leaves a position at block `b`, `W_s += c(x, range, b, s)` for both sides, measured at block `b`'s open price. Young liquidity never adds to `W` (section 8 prices it instead). Effect: an aged withdrawal leaves priced depth unchanged at the price where it happened, so withdrawals alone never switch the surcharge on (property R-04).

### 5.2 Decay

Withheld depth is stored per side as `(W0, b0)` and written only when aged liquidity is withdrawn. Its value at block `b` is

`W(b) = W0 * expWad(-(b - b0) * LN2_WAD / H) / 1e18`

using Solady's `FixedPointMathLib.expWad`, rounded down. A withdrawal at block `b` sets `W0 = W(b) + c` and `b0 = b`; opens only read `W(b)`. Because the decay is multiplicative, rebasing at each withdrawal never changes how earlier withdrawals decay: every withdrawn unit halves after exactly `H` blocks, within rounding, and there is no block where the credit drops off a cliff (property R-06). Writing the decayed value back at every open would compound rounding and is forbidden.

### 5.3 Rate

With `den = T_s * (10_000 - thresholdBps)` and `num = den - P_s * 10_000`:

`r_s = 0` if `num <= 0`, else `r_s = floor(maxRatePips * num / den)`.

The rate is zero until the shortfall `1 - P/T` exceeds the threshold, then rises linearly to `maxRatePips` at zero priced depth. This is the shape Balancer v3 StableSurge uses; the input is new. The rate is fixed for the whole block. `r_bid` applies only to `zeroForOne` swaps and `r_ask` only to `oneForZero` swaps.

## 6. Collection

### 6.1 Exact input (`amountSpecified < 0`) on a side with `r > 0`

`A = -amountSpecified`, `fee = ceil(A * r / (PIPS + r))`, waived to zero if `fee >= A`. `beforeSwap` returns `toBeforeSwapDelta(int128(fee), 0)`, so the pool swaps `A - fee`, and the hook settles its delta with `poolManager.mint(address(this), inputCurrency.toId(), fee)`. The fee is `r` applied to the net input that reaches the pool.

### 6.2 Exact output (`amountSpecified > 0`) on a side with `r > 0`

`afterSwap` reads the net input `N` the swapper owes in the input currency from the swap's `BalanceDelta`, sets `fee = ceil(N * r / PIPS)`, returns `int128(fee)` as the unspecified delta (the input currency), and mints `fee` to itself.

### 6.3 Bookkeeping

`S_s(b) += fee`. When the ring is active, `V_s(b) += N` for every swap on side `s`, surcharged or not, in both the open state and the ring record. Emit `Surcharged(poolId, side, sender, net, fee)`.

Sign conventions are verified, not assumed: tests assert that an exact-input swapper pays exactly `A`, an exact-output swapper receives exactly `amountSpecified`, the pool receives exactly the net input, and the hook's ERC-6909 balance rises by exactly `fee` (properties C-02 and C-03).

### 6.4 Never charged

Swaps on a side whose rate is zero, swaps whose fee would consume the whole input, donations, and liquidity actions, except the young-exit refund of section 8.

## 7. Distribution

### 7.1 Earning rule

For an entry at block `q` and a position with liquidity `L_q` at the open of `q`:

`earned_s = floor(c(L_q, range, q, s) * w_s(q) / RATE_SCALE)`, paid in side `s`'s input currency.

Liquidity that was not present at the open of `q` earns nothing from `q`. Same-block JIT liquidity is never present at an open, so it earns nothing by construction (property D-03).

### 7.2 Segments

Every liquidity change at block `b` appends `Segment{fromBlock: b, liquidity: L_after}` to the position. For an entry at block `q`, `L_q` is the liquidity of the last segment with `fromBlock < q`, or zero if there is none. Settlement deletes segments it has passed.

### 7.3 Settlement

`settle(bytes32 positionKey, uint256 maxEntries)` is permissionless. It processes entries from the position's cursor up to `maxEntries` of them, adds earnings to `owed0` and `owed1`, updates the receipt, and advances the cursor. Results never depend on page size (property D-06). Liquidity changes never wait for settlement: a change only appends a segment (property D-07).

### 7.4 Claims

`claim(bytes32 positionKey, address to, uint256 maxEntries)` settles, then pays `owed` by unlocking the PoolManager, burning the hook's ERC-6909 claims and taking the tokens to `to`. Only the owner may claim: `IERC721(positionManager).ownerOf(uint256(salt))` when the position's sender is the PositionManager, the sender otherwise. `hookData` never carries identity. `claim` is non-reentrant and `unlockCallback` accepts only the PoolManager.

### 7.5 Conservation and solvency

Per currency, at all times:

`collected = claimed + owed + pending + open + dust`

where `collected` is every fee and refund minted to the hook, `pending` is the earnings of existing entries not yet settled (computed by the test oracle), `open` is the current block's `S`, including carried surcharge and redistributed forfeits, and `dust >= 0` is rounding. Forfeits are not collected: they move value from `owed` or `pending` into `open`, so they preserve the identity. The hook's ERC-6909 balance always covers `owed + pending + open` (properties D-01 and D-02).

## 8. Exit pricing

### 8.1 Lots

Every add creates `Lot{addBlock: b, liquidity: x}`. A removal at block `b` consumes the youngest lots first. The part drawn from lots with `b - addBlock < k` is young; the rest is aged. Lots older than `k` are merged into the aged remainder. The pool tracks `youngUntil = max(addBlock + k)`; the ring is active while `block.number < youngUntil`.

### 8.2 Forfeit

For a young amount `x` from lot `l`, for each side:

`F_s = sum over entries e with l.addBlock < block(e) < b of floor(c(x, range, block(e), s) * w_s(e) / RATE_SCALE)`.

The entries are found through the entry indexes stored in the ring records, so the scan is bounded by `k`. This is the section 7.1 formula on the same entries, so it equals exactly what `x` earned. The settled part is subtracted from `owed`; every segment with `fromBlock >= l.addBlock` is reduced by `x`, so the unsettled part is never credited and `x` is excluded from block `b`'s own entry; and `F_s` is added to `S_s(b)`, so it is redistributed to the liquidity present at block `b`'s open.

### 8.3 Refund

For the same young amount `x`, for each side:

`R_s = sum over ring records q with l.addBlock < q <= b of floor(V_s(q) * (rate_s(P_s(q) - c(x, range, q, s)) - r_s(q)) / PIPS)`

where `rate_s(.)` is section 5.3 evaluated on the stored priced depth. A ring slot whose stored block is not `q` means no open happened in block `q`, so it contributes nothing. `R_s` is the surcharge that takers did not pay because `x` was in the book. It is capped by the removal's withdrawn amount in side `s`'s currency, taken through `afterRemoveLiquidityReturnDelta`, minted to the hook, and added to `S_s(b)`.

### 8.4 Why spoofing never pays

On Unichain, transactions are ordered by priority fee within each 200 ms flashblock, so a trader can add liquidity at the end of block `N`, swap at the top of block `N + 1` and withdraw. Anchoring the measurement at the first call of the block stops the same-block version; the refund stops the cross-block version. The spoofer saves the discount on its own volume, but refunds the discount on all volume in the blocks it was present, so the net is never positive (property X-02, Appendix B.4). Liquidity that stays `k` blocks never pays a refund or forfeits anything (property X-03).

### 8.5 Aged removals

Add the removed amount's contributions to `W` (section 5.1). If `r_s(b) > 0`, add them to the receipt's `withdrawnInShortfall_s`.

## 9. Receipts

```solidity
struct Receipt {
    uint64 firstBlock;            // block of the position's first add
    uint64 lastChangeBlock;       // block of the latest liquidity change
    uint32 entriesPresent;        // entries in which the position had nonzero contribution
    uint128 earned0;              // settled earnings, token0 (bid side), net of forfeits
    uint128 earned1;              // settled earnings, token1 (ask side), net of forfeits
    uint128 suppliedBid;          // sum of bid contributions over entries with w_bid > 0
    uint128 suppliedAsk;          // sum of ask contributions over entries with w_ask > 0
    uint128 addedInShortfallBid;  // contribution of liquidity added while r_bid > 0
    uint128 addedInShortfallAsk;
    uint128 withdrawnInShortfallBid; // contribution of aged liquidity removed while r_bid > 0
    uint128 withdrawnInShortfallAsk;
    uint128 refunded0;            // refunds paid, token0
    uint128 refunded1;            // refunds paid, token1
    uint128 forfeited0;           // forfeits, token0
    uint128 forfeited1;           // forfeits, token1
}
```

Every field is cumulative and never decreases (property E-01). `receiptOf(positionKey)` returns settled values; `pendingReceipt(positionKey, maxEntries)` is a view that includes unsettled entries. Contracts that gate on receipts call `settle` first and compare two snapshots, never a single reading.

## 10. Consumer: `ReceiptGatedIncentives`

A sponsor (an issuer or a DAO incentive program) funds a budget in one token and sets `ratePerBidDepth` and `ratePerAskDepth`. A position owner calls `register(positionKey)`, which requires a settled position and snapshots its receipt. After `windowBlocks`, `claimIncentive(positionKey)` pays `ratePerBidDepth * (suppliedBid delta) + ratePerAskDepth * (suppliedAsk delta)`, capped by the remaining budget, and pays zero if the window shows any refund or any withdrawal during a shortfall. It reads LOWTIDE only through `IDepthReceipt`. Its purpose is to prove the receipt is a primitive another contract can price against.

## 11. Hook permissions

| Flag | Set | Why |
|---|---|---|
| `beforeInitialize` | yes | Bind the pool to a registered config; reject direct initialization. |
| `afterInitialize` | no | |
| `beforeAddLiquidity` | yes | Run the open before the liquidity lands. |
| `afterAddLiquidity` | yes | Segments, lots, receipts. |
| `beforeRemoveLiquidity` | yes | Run the open before the liquidity leaves. |
| `afterRemoveLiquidity` | yes | Withheld depth, forfeits, refunds, receipts. |
| `beforeSwap` | yes | Run the open; exact-input fee. |
| `afterSwap` | yes | Exact-output fee; volume. |
| `beforeDonate`, `afterDonate` | no | Donations change neither price nor liquidity. |
| `beforeSwapReturnDelta` | yes | Exact-input fee. |
| `afterSwapReturnDelta` | yes | Exact-output fee. |
| `afterAddLiquidityReturnDelta` | no | |
| `afterRemoveLiquidityReturnDelta` | yes | Refunds. |

A test asserts `Hooks.validateHookPermissions` passes on the mined address, and a named test fails if any flag is removed (property S-01).

## 12. Events and errors

Events: `PoolRegistered(poolId, curator, cfg)`, `Opened(poolId, block, sqrtPriceX96, depthBid, depthAsk, pricedBid, pricedAsk, rateBid, rateAsk)`, `MeasurementDeclined(poolId, side, reason)`, `Surcharged(poolId, side, sender, netInput, fee)`, `EntryAppended(poolId, index, block, wBid, wAsk)`, `Withheld(poolId, positionKey, bidDepth, askDepth)`, `ExitPriced(poolId, positionKey, youngLiquidity, refund0, refund1, forfeit0, forfeit1)`, `Settled(positionKey, fromIndex, toIndex, earned0, earned1)`, `Claimed(positionKey, to, amount0, amount1)`.

Errors are custom and named for the broken rule: `NotRegistered`, `DirectInitialize`, `DynamicFeeRejected`, `BandTooWideForSpacing(stepBound, max)`, `ConfigOutOfBounds(field)`, `NotPositionOwner`, `NotPoolManager`.

## 13. Rounding policy

| Site | Direction | Reason |
|---|---|---|
| Depth `D` (meter) | up, per step | Pool semantics; makes `sum of c <= D`. |
| Contribution `c` | down, once | Never over-credits. |
| Entry rate `w` | down | Never over-credits. |
| Earnings, forfeits | down | Same formula on both sides of the ledger, so forfeits equal earnings exactly. |
| Rate `r` | down | Favors takers by under one pip. |
| Fee | up | Favors the liquidity being paid; dust swaps are waived instead. |
| Refund | down | Favors the remover by under one unit per block. |
| Decay of `W` | down | Releases withheld credit slightly early. |
| Step bound (`stepBound`) | down, on the sqrt and on the tick | Both can only widen the spanned ticks `R`, so the bound errs high and a registered walk always completes (M-03). |

Bunni v2 lost about $8.4M in September 2025 to rounding directions that were safe in isolation and unsafe in combination. The combined property is D-01, checked by every invariant engine.

## 14. Known limitations

1. `W` is a scalar measured at the withdrawal's open price and does not follow the price. For roughly `H` blocks after a large aged withdrawal, a swap-caused shortfall up to the decayed `W` is not priced. A ghost book that follows the price would remove this at the cost of walking it every open.
2. After `W` decays, aged LPs who left together can raise the rate. This is scarcity pricing, capped by `maxRatePips` and by routing.
3. On pools with competing venues, aggregators route thin-side flow elsewhere while the surcharge is on. There the surcharge mostly protects the remaining depth rather than collecting revenue. Revenue is a primary-venue story: issuer-curated pools where the token trades mainly here.
4. The rate is fixed per block; depth changes within a block are ignored by design.
5. Positions not created through the PositionManager can be claimed only by their sender.
6. A hook is part of the `PoolKey`, so existing pools cannot adopt LOWTIDE. New pools, launches and issuer-curated pools can.
7. Fee-on-transfer and rebasing tokens are unsupported.
8. Settlement costs one entry read per surcharged block since the position last settled, paged. Appendix A removes that cost.
9. `createPool` is permissionless and a `PoolKey` initializes once, so the first caller fixes a key's config and starting price. A squatter can bind the canonical pair, fee and spacing to a config within the SPEC 2.1 bounds that the intended curator would not choose. The bounds cap the damage at `maxRatePips` of 5%. Integrators and LPs read `configOf(poolId)` before routing or providing liquidity, and a curator can register the same pair under another fee or spacing.

## 15. Amending this spec

Change this file first, then `docs/PROPERTIES.md`, then `reference/`, then code and tests, in one commit titled `spec: <change>`. Bump the version line. A change that alters a formula updates Appendix B by rerunning `python3 -I reference/spec_examples.py`.

## Appendix A: Band-growth accelerator (stretch, Phase S1)

Goal: O(1) settlement for positions with no liquidity change since their last snapshot, equal to the entry list within rounding. The entry list stays the ground truth and the fallback.

For each side, write `F_ask(p) = p` and `F_bid(p) = -(2^192 / p)` (both increasing), so that `c = L * (F(clamp(u)) - F(clamp(l))) / 2^96` with `clamp` to `[X_e, Y_e]`, where `X_ask = p_e`, `Y_ask = e_ask(e)`, `X_bid = e_bid(e)` and `Y_bid = p_e`. For a tick `t` with sqrt price `p_t`:

`H(t) = sum over e with X_e > p_t of w_e F(X_e) + F(p_t) * Inside(t) + sum over e with Y_e < p_t of w_e F(Y_e)`

`Inside(t) = G - AboveX(t) - BelowY(t)`, with `G = sum of w_e`.

Each of `AboveX` (weights `w` and `w F(X)`) and `BelowY` (weights `w` and `w F(Y)`) is kept per initialized tick with Uniswap's fee-growth-outside convention: initialize "outside" to the global value when the pointer is at or above the tick and to zero otherwise, and flip `outside = global - outside` when the pointer crosses the tick. The pointers are the three prices `p * sqrt(1 - x)`, `p` and `p * sqrt(1 + x)`. Processing an entry moves the pointers to the entry's band, flipping crossed ticks, then accumulates the globals. Under that convention `Inside(t)` is the exact sum since the tick was initialized, so the middle term is computed with `mulDiv` on a true value, and the other two carry constant offsets that cancel in snapshot differences. A position's credit since its snapshot is `L * delta(H(u) - H(l)) / 2^192`, rounded down.

Liveness rule: pointer moves are paged through a permissionless `advance(poolId, maxFlips)` and never run inside swaps. A position uses the fast path only when the accelerator has processed past its cursor and it has one segment since its snapshot; otherwise it settles through the entry list. Ship criterion: property D-05b holds on every invariant run in CI, and the gas table shows the win. If either fails, the accelerator does not ship.

## Appendix B: Worked numbers

Output of `python3 -I reference/spec_examples.py` (target 100,000, threshold 25%, maximum rate 1.00%, `H = 300`).

| Case | Inputs | Result |
|---|---|---|
| B.1 Rate | priced depth 75,000 / 67,500 / 60,000 / 30,000 / 0 | 0 / 1,000 / 2,000 / 6,000 / 10,000 pips |
| B.2 Exact input | gross 10,020 at 2,000 pips | fee 20, net to pool 10,000 |
| B.2 Exact output | net 10,000 at 2,000 pips | fee 20, swapper pays 10,020 |
| B.2 Dust | gross 1 at 10,000 pips | fee waived |
| B.3 Distribution | surcharge 20, depth 60,000, contributions 40,000 and 20,000 | 13 and 6, dust 1 |
| B.4 Spoof | depth 60,000, spoof adds 30,000, volume 40,000 spoofer plus 10,000 others | rate 0 with spoof, 2,000 without; saved 80, refund 100, net -20 |
| B.5 Withheld | aged withdrawal of 30,000 from 90,000 | rate 0 at +0, +150 and +300 blocks; 1,000 pips at +600; 1,500 at +900 |
