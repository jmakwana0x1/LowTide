# LOWTIDE

> The pool that charges for being thin and remembers who stayed.

<!-- SKELETON: every "TBD" is filled in Phase 8 from `make report` and commit-pinned permalinks. Nothing below may be claimed before its evidence exists. -->

LOWTIDE is a Uniswap v4 hook that makes executable depth the unit of both price and pay. At the first call of every block it measures exactly how much input moves the price 2% up and 2% down. When that depth falls short of a curator's target, swaps on the short side pay a surcharge, the liquidity present at the open is paid pro rata to its depth, liquidity that leaves within 32 blocks refunds the discount it created, and every position carries an on-chain receipt.

**Video:** TBD · **Slides:** TBD · **Hook on Unichain Sepolia (1301):** TBD · **Dashboard:** TBD

![Depth bar: bid and ask depth within 2% of the block-open price, target lines, the short side in red](docs/img/depth-bar.png)

*The bar shows bid depth within 2% below the block-open price on the left and ask depth within 2% above on the right. Dashed lines are the curator's targets. A side turns red when its priced depth is below the threshold, and its rate is printed in pips.*

## Verify in 5 minutes

```bash
git clone <repo> lowtide && cd lowtide && make bootstrap
forge test                                   # expect: TBD passed, 0 failed
FOUNDRY_PROFILE=ci forge test --match-path 'test/invariant/**'   # expect: TBD invariants, 0 failures
make halmos                                  # expect: TBD checks proved
forge snapshot --match-path 'test/gas/**' --check                # expect: no gas regressions
cast call <HOOK> "receiptOf(bytes32)" <POSITION_KEY> --rpc-url https://sepolia.unichain.org
```

## Why

<!-- Jay writes this section in his own words: five sentences, no jargon. -->
TBD

## What

<!-- One paragraph plus the bar. -->
TBD

## Rubric map

| Criterion (weight) | Our claim | Evidence | Verify |
|---|---|---|---|
| Original Idea (30%) | Exact executable depth is both the surcharge trigger and the payout weight; young exits are priced by the discount they created; receipts record depth supplied during shortfalls. Checked against all 765 UHI directory entries. | [Prior art](docs/PRIOR_ART.md) | `python3 -I reference/prior_art_scan.py <export>` |
| Unique Execution (25%) | TBD | TBD | TBD |
| Impact (20%) | TBD | TBD | TBD |
| Functionality (15%) | TBD | TBD | TBD |
| Presentation (10%) | TBD | TBD | TBD |

## How it works

### Measurement: `_openBlock` and `_measureBand`
TBD. Spec: [SPEC 3 and 4](docs/SPEC.md).

### Pricing: withdrawals cannot switch it on
TBD. Spec: [SPEC 5](docs/SPEC.md).

### Collection: return deltas into ERC-6909
TBD. Spec: [SPEC 6](docs/SPEC.md).

### Distribution: liquidity present at the open, pro rata to depth
TBD. Spec: [SPEC 7](docs/SPEC.md).

### Exit pricing: `_priceExit`
TBD. Spec: [SPEC 8](docs/SPEC.md).

### Receipts and the consumer
TBD. Spec: [SPEC 9 and 10](docs/SPEC.md).

## Hook permissions

| Flag | Set | Why |
|---|---|---|
| `beforeInitialize` | yes | Bind the pool to a registered config; reject direct initialization. |
| `beforeAddLiquidity`, `beforeRemoveLiquidity` | yes | Run the open before liquidity moves. |
| `afterAddLiquidity` | yes | Segments, lots, receipts. |
| `afterRemoveLiquidity` | yes | Withheld depth, forfeits, refunds, receipts. |
| `beforeSwap`, `afterSwap` | yes | Run the open; collect the surcharge. |
| `beforeSwapReturnDelta`, `afterSwapReturnDelta` | yes | Exact-input and exact-output surcharge. |
| `afterRemoveLiquidityReturnDelta` | yes | Young-exit refunds. |
| All others | no | |

## Gas

<!-- report:begin gas -->
TBD by `make report` from `snapshots/`.
<!-- report:end gas -->

## Testing

<!-- report:begin tests -->
| Engine | Property classes | Count | Command |
|---|---|---|---|
| Foundry unit and fuzz | TBD | TBD | `forge test` |
| Foundry invariants | TBD | TBD | `make invariant` |
| Echidna (Chimera) | TBD | TBD | `make echidna` |
| Medusa (Chimera) | TBD | TBD | `make medusa` |
| Halmos | TBD | TBD | `make halmos` |
| Differential (Python reference) | TBD | TBD | `make diff` |
| Mutation | TBD | TBD | `make mutate` |
<!-- report:end tests -->

## Claims Ledger

<!-- report:begin claims -->
| # | Claim | Property | Status | Evidence | Command |
|---|---|---|---|---|---|
| 1 | TBD | TBD | TBD | TBD | TBD |
<!-- report:end claims -->

## Prior art and what is new

See [docs/PRIOR_ART.md](docs/PRIOR_ART.md). TBD: the one-line table.

## Deployments

<!-- report:begin deployments -->
| Contract | Address (Unichain Sepolia, 1301) | Verified |
|---|---|---|
| LowtideHook | TBD | TBD |
| ReceiptGatedIncentives | TBD | TBD |

| Demo step | Transaction |
|---|---|
| 1 to 6 | TBD |
<!-- report:end deployments -->

## Security and known limitations

See [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md) and [SPEC 14](docs/SPEC.md). TBD: the list, in plain words.

## Repository map

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## How this was built

Built by Jay Makwana with AI coding agents working from a written spec (`docs/SPEC.md`), a numbered property catalogue (`docs/PROPERTIES.md`) and a phase plan (`docs/PHASES.md`). Every claim above is tied to a property and a command. The meter and the closed-form contribution are ported from KEEL; the counterfactual idea comes from HYDRA.
# LowTide
