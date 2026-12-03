# LOWTIDE Mechanism Specification

Version 1.1.25, 2026-12-03. Status: normative.

Code, tests, scripts and documentation conform to this file. Where they disagree, this file is right until it is amended through the process in section 15. Every rule here has a property ID in `docs/PROPERTIES.md`; a rule without a property is a bug in this spec.

## 0. The mechanism in one paragraph

LOWTIDE is a Uniswap v4 hook that makes executable depth the unit of both price and pay. At the first hook call of every block it measures, exactly, how much input it takes to move the pool's price 2% up and 2% down. When that depth, plus depth recently withdrawn by established LPs, falls short of a curator's target, swaps that consume the short side pay a surcharge. The surcharge is collected as hook-owned ERC-6909 claims and paid, block by block, to the liquidity that was present at that block's open, pro rata to each position's exact contribution to the short side's band depth. Liquidity that leaves within `k` blocks keeps nothing it earned and refunds the surcharge discount its presence created, alone or together with the other young liquidity in the book. Every position carries an on-chain receipt of what it supplied, earned, withdrew and refunded during shortfalls, which other contracts can read.

## 1. Terms

| Term | Definition |
|---|---|
| Side | `BID`: the price falls, `zeroForOne` swaps, token0 is the input. `ASK`: the price rises, `oneForZero` swaps, token1 is the input. |
| Open | The first hook callback for a pool in a block (`beforeAddLiquidity`, `beforeRemoveLiquidity` or `beforeSwap`). Nothing in the block precedes it. |
| Open price `p_b` | `slot0.sqrtPriceX96` read at the open of block `b`. |
| Band | `[p_b * sqrt(1 - x), p_b * sqrt(1 + x)]` in sqrt-price, `x = bandBps / 10_000`. The bid edge is `e_bid(b) = p_b * sqrt(1 - x)`, the ask edge `e_ask(b) = p_b * sqrt(1 + x)`, both computed by one function, `_bandEdges(p_b, bandBps)`, in this order: rounded down (section 13), clamped into `[MIN_SQRT_PRICE + 1, MAX_SQRT_PRICE - 1]`, the tightest price limits a v4 swap accepts, then capped at `p_b`: `e_bid = min(p_b, max(floor(p_b * sqrt(1 - x)), MIN_SQRT_PRICE + 1))` and `e_ask = max(p_b, min(floor(p_b * sqrt(1 + x)), MAX_SQRT_PRICE - 1))`. For `p_b` in `[MIN_SQRT_PRICE + 2, MAX_SQRT_PRICE - 2]`, `e_bid < p_b < e_ask` and both edges are valid v4 swap limits; at `p_b <= MIN_SQRT_PRICE + 1` (including `MIN_SQRT_PRICE`, which `initialize` accepts) `e_bid = p_b`, and at `p_b = MAX_SQRT_PRICE - 1` `e_ask = p_b` (property M-06). |
| Depth `D_s(b)` | The pre-fee input, in side `s`'s input currency, that moves the price from `p_b` to `e_s(b)` through the live tick book, computed with v4-core's own swap-step arithmetic (section 4). |
| Withheld `W_s` | Band contribution of aged liquidity withdrawn recently and not yet added back, decaying with half-life `H` (section 5). |
| Forfeited depth `X_s(b)` | The contributions at `p_b` of the young amounts removed in block `b` that were present at its open (section 8.2). Block `b`'s entry rate divides by `D_s(b) - X_s(b)`, the depth that will be credited. |
| Priced depth `P_s(b)` | `D_s(b) + W_s(b)`. The quantity the rate is computed from. |
| Target `T_s` | The curator's required depth for side `s`, in that side's input currency. |
| Rate `r_s(b)` | The surcharge rate for side `s` during block `b`, in pips (1,000,000 = 100%): set at the open, and raised only by young exits earlier in the block (section 5.3). |
| Contribution `c(L, [l, u), b, s)` | The closed-form share of `D_s(b)` supplied by liquidity `L` on ticks `[l, u)`, rounded down (section 4.4). |
| Entry | The record of a closed block that collected surcharge: `(block, p_b, w_bid, w_ask)`. |
| Lot | Liquidity added to a position in one block. A lot is young while `block.number - addBlock < k`. |
| Refund | What a young exit pays back: the surcharge discount its presence created, alone or as its share of the joint discount of all young liquidity (section 8.3). |
| Forfeit | What a young exit gives up: everything it earned while young (section 8.2). |
| Receipt | The cumulative per-position record of section 9. |

## 2. Parameters

### 2.1 Per pool, fixed at `createPool`

| Name | Type | Default | Bounds | Meaning |
|---|---|---|---|---|
| `bandBps` | `uint16` | 200 | 50 to 1,000 | Half-width `x` of the band. 200 is the industry's plus or minus 2% depth. |
| `thresholdBps` | `uint16` | 2,500 | 0 to 9,000 | Shortfall `s0` below which the rate is zero. |
| `maxRatePips` | `uint24` | 10,000 | 1 to 50,000 | Rate at zero priced depth. 10,000 pips is 1.00%. |
| `halfLifeBlocks` | `uint32` | 60 | 1 to 2^24 | Half-life `H` of withheld depth. 60 blocks is about one minute on Unichain. |
| `minStayBlocks` | `uint16` | 128 | 1 to 256 | `k`, the age below which liquidity is young. 128 blocks is about two minutes on Unichain. |
| `targetBid` | `uint128` | none | greater than 0 | `T_bid`, in token0. |
| `targetAsk` | `uint128` | none | greater than 0 | `T_ask`, in token1. |
| `curator` | `address` | caller | any | Recorded for receipts and events. Holds no privileges in v1. |

### 2.2 Global constants

| Name | Value | Meaning |
|---|---|---|
| `MAX_WALK_STEPS` | 32 | Steps per side the meter may take. Registration guarantees a full walk fits (section 2.3). |
| `RING_SIZE` | 256 | Block records kept for exit pricing. Must be at least the largest `minStayBlocks`. |
| `RATE_SCALE` | 2^96 | Fixed-point scale of entry rates `w`. |
| `PIPS` | 1,000,000 | Rate denominator. |
| `EXPIRY_PER_OPEN` | 8 | Young lots the open expires from the FIFO queue (section 8.1). A permissionless `expire(poolId, n)` catches up the rest. |
| `POINTER_WORDS_PER_OPEN` | 32 | Bitmap words the open moves the young pointer across (section 8.3). A permissionless `advancePointer(poolId, words)` finishes a longer move. |
| `POINTER_CROSSINGS_PER_OPEN` | 256 | Initialized ticks the open's pointer move crosses at most, alongside the word bound, so gas stays bounded on a dense book (section 8.3). |

### 2.3 Pool registration

`createPool(PoolKey key, uint160 sqrtPriceX96, PoolConfig cfg)` is the only way to bind a pool to LOWTIDE. It:

1. requires `key.hooks == address(this)` (else `NotRegistered`) and a static LP fee (else `DynamicFeeRejected`; LOWTIDE never touches the LP fee);
2. validates every bound in 2.1 (else `ConfigOutOfBounds(field)`, naming the first field that fails, in table order);
3. requires `key.tickSpacing` within v4-core's `[MIN_TICK_SPACING, MAX_TICK_SPACING]` (else v4-core's own `TickSpacingTooSmall` or `TickSpacingTooLarge`, raised before `stepBound` divides by it), then `stepBound(bandBps, key.tickSpacing) <= MAX_WALK_STEPS` (else `BandTooWideForSpacing(stepBound, MAX_WALK_STEPS)`), where `stepBound` is ported unchanged from KEEL `MandateLib.stepBound` (commit `c9a5533`): the wider, downward side spans `R` ticks, and a walk takes at most `R / tickSpacing + 3` steps whatever the book contains;
4. stores `cfg` under the pool id, with `curator` set to the caller when it is the zero address, emits `PoolRegistered`, and calls `poolManager.initialize(key, sqrtPriceX96)`. A second `createPool` for an initialized key reverts inside the PoolManager and leaves the stored config unchanged.

`beforeInitialize` reverts unless `sender == address(this)` and a config exists for the pool. Consequence: a registered pool's walk always completes, so the capped branch of the meter is unreachable (property M-03). At plus or minus 2%, any tick spacing of 7 or more registers.

## 3. The open

`_openBlock(PoolKey key)` runs inside `beforeAddLiquidity`, `beforeRemoveLiquidity` and `beforeSwap` whenever the pool's stored open is from an earlier block. It is the only code path that walks the tick book. In order:

1. **Close the previous open block `q`.** For each side with `S_s(q) > 0`: if `D_s(q)` is exact and `D_s(q) - X_s(q)` is nonzero, set `w_s(q) = floor(S_s(q) * RATE_SCALE / (D_s(q) - X_s(q)))`, where `X_s(q)` is the forfeited depth of section 8.2; otherwise carry `S_s(q)` forward into block `b`'s `S_s`. If either `w_s(q)` is nonzero, append `Entry{q, p_q, w_bid, w_ask}` and write its index into `q`'s ring record when one exists. Carried surcharge joins the next block's `S` and is paid to the liquidity present at the next open whose depth is exact and nonzero: it rewards whoever refills the side, which can be liquidity that arrived after the charged swaps (section 14).
2. **Read the open price** `p_b` and the active liquidity from the PoolManager through `StateLibrary`.
3. **Read withheld depth** at block `b` (section 5.2). The open reads the decayed value; it never writes it back.
4. **Measure both sides** (section 4). The walk is `FULL` when the ring is active (some lot is younger than `k`, section 8) and `EARLY_STOP` otherwise. An early-stop walk ends as soon as accumulated depth reaches `T_s * (1 - s0) - W_s`, which proves the rate is zero without walking the rest of the band. Before measuring, the open expires up to `EXPIRY_PER_OPEN` matured lots and moves the young pointer to `p_b`; a `FULL` walk also walks the ghost book of young liquidity alongside the pool and yields `Yhat_s(b)` (section 8.3).
5. **Price both sides** (section 5.3). A declined measurement (section 4.3) prices its side at zero.
6. **Store the open**: `{block, p_b, D_bid, D_ask, flags, P_bid, P_ask, r_bid, r_ask, S_bid, S_ask}`, and, when the ring is active, a ring record `{block, p_b, exactness flags, entryIndex = none, P_bid, P_ask, V_bid = 0, V_ask = 0, Yhat_bid, Yhat_ask, F_bid = 0, F_ask = 0, X_bid = 0, X_ask = 0}` at slot `b % RING_SIZE`, where `Yhat_s` is the ghost book's band depth at this open (section 8.3). Per side the flags say `exact` (the walk reached the band edge, so `D_s` is the band depth), `proven` (an early-stop walk reached its target, so `D_s` is a lower bound and the rate is zero, M-07) or neither (declined, section 4.3). Priced depths are stored saturated at `2^128 - 1`; every target is below `2^128`, so saturation never changes `r`, and exit pricing (section 8.3) reads a saturated `P` only on sides whose rate was zero.

The cache lives in storage keyed by block number. Transient storage resets per transaction, so it cannot carry a per-block measurement.

## 4. The meter

### 4.1 Quantity

`D_s(b)` is the sum, over the steps of an exact-input replay with an unbounded amount from `p_b` to `e_s(b)`, of each step's pre-fee `amountIn` from `SwapMath.computeSwapStep`. Every step reaches its step target, so the sum equals `getAmount0Delta` (bid) or `getAmount1Delta` (ask) summed per interval with the pool's rounding (up). Zero-liquidity intervals cost nothing to cross; that is pool semantics.

At the extremes of the price domain the clamp in section 1 can put a side's edge at `p_b` (`p_b <= MIN_SQRT_PRICE + 1` for the bid, `p_b >= MAX_SQRT_PRICE - 1` for the ask). That side's band is then empty: the walk takes no step, `D_s(b) = 0`, no swap on that side can execute at `p_b`, and any surcharge `S_s` collected on it later in the block carries forward under section 3 step 1.

### 4.2 Implementation

Port KEEL `DepthLib.walk` (commit `c9a5533`) with its step accounting, its `anchorMismatch` and `exhausted` states and its early stop at `depthTarget`. Replace the external `ITickSource` calls with internal `StateLibrary.getTickBitmap` and `StateLibrary.getTickLiquidity` reads (`extsload`), which saves an external call per step. The band edges come from one function, `_bandEdges(p_b, bandBps)`, used by the meter, the closed form and every test.

### 4.3 Decline, never guess

If a walk reports `anchorMismatch`, `exhausted` or `capped`, the side's rate for the block is zero, it carries neither flag, its stored `D` and `P` are zero rather than values from the partial walk, and the hook emits `MeasurementDeclined(poolId, side, reason)`. No price is ever computed from a partial walk (property M-08). `capped` is unreachable for registered pools (section 2.3); the branch stays as defense in depth, and property M-03 shows it cannot fire on any registered configuration. `anchorMismatch` cannot arise from state the PoolManager builds through its own operations, because v4-core keeps active liquidity equal to the net liquidity of the positions in range, so no crossing can drive it below zero; M-08 reaches the branch by overwriting a real pool's stored active liquidity in a test. `exhausted` is reachable on a registered pool: near `MIN_SQRT_PRICE`, liquidity below the price that cost little token1 to mint can need more than `2^128 - 1` token0 to cross the bid band, and M-08 builds such a book. The PoolManager could not execute that swap either, since its amounts are `int128`.

### 4.4 Contribution, closed form

`c(L, [l, u), b, s) = contributionAt(L, sqrtAt(l), sqrtAt(u), p_b, e_s(b))`, ported from KEEL `DepthLib.contributionAt`: `L * (sqrt(min(e, upper)) - sqrt(max(p, lower)))` in token1 upward, `L * (1/sqrt(max(e, lower)) - 1/sqrt(min(p, upper)))` in token0 downward, one rounding, down. Because the meter rounds up per step and the closed form rounds down once, the sum of all positions' contributions never exceeds `D_s(b)`, and, for a walk of at least one step, `D_s(b) - sum c < steps + n` (on an empty band, section 4.1, all three are zero), where `steps` is the walk's step count and `n` the number of positions with liquidity in the band, that is, a nonzero real-valued contribution, even one that rounds down to zero (property M-04). Each step's input is linear in the liquidity active over it, so the real-valued step inputs and the real-valued contributions have the same sum; each ceiling adds under one unit per step and each floor removes under one unit per position. The first inequality, `sum c <= D_s(b)`, is what makes every payout in section 7 solvent; the second bounds the dust of section 7.5.

## 5. Pricing

### 5.1 Withheld depth

When aged liquidity `x` leaves a position at block `b`, `W_s += c(x, range, b, s)` for both sides, measured at block `b`'s open price. Young liquidity never adds to `W` (section 8 prices it instead). Every add consumes `W`: when liquidity `x` is added at block `b`, `W_s = max(W_s(b) - c(x, range, b, s), 0)` for both sides, rebased at `b` as section 5.2 rebases a withdrawal. Withheld depth stands for depth that left and has not come back; depth that comes back, from any position, is counted once, in `D`, never also in `W`. The amount an add consumes, `u_s = min(W_s(b), c(x, range, b, s))`, is stored on its lot (section 8.1). When a removal at block `b'` draws a young part `x_l` from lot `l` holding liquidity `L_l`, it gives that share back: `W_s += decay(floor(u_s(l) * x_l / L_l), b' - l.addBlock)` (section 5.2's decay, from the lot's add block), and `u_s(l)` falls by `floor(u_s(l) * x_l / L_l)`. Parts drawn from matured lots give nothing back: their depth is aged, and their removal adds its contribution to `W` as any aged removal does. So an add and a young removal of the same lot leave `W` where it was, decayed, and adding and removing liquidity can never erase withheld depth (property R-05). Effect: an aged withdrawal leaves priced depth unchanged at the price where it happened, up to the M-04 gap `g` (the walk's step count plus the positions in the band at the open: the meter rounds up per step while `W` adds the floored contribution), so withdrawals alone never switch the surcharge on: at the next open, before decay, priced depth lies within `g` of this open's, and the rate within `[rate(P + g), rate(P - g)]` (property R-04). That is at most 1 pip above this open's rate whenever `T * (10,000 - s0) >= maxRatePips * g * 10,000`; the 1-pip case is rounding down at an emptied band (section 14, item 19), and removing and re-adding the same depth never inflates priced depth (property R-08).

### 5.2 Decay

Withheld depth is stored per side as `(W0, b0)` and written only by liquidity changes: aged withdrawals and young exits add to it, adds consume it. Its value at block `b` is

`W(b) = W0 * expWad(-ceil((b - b0) * LN2_WAD_UP / H)) / 1e18`

using Solady's `FixedPointMathLib.expWad`, with `LN2_WAD_UP = 693147180559945310`, `ln 2` in 18-decimal fixed point rounded up. The exponent's magnitude rounds up and the product rounds down (section 13); `expWad` itself is an approximation with no guaranteed rounding direction, and its error is covered by the R-06 tolerances below rather than by a floor. Accrual saturates `W0` at `2^128 - 1`, so an aged removal can never revert on it. A withdrawal at block `b` sets `W0 = W(b) + c` and `b0 = b`; opens only read `W(b)`. Because the decay is multiplicative, rebasing at each withdrawal never changes how earlier withdrawals decay: every withdrawn unit halves after exactly `H` blocks, within rounding, and there is no block where the credit drops off a cliff (property R-06). The factor is an 18-decimal fixed-point number, so its relative error is about `10^-18`; R-06 therefore states its halving and composition bounds as one or two units plus `W0 / 10^17`, ten times that error, which is exact to the unit for `W0` below `10^17` and negligible relative to `W0` above it. Writing the decayed value back at every open would compound rounding and is forbidden.

### 5.3 Rate

With `den = T_s * (10_000 - thresholdBps)` and `num = den - P_s * 10_000`:

`r_s = 0` if `num <= 0`, else `r_s = floor(maxRatePips * num / den)`.

The rate is zero until the shortfall `1 - P/T` exceeds the threshold, then rises linearly to `maxRatePips` at zero priced depth. Because the rate rounds down (section 13), just past the threshold it stays zero while the unrounded rate `maxRatePips * num / den` is below one pip, as in Appendix B.8; it is nonzero exactly when `maxRatePips * num >= den` (property R-01). This is the shape Balancer v3 StableSurge uses; the input is new. `r_bid` applies only to `zeroForOne` swaps and `r_ask` only to `oneForZero` swaps.

**Within the block.** The rate is fixed at the open and can only rise. A young exit in block `b` removes depth the open measured; its contribution joins the forfeited depth `X_s(b)` (section 8.2), and every later swap in `b` on side `s` pays `rate_s(max(P_s(b) - X_s(b), 0))` with this section's floor. `X` only grows within a block and the ramp falls as priced depth rises, so the rate a swap pays is never below the open's, and liquidity that leaves before the block's swaps cannot leave behind the rate its presence suppressed (property R-03).

## 6. Collection

### 6.1 Exact input (`amountSpecified < 0`) on a side with `r > 0`

`A = min(-amountSpecified, 2^128 - 1)`, `fee = ceil(A * r / (PIPS + r))`, waived to zero if `fee >= A`. The cap keeps the fee within the `int128` the hook returns: v4 settles in `int128`, so no swapper can pay for a larger input, and capping rather than waiving means an inflated `amountSpecified` cannot dodge the fee. `beforeSwap` returns `toBeforeSwapDelta(int128(fee), 0)`, so the pool swaps `A - fee`, and the hook settles its delta with `poolManager.mint(address(this), inputCurrency.toId(), fee)`. The fee is `r` applied to the net input that reaches the pool when the swap fills. It is fixed from `A` at `beforeSwap`, because v4 lets a hook charge the input currency of an exact-input swap only there (`afterSwap` returns its delta in the output currency); a swap that stops at its price limit still pays the whole fee (section 14).

### 6.2 Exact output (`amountSpecified > 0`) on a side with `r > 0`

`afterSwap` reads the net input `N` the swapper owes in the input currency from the swap's `BalanceDelta`, sets `fee = ceil(N * r / PIPS)`, returns `int128(fee)` as the unspecified delta (the input currency), and mints `fee` to itself.

### 6.3 Bookkeeping

`S_s(b) += fee`. When the ring is active, `V_s(b) += N` for every swap on side `s`, surcharged or not, and `F_s(b) += fee`, the fees actually charged on that side (fees only, never refunds or forfeits), in the ring record, which is where exit pricing reads it (the open state holds no `V`). `N` is the net input that actually reached the pool, read from the swap's `BalanceDelta` in `afterSwap` for both swap types. For a surcharged swap, emit `Surcharged(poolId, side, sender, N, fee)`. `S` and `V` are stored as `uint128` and saturate at `2^128 - 1` rather than revert, so bookkeeping never blocks a swap; custody can exceed `S` only after `2^128` base units of fees in one block.

Sign conventions are verified, not assumed: tests assert that an exact-input swapper pays exactly `A`, an exact-output swapper receives exactly `amountSpecified`, the pool receives exactly the net input, and the hook's ERC-6909 balance rises by exactly `fee` (properties C-02 and C-03).

### 6.4 Never charged

Swaps on a side whose rate is zero, swaps whose fee would consume the whole input, exact-output swaps whose net input is zero (they cross only empty liquidity up to their limit), donations, and liquidity actions, except the young-exit refund of section 8.

## 7. Distribution

### 7.1 Earning rule

For an entry at block `q` and a position with liquidity `L_q` at the open of `q`:

`earned_s = floor(c(L_q, range, q, s) * w_s(q) / RATE_SCALE)`, paid in side `s`'s input currency.

Liquidity that was not present at the open of `q` earns nothing from `q`. Same-block JIT liquidity is never present at an open, so it earns nothing by construction (property D-03).

### 7.2 Segments

Every liquidity change at block `b` appends `Segment{fromBlock: b, liquidity: L_after}` to the position. For an entry at block `q`, `L_q` is the liquidity of the last segment with `fromBlock < q`, or zero if there is none. Settlement deletes segments it has passed.

### 7.3 Settlement

`settle(PoolId poolId, bytes32 positionKey, uint256 maxEntries)` is permissionless. A position is identified by its pool and its v4 position key `keccak256(sender, tickLower, tickUpper, salt)`: v4 keys are unique only within a pool, so the same sender, ticks and salt in two LOWTIDE pools are two positions. It processes entries from the position's cursor up to `maxEntries` of them, adds earnings to `owed0` and `owed1`, updates the receipt, and advances the cursor. Results never depend on page size (property D-06). `owed` is stored as `uint128` per currency and saturates at `2^128 - 1` rather than revert, so settlement never blocks; earnings past the cap would stay in the hook as dust, which no real token supply reaches. Liquidity changes never wait for settlement: a change only appends a segment (property D-07).

### 7.4 Claims

`claim(PoolId poolId, bytes32 positionKey, address to, uint256 maxEntries)` settles, then pays `owed` by unlocking the PoolManager, burning the hook's ERC-6909 claims and taking the tokens to `to`. Only the owner may claim: `IERC721(positionManager).ownerOf(uint256(salt))` when the position's sender is the PositionManager, the sender otherwise. `hookData` never carries identity. `claim` is non-reentrant and `unlockCallback` accepts only the PoolManager.

### 7.5 Conservation and solvency

Per currency, at all times:

`collected = claimed + owed + pending + open + dust`

where `collected` is every fee and refund minted to the hook in that currency, including refund parts converted into it from the other side's currency (section 8.3), `pending` is the earnings of existing entries not yet settled (computed by the test oracle), `open` is the current block's `S`, including carried surcharge and redistributed forfeits, and `dust >= 0` is rounding. Forfeits are not collected: they move value from `owed` or `pending` into `open`, so they preserve the identity. The hook's ERC-6909 balance always covers `owed + pending + open` (properties D-01 and D-02).

**Dust bound.** Take one closed block `q` and side `s` with `S > 0`, an exact `D` and a nonzero `D - X`, whether or not it appended an entry (when `w` floors to zero on both sides no entry is appended and all of `S` is dust); call it `e`. In that side's currency: surcharge `S_e > 0`, entry denominator `D_e = D - X` (the exact depth less the forfeited depth of section 8.2) over `k_e` steps, `n_e` positions with liquidity in the band (section 4.4), each young part whose position keeps liquidity counted once more, `Q = RATE_SCALE`, `w = floor(S_e * Q / D_e)`, and `dust_e = S_e - sum of floor(c_i * w / Q)` over the credited contributions `c_i`. A young exit's own contribution is credited to no one and leaves the denominator with it; a position that keeps `L - x` is credited `c(L - x) >= c(L) - c(x) - 1`, and `c(L - x) + c(x) <= c(L)` because a sum of floors never exceeds the floor of the sum. So the credited contributions sum to at most `D_e` and to more than `D_e - (k_e + n_e)` whenever section 4.4 applies. Then:

1. each earning is a floor, so `sum of earnings >= sum c * w / Q - n_e`;
2. `w > S_e * Q / D_e - 1`, so `sum c * w / Q >= sum c * S_e / D_e - sum c / Q` (equal when `sum c = 0`);
3. `D_e > 0` means the walk took at least one step, so section 4.4, with the forfeited depth removed as above, gives `sum c > D_e - (k_e + n_e)`, and since `S_e > 0`, `sum c * S_e / D_e > S_e - S_e * (k_e + n_e) / D_e`;
4. and `sum c <= D_e`, so `sum c / Q <= D_e / Q`.

Together, `dust_e < n_e + D_e / Q + S_e * (k_e + n_e) / D_e`. For `D_e < 2^96` this is

`dust_e < n_e + 1 + ceil(S_e * (k_e + n_e) / D_e)`,

and for any `D_e` the `1` becomes `ceil(D_e / 2^96)`. Per currency, summed over every such closed (block, side) pair in that currency, `0 <= dust <= sum over e of (n_e + ceil(D_e / 2^96) + ceil(S_e * (k_e + n_e) / D_e) - 1)` (property D-01). The term `S_e * (k_e + n_e) / D_e` is why dust is not bounded by a count of positions: on a thin side with a large surcharge, the gap of section 4.4 is a large share of `D_e`, and the surcharge on that share stays in the hook. It is never paid out, so it costs solvency nothing.

## 8. Exit pricing

### 8.1 Lots

Every add creates `Lot{addBlock: b, liquidity: x, consumedBid: u_bid, consumedAsk: u_ask}`, where `u_s` is the withheld depth the add consumed (section 5.1); adds to one position in one block merge into one lot, which keeps a stable index and sums its `u_s`. A removal at block `b` consumes the youngest lots first. The part drawn from lots with `b - addBlock < k` is young and priced by sections 8.2 and 8.3; the rest is aged. A lot leaves the ghost book only when its liquidity is removed or it is expired; until then it stays a lot even past `k`, and expiry merges what remains of it into the aged remainder. The pool tracks `youngUntil = max(addBlock + k)`; the ring is active while `block.number < youngUntil`.

**Ghost book.** Young liquidity is also kept in a second tick book: `youngNet[tick]`, the young `liquidityNet` at each tick, and a young pointer `{tick, active}` holding the young liquidity active at the tick it holds: the last open's `slot0` tick, or, while it lags (section 8.3), the tick it reached. It needs no price: the ghost walk starts from the open's own price. Every range test and crossing follows v4's own convention for that tick: a range `[l, u)` is active when `l <= tick < u`, and moving from tick `t0` to `t1` crosses each initialized tick `t` with `t0 < t <= t1` upward (adding `youngNet[t]`) or `t1 < t <= t0` downward (subtracting it). An add writes `+x` at its lower tick and `-x` at its upper tick, and adds `x` to `active` when its range contains the pointer's tick. Every removal, young or aged, reverses the ghost amount of each unexpired lot it consumes, and an expiry reverses whatever liquidity its lot still holds (nothing, if it was removed). So the ghost book holds exactly the unexpired lots' liquidity, and because that liquidity is in the pool, the pool's own tick bitmap finds every nonzero `youngNet`.

**Expiry.** Each lot enters a FIFO queue once, at the first add of its position and block. Maturity `addBlock + k` never decreases in add order, so the head is always the next lot to mature. At each open of block `q`, the queue expires up to `EXPIRY_PER_OPEN` lots with `addBlock + k <= q`, removing whatever of them is still young from the ghost book. `expire(poolId, n)` is permissionless and expires up to `n` more. A lagging queue leaves matured liquidity in the ghost book, so it can only overstate `Yhat`. `Yhat` feeds refunds only, never the rate and never the distribution, and a lot's own refund and forfeit use its own `addBlock`, so a backlog changes nothing but the joint shares, and never lowers a lot's refund by more than rounding (section 8.4).

### 8.2 Forfeit

A removal at block `b` draws young parts `x_l` from lots `l` (section 8.1). At each block `q`, the removal's young amount present at `q`'s open is `Y_q = sum of x_l over the parts with l.addBlock < q`. For each side:

`F_s = sum over entries e with block(e) < b of floor(c(Y_block(e), range, block(e), s) * w_s(e) / RATE_SCALE)`.

The young draw is priced per block as one amount, so a removal costs one evaluation per ring record, bounded by `k`, however many lots it draws. The entries are found through the entry indexes stored in the ring records. This is the section 7.1 formula on the same entries applied to the young amount, so it equals what that amount earned priced as one amount; it is at most what the position earned at each entry and never less than the per-lot sum, because a sum of floors never exceeds the floor of the sum. The settled part is subtracted from `owed` up to what is still owed; whatever of it the owner has already claimed is taken, after the refund of section 8.3, from what remains of the removal's withdrawn principal (its delta less the LP fees it carries, since PositionManager rejects a removal whose principal goes negative) through `afterRemoveLiquidityReturnDelta`, in the side's own currency first and the remainder converted at the removal block's open price `p_b` with the rounding of section 8.3, and anything still uncollectable is waived, so a removal never reverts and a young exit keeps nothing it earned. For each part, every segment with `fromBlock >= l.addBlock` is reduced by `x_l`, so the unsettled part is never credited and the young amount is excluded from block `b`'s own entry; the remaining credit `c(L - Y_q)` plus the forfeit's `c(Y_q)` never exceeds `c(L)`, so nothing is paid twice. `c(Y_b, range, b, s)` at `p_b`, the contribution of the parts present at `b`'s open, is added to the forfeited depth `X_s(b)`, which leaves block `b`'s entry denominator (section 3 step 1): the share of `S_s(b)` that the young amount would have earned is paid to the rest instead of stranded in the hook. And `F_s` is added to `S_s(b)`, so it is redistributed to the liquidity present at block `b`'s open.

### 8.3 Refund

The refund prices the discount young liquidity created, alone and together, measured where that liquidity is at each block's open, so neither splitting a spoof into lots that each look harmless nor placing lots outside the band and letting the price reach them lowers what it pays back (property X-06).

**Young depth.** At each open of block `q`, the young pointer moves from the tick it last reached toward the current `slot0` tick across the initialized ticks of the pool's own bitmap, applying each tick's `youngNet`, and reads at most `POINTER_WORDS_PER_OPEN` distinct bitmap words and crosses at most `POINTER_CROSSINGS_PER_OPEN` initialized ticks. Several initialized ticks in one word cost one word, so a few dust positions cannot force a lag; a lag needs a move across more than `POINTER_WORDS_PER_OPEN` words or more than `POINTER_CROSSINGS_PER_OPEN` initialized ticks since the last open. When the young book is empty (no unexpired lots; the queue is current), young liquidity is zero everywhere, so the pointer moves to the open's `slot0` tick with `active = 0` at no cost and with no crossings. When the move does not reach the open's tick, the pointer lags: it keeps the tick it reached, and the open stores `Yhat_s(q) = D_s(q)` on both sides, which overstates `Yhat`, the safe direction (section 8.4), without walking the ghost book; the next open, or a permissionless `advancePointer(poolId, words)`, continues the move. No open's gas grows with the distance the price moved. A `FULL` walk then reads `youngNet` at each of its steps and accumulates `Yhat_s(q)`, the ghost book's depth from `p_q` to `e_s(q)` with v4's amount formulas rounded **down** per step, and stores it in record `q`. The ghost book is a subset of the pool's liquidity and its walk rounds down where the meter rounds up, so `Yhat_s(q) <= D_s(q) <= P_s(q)`. A lot counts in `Yhat_s(q)` exactly when it was added before `q`, has not been removed, and has not been expired.

**Per block.** For a ring record `q`, a side `s` whose depth at `q` was exact, and the removal's young amount `x = Y_q` present at `q`'s open (section 8.2) on `range`:

- `individual_s(q, x) = max(0, floor(V_s(q) * rate_s(max(P_s(q) - X_s(q) - c(x, range, q, s), 0)) / PIPS - F_s(q)))`: the discount `x` alone created, with its contribution `c` at `p_q` rounded down (section 4.4), where `X_s(q)` is the block's forfeited depth as it stands when the term is priced (final for `q < b`; for `q = b`, the exits earlier in the block). The ring record keeps `X_s(q)`.
- `J_s(q) = max(0, floor(V_s(q) * rate_s(max(P_s(q) - Yhat_s(q), 0)) / PIPS - F_s(q)))`: the joint discount of all young liquidity.
- `share_s(q, x) = ceil(J_s(q) * cup(x, range, q, s) / Yhat_s(q))`, or zero when `Yhat_s(q) = 0`, where `cup` is the section 4.4 closed form rounded **up**.

Young exits earlier in a block raised the rate the later swaps paid (section 5.3), so `F_s(q)` already includes that raise; subtracting `X_s(q)` in the individual term's counterfactual credits the raise to the exits that caused it, so a lot that stays, or leaves later, refunds its own discount and is never credited with another's. The joint term needs no `X`: `Yhat_s(q)` already counts every young lot present at the open, exited or not. Against the remover, the individual term can exceed a lot's own discount on volume that traded before another young exit in the same block, by at most that volume times the ramp's slope times `X`; it never falls short.

In both terms the counterfactual rate is unfloored: `rate_s(P - c)` and `rate_s(P - Yhat)` are the section 5.3 ramp without its final floor, `maxRatePips * num / den` as an exact fraction. What takers paid is `F_s(q)`, the fees actually charged on that side in block `q`, so the terms are exact however many times young exits raised the rate within the block, and a young amount still present is never charged for volume that already paid the raised rate. Each term is floored once, at the end, and never negative. So a term is never below what takers would have paid at the floored counterfactual rate less what they paid (Appendix B.8); it is against the remover, and it keeps `J` linear in `Yhat` past the threshold (section 8.4). A side whose measurement at `q` was declined (section 4.3) contributes nothing to that side's refund for block `q`: its depth is unknown, not zero.

**Total.** For a removal at `b`, for each side:

`R_s = sum over ring records q <= b with Y_q > 0 of max(individual_s(q, Y_q), share_s(q, Y_q))`

where the counterfactual `rate_s(.)` is the unfloored ramp above, evaluated on the stored priced depth, and `F_s(q)` the fees charged. A ring slot whose stored block is not `q` means no open happened in block `q`, so it contributes nothing. Because `cup` rounds up, each young amount's `cup` is at least its exact contribution; because the ghost walk rounds down, `Yhat_s(q)` is at most the exact contribution of all young liquidity at `q`. So the `cup` values of any partition of that liquidity into young amounts, whether by lot, removal or owner, sum to at least `Yhat_s(q)` while the queue is current, and their shares sum to at least `J_s(q)` however the liquidity is split. The individual term stays as a floor. A removal's young draw counts as one lot of its position for the argument of section 8.4.

**Never a lower bound.** Every record that prices a lot was written at an open where that lot was young, so the ring was active, SPEC 3 step 4 forced a `FULL` walk, and both `P_s(q)` and `Yhat_s(q)` are complete measurements unless that side was declined, in which case it contributes nothing.

**Currency.** A young position out of range withdraws a single token, so a refund capped in one currency could collect nothing. For each side, the lifetime blocks are processed in ascending order, and each block's part is taken in side `s`'s input currency while the removal's withdrawn amount in that currency lasts; both sides take their in-currency parts before any conversion. The remainder of each part is then converted at that block's open price `p_q`, rounding up against the remover with `FullMath.mulDivRoundingUp` at each step (a product with `p_q` can exceed 256 bits):

- token0 to token1: `ceil(ceil(a * p_q / 2^96) * p_q / 2^96)`;
- token1 to token0: `ceil(ceil(a * 2^96 / p_q) * 2^96 / p_q)`;

and taken in the other currency while the withdrawn amount left there lasts. The bid remainder draws only on token1 and the ask remainder only on token0, so the two conversions never compete and their order does not matter. Whatever remains is waived, so the refund never exceeds the withdrawal's total value and a removal never reverts (property X-05): a conversion whose result would exceed what is left in the other currency takes all of it without computing the excess. The withdrawn amounts here are the removal's principal, its delta less the LP fees it carries (section 8.2), and the refund is taken before the claimed-forfeit part of section 8.2, which draws on what remains. Refunds are taken through `afterRemoveLiquidityReturnDelta`, minted to the hook, and each part is added to the open surcharge pot `S(b)` of the currency it was taken in (`S_bid` for token0, `S_ask` for token1).

### 8.4 Why spoofing never profits

On Unichain, transactions are ordered by priority fee within each 200 ms flashblock, so a trader can add liquidity at the end of block `N`, swap at the top of block `N + 1` and withdraw. Anchoring the measurement at the first call of the block stops the same-block version; the refund stops the cross-block version; and the rate rising after a young exit (section 5.3) stops a spoofer that removes at the top of a block, before its swaps, so that the refund sees no volume: the swaps that follow pay the rate without the removed depth. The spoofer saves the discount on its own volume, but refunds the discount on all volume in the blocks it was present, and the joint term, measured on the ghost book at each open, charges young liquidity at least the discount all of it created together, however it is split and wherever it was added. Honest young liquidity in the book does not dilute this. With `Yhat <= P` and the counterfactual ramp unfloored, `J_s(q)` before its final floor is `V * rate_u(P) / PIPS - F_s(q)` plus a slope times `Yhat` once `P - Yhat` is below the threshold, and its intercept `V * rate_u(P) / PIPS - F_s(q)` is at most `V / PIPS` when no exit raised the rate, because each swap's fee is its volume times `rate_u(P)` floored, rounded up per swap; a raised rate only lowers the intercept, toward the volume the raise already charged. If that intercept is zero, in particular when the side was not charging at `q`, `J / Yhat` never falls as `Yhat` grows, so a spoofer's share per unit of depth is at least what it would pay alone, and an expiry backlog, which overstates `Yhat`, raises shares. If the intercept is positive, every lot's individual term carries the whole intercept plus its own slope, so a spoof's saving is covered, within the allowance below, by the individual terms of its lots when the intercept is at least one base unit, and by the rounded-up shares of its lots when it is smaller, and a backlog, which can only lower a share toward the slope, never takes a lot's refund below its current-queue value by more than rounding. So the spoofer's net is at most zero before gas up to one base unit (1 wei of the token) per swap and per block (fees round up per swap; each refund term is floored once), far below one swap's gas; it also forfeits whatever it earned while young; and a sole taker's refund equals its saving within that dust (properties X-02 and X-06, Appendix B.4 and B.6). Liquidity that stays `k` blocks never pays a refund or forfeits anything (property X-03).

### 8.5 Aged removals

Add the removed amount's contributions to `W` (section 5.1). If the side's rate in force at the removal is positive, add them to the receipt's `withdrawnInShortfall_s`. The rate in force is the rate a swap at that moment would pay: the open's `r_s(b)`, raised by any earlier young exit in the block (section 5.3), including the young part of the same removal, so splitting a removal into young and aged calls changes nothing.

## 9. Receipts

```solidity
struct Receipt {
    uint64 firstBlock;            // block of the position's first add
    uint64 lastChangeBlock;       // block of the latest liquidity change
    uint32 entriesPresent;        // entries in which the position had nonzero contribution
    uint32 youngExits;            // removals that drew any young liquidity (section 8.1), priced or not; saturates at 2^32 - 1
    uint128 earned0;              // settled earnings, token0 (bid side), gross of forfeits
    uint128 earned1;              // settled earnings, token1 (ask side), gross of forfeits
    uint128 suppliedBid;          // sum of bid contributions over entries with w_bid > 0
    uint128 suppliedAsk;          // sum of ask contributions over entries with w_ask > 0
    uint128 addedInShortfallBid;  // contribution of liquidity added while the bid rate in force > 0 (sections 5.3, 8.5)
    uint128 addedInShortfallAsk;
    uint128 withdrawnInShortfallBid; // contribution of aged liquidity removed while the bid rate in force > 0
    uint128 withdrawnInShortfallAsk;
    uint128 refunded0;            // refunds paid, token0
    uint128 refunded1;            // refunds paid, token1
    uint128 forfeited0;           // forfeits collected in token0, settled or not, including converted parts
    uint128 forfeited1;           // forfeits collected in token1, settled or not, including converted parts
}
```

Every field is cumulative and never decreases (property E-01). `receiptOf(poolId, positionKey)` returns settled values; `pendingReceipt(poolId, positionKey, maxEntries)` is a view that includes unsettled entries. A position is identified by its pool and its v4 position key, as for `settle` (section 7.3). Contracts that gate on receipts call `settle` first and compare two snapshots, never a single reading. The interface `IDepthReceipt` also carries `ownerOf(poolId, positionKey)`, the address `claim` pays (the position's sender, or the owner of its PositionManager NFT); `isSettled(poolId, positionKey)`, true when the position has no unsettled entry; `hasYoungLots(poolId, positionKey)`, true while any of its liquidity is younger than `k`; and the permissionless `settle` of section 7.3, so a consumer can settle and read in one call.

## 10. Consumer: `ReceiptGatedIncentives`

A sponsor (an issuer or a DAO incentive program) deploys the contract for one pool and one budget token, with `ratePerBidDepth`, `ratePerAskDepth` (budget-token units per `1e18` units of supplied depth) and `windowBlocks` fixed at construction; anyone may `fund` the budget. The owner of a position (`ownerOf`) calls `register(positionKey, maxEntries)`, which settles the position itself (`settle`, up to `maxEntries`), requires it settled (`isSettled`), and snapshots its receipt. After `windowBlocks`, `claimIncentive(positionKey, maxEntries)`, again by the owner, settles the same way, requires the position settled and holding no young liquidity (`hasYoungLots` false, so depth that could still exit young is never paid), and pays

`floor(ratePerBidDepth * dSuppliedBid / 1e18) + floor(ratePerAskDepth * dSuppliedAsk / 1e18)`

over the receipt's deltas since the snapshot, each side saturating at the remaining budget before the sum is capped by it, and pays zero if the window shows any refund, any forfeit, any withdrawal during a shortfall, or any young exit (`youngExits`), even one whose forfeit floored to zero. Each claim takes a new snapshot, so windows chain. `fund` credits the budget with what the contract actually received. `windowBlocks` is at most `2^32` and each rate at most `2^128`; supplied depth deltas are below `2^128`, so no payout product overflows and the per-side saturation is a plain minimum. Its errors are named for the broken rule: `NotPositionOwner`, `PositionNotSettled`, `PositionYoung`, `NoWindow` (no window registered), `WindowOpen(endBlock)`, `WindowTooLong` and `RateTooHigh`. It reads LOWTIDE only through `IDepthReceipt`. `register` and `claimIncentive` are non-reentrant (OpenZeppelin `ReentrancyGuardTransient`), because each settles the position through `IDepthReceipt.settle` before it writes the window: a receipt provider that called back could otherwise claim one window twice. Its purpose is to prove the receipt is a primitive another contract can price against (property E-04).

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

Events: `PoolRegistered(poolId, curator, cfg)`, `Opened(poolId, block, sqrtPriceX96, depthBid, depthAsk, pricedBid, pricedAsk, rateBid, rateAsk)`, `MeasurementDeclined(poolId, side, reason)`, `Surcharged(poolId, side, sender, netInput, fee)`, `EntryAppended(poolId, index, block, wBid, wAsk)`, `Withheld(poolId, positionKey, bidDepth, askDepth)`, `ExitPriced(poolId, positionKey, youngLiquidity, refund0, refund1, forfeit0, forfeit1)`, `Settled(poolId, positionKey, fromIndex, toIndex, earned0, earned1)`, `Claimed(poolId, positionKey, to, amount0, amount1)`.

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
| Refund, individual term and joint discount `J` | down, once; counterfactual rate unfloored, fees as charged, never negative | Never below the discount takers actually received (B.8); favors the remover by under one base unit per block; keeps `J / Yhat` monotone (8.4). |
| Young depth `Yhat` (ghost walk) | down, per step | With `cup` rounded up, the shares of any split sum to at least `J` (X-06). |
| Contribution for the joint share, `cup` | up, once | Same reason; against the remover. |
| Refund, joint share | up | Shares of any split sum to at least `J`, so splitting never lowers the refund (X-06). |
| Refund conversion | up, at each of its two steps | Against the remover, who chose to withdraw in the other currency. |
| Incentive payout (`ReceiptGatedIncentives`) | down, per side | Never above the sponsor's rate; the budget cap applies after. |
| `W` consumed by an add, given back by a young exit | consumed: exact (`min`); given back: down, on the share `u * x / L`, then down by the decay | A young exit never gives back more than its add consumed, so an add and a removal never raise `W`. |
| Decay of `W` | down, on the exponent's magnitude (up, with `LN2_WAD_UP`) and on the product; `expWad`'s own error is within the R-06 tolerance | Releases withheld credit slightly early. |
| Early-stop depth target (`_earlyStopTarget`) | up, on `T * (10_000 - thresholdBps) / 10_000`; then `W` subtracted; at least 1 | Exact, not lossy: for an integer `P`, `P >= ceil(X / 10_000)` exactly when `P * 10_000 >= X`, so a walk that reaches the target proves the rate is zero (M-07). The floor of 1 keeps the stop test meaningful, since a target of 0 means a full walk; when `W` alone clears the threshold the rate is zero whatever the depth. |
| Band edges `e_bid`, `e_ask` (`_bandEdges`) | down, on `sqrt(1 -/+ x)` (the same floor sqrt in 1e18 fixed point that `stepBound` uses) and on the product with `p_b`; then clamped into `[MIN_SQRT_PRICE + 1, MAX_SQRT_PRICE - 1]`, then capped at `p_b` | At `p_b = 2^96` the bid edge is exactly the price `stepBound` takes its tick from; at any other `p_b` flooring the product widens the bid band by under `1 / e_bid` relative, far below one tick, which the slack in `stepBound` absorbs, and M-03 is checked for every `p_b`, not only `2^96`. The ask side is narrower and fits the same bound. The clamp makes every edge of a non-empty side a valid v4 swap limit (M-06). |
| Step bound (`stepBound`) | down, on the sqrt and on the tick | Both can only widen the spanned ticks `R`, so the bound errs high and a registered walk always completes (M-03). |

Bunni v2 lost about $8.4M in September 2025 to rounding directions that were safe in isolation and unsafe in combination. The combined property is D-01, checked by every invariant engine.

## 14. Known limitations

1. `W` is a scalar measured at the withdrawal's open price and does not follow the price. For about `H` blocks after a large aged withdrawal, one minute at the default `H = 60`, a swap-caused shortfall up to the decayed `W` is not priced. `W` only has to stop an instant leave-and-surcharge trick; a real departure is priced within a minute, because gaming it requires LPs to stay out and forgo fees, which is genuine scarcity. A ghost book that follows the price would remove the window at the cost of walking it every open.
2. After `W` decays, aged LPs who left together can raise the rate. This is scarcity pricing, capped by `maxRatePips` and by routing.
3. On pools with competing venues, aggregators route thin-side flow elsewhere while the surcharge is on. There the surcharge mostly protects the remaining depth rather than collecting revenue. Revenue is a primary-venue story: issuer-curated pools where the token trades mainly here.
4. The rate is fixed per block; depth changes within a block are ignored by design.
5. Positions not created through the PositionManager can be claimed only by their sender. A PositionManager position is claimed by the owner of its NFT; once the NFT is burned, `ownerOf` reverts and its earnings can no longer be claimed. They stay counted in `owed`, so solvency is unaffected. Owners claim before they burn.
6. A hook is part of the `PoolKey`, so existing pools cannot adopt LOWTIDE. New pools, launches and issuer-curated pools can.
7. Fee-on-transfer and rebasing tokens are unsupported.
8. Settlement costs one entry read per surcharged block since the position last settled, paged. Appendix A removes that cost.
9. `createPool` is permissionless and a `PoolKey` initializes once, so the first caller fixes a key's config and starting price. A squatter can bind the canonical pair, fee and spacing to a config within the SPEC 2.1 bounds that the intended curator would not choose. The bounds cap the damage at `maxRatePips` of 5%. Integrators and LPs read `configOf(poolId)` before routing or providing liquidity, and a curator can register the same pair under another fee or spacing.
10. An exact-input swap that stops at its price limit pays the surcharge on its full specified input `A`, not on the smaller input that filled (section 6.1). v4 offers no input-currency delta after an exact-input swap. A swap-to-price call (a huge `amountSpecified` stopped by its limit) on a short side therefore owes a fee it cannot settle and reverts, though the bare pool would accept it (property C-05 states the exception). Routers and rebalancers that swap to a price, or quote with limits, should swap exact output, which pays only on what fills.
11. Surcharge collected while a side's exact depth was zero (an empty band) carries to the next exact open (section 3 step 1) and is paid to the liquidity present there, which can be liquidity added in the block after the charged swaps. Capturing it this way requires providing that depth at the next open, and from P5 a young exit forfeits what it earned, so a quick add-and-leave keeps nothing; one that stays `k` blocks has refilled the side.
12. A young exit raises the rest of its block's rate on its side (section 5.3), and a re-add in the same block is not present at that block's open, so it does not lower it back; letting it would reopen the remove-before-swap spoof. An LP can therefore remove a young lot as each block's first call and re-add it at once: the block then prices as if that lot were absent, while the re-added liquidity still fills swaps. Takers never pay more than they would if the lot did not exist, the extra surcharge goes to the liquidity present at the open less `X`, the cycler pays gas every block and its lot never ages, and its own refund and forfeit stay zero only because no volume preceded each exit. Liquidity that wants to count toward the rate stays put.
13. A forfeit's claimed part is taken from whoever removes the young liquidity (section 8.2). A PositionManager position sold while young carries its seller's claimed earnings: the buyer's young exit pays them back. A forfeit larger than the removal's principal is waived above the principal.
14. `ReceiptGatedIncentives` has no sponsor withdrawal: a budget once funded is spent only on claims. A sponsor that wants an exit funds in tranches.
15. `ReceiptGatedIncentives` keys a window by position, not by owner: a PositionManager NFT sold mid-window passes the whole window to the buyer, who claims it. Owners claim before they sell.
16. `ReceiptGatedIncentives` pays per entry in which the position supplied depth, and anyone can create an entry on a short side with a dust swap; the budget is then spent at a pace the caller picks rather than organic flow, pro rata to every registered position. It is a pacing effect, not a transfer: no position earns more per unit of depth than another.
17. A removal that draws on a long unexpired backlog of its position's matured lots walks them all; the permissionless `expire` clears the backlog in pages. A young removal at `k = 256` with a record in every block reads 256 ring records, several million gas (gas row `youngRemovalAtK`, at the default `k`).
18. An LP that repositions, removing aged liquidity and adding it back in another range, and then exits the new lot young pays a refund on a discount its lot did not create: while the lot is present it adds `c` to `D` and has taken `c` from `W`, so priced depth is the same with it or without it, but section 8.3 prices `P - c(Y)`. It errs against that LP and for takers, and only within `k` blocks of the add.
19. An aged withdrawal can raise the next open's rate by the change the M-04 gap allows: priced depth falls by less than `g`, the walk's step count plus the positions in the band, because the meter rounds up per step and withheld depth credits the floored contribution. At any target with `T * (10,000 - s0) >= maxRatePips * g * 10,000`, which every realistic target meets, that is at most 1 pip, and only at a band emptied down to rounding dust, where `rate(1)` floors to one pip below `rate(0) = maxRatePips`. A target of a few base units would let one unit switch the toll from zero to the cap.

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

Output of `python3 -I reference/spec_examples.py` (target 100,000, threshold 25%, maximum rate 1.00%, `H = 60`).

| Case | Inputs | Result |
|---|---|---|
| B.1 Rate | priced depth 75,000 / 67,500 / 60,000 / 30,000 / 0 | 0 / 1,000 / 2,000 / 6,000 / 10,000 pips |
| B.2 Exact input | gross 10,020 at 2,000 pips | fee 20, net to pool 10,000 |
| B.2 Exact output | net 10,000 at 2,000 pips | fee 20, swapper pays 10,020 |
| B.2 Dust | gross 1 at 10,000 pips | fee waived |
| B.3 Distribution | surcharge 20, depth 60,000, contributions 40,000 and 20,000 | 13 and 6, dust 1 |
| B.4 Spoof | depth 60,000, spoof adds 30,000, volume 40,000 spoofer plus 10,000 others | rate 0 with spoof, 2,000 without; saved 80, refund 100, net -20 |
| B.5 Withheld | aged withdrawal of 30,000 from 90,000 | rate 0 at +0, +30 and +60 blocks; 1,000 pips at +120; 1,500 at +180 |
| B.6 Coalition | depth 60,000, two young lots of 15,000 each (contributions and `Yhat` at the block's open), volume 40,000 spoofer plus 10,000 others | J 100; each lot individual 0, share 50; total refund 100 >= J; spoofer net -20. Three lots of 10,000: share 34 each, total 102 >= J, net -22 |
| B.7 Refund currency | bid refund 100 token0; withdrawal 0 token0 and 5,000 token1; `p_q = 1.1 * 2^96` | taken 0 token0 and 121 token1, added to `S_ask`; waived 0 |
| B.8 Charged rate | maximum rate 0.75%; `P` 74,991, `Yhat` 42, so `rate_u(P - Yhat)` = 5.1 pips; charged `r` = floor(0.9) = 0 pips; volume 10,000,000 | J 51 >= 50 actually received; subtracting the unfloored 0.9 instead would give 42 |
