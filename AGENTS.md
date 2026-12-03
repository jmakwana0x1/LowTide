# AGENTS.md

Instructions for any coding agent working in this repository. Claude Code loads this file through `CLAUDE.md`.

## Project

LOWTIDE, a Uniswap v4 hook for the UHI11 Hookathon (theme: Active Management and Curated Liquidity). It measures exact executable depth within 2% of the block-open price at the first hook call of each block, surcharges swaps that consume a side whose depth is short of a curator's target, pays each block's surcharge to the liquidity present at that block's open pro rata to its exact contribution, prices young exits by the discount they created, and keeps a per-position receipt that other contracts can read.

## Source of truth, in order

1. `docs/SPEC.md`: what must be true. Normative.
2. `docs/PROPERTIES.md`: every rule as a numbered property with its engine and test.
3. `docs/PHASES.md`: what to build now, and the gate that says it is done.
4. `docs/DECISIONS.md`, `docs/THREAT_MODEL.md`, `docs/ARCHITECTURE.md`, `docs/TESTING.md`: why, what can go wrong, where things live, how they are tested.
5. Code and tests.

If code and spec disagree, the code is wrong until the spec is amended (SPEC 15).

## Commands

| Task | Command |
|---|---|
| Build | `make build` (sizes for `src/` only) |
| Fast gate | `make gate` |
| Default tests | `forge test` |
| Deep invariants | `FOUNDRY_PROFILE=ci forge test --match-path 'test/invariant/**'` |
| Differential | `make diff` |
| Symbolic | `make halmos` |
| Echidna, Medusa | `make echidna`, `make medusa` |
| Mutation | `make mutate` |
| Gas | `make gas`, `make gas-check` |
| Static | `make static` |
| Report | `make report` |

Deployment (`make deploy-sepolia`, `make demo-sepolia`) is run by a human only.

## Layout

`src/` hook and internal libraries · `test/` by engine (unit, fuzz, invariant, recon, symbolic, diff, fork, gas, utils) · `reference/` independent Python implementations · `script/` deploy and demo · `docs/` spec and plans.

## Conventions

- Solidity 0.8.26, `evm_version = cancun`. Custom errors, no revert strings. NatSpec on every contract, function, event, error and non-obvious storage variable.
- Test names carry the property ID: `invariant_D01_conservation`, `check_R02_rateMonotoneBounded`, `testDiff_M01_meterEqualsPoolSwap`.
- Every rounding site has a comment naming its direction and the SPEC 13 row.
- No em-dashes or en-dashes in any file.
- Never weaken a test to make it pass. Never claim in the README what the Claims Ledger cannot prove.

## Invariants at a glance

Conservation and solvency per currency (D-01, D-02). JIT earns zero (D-03). Earnings equal the oracle (D-05). Only the short side pays (C-01). The rate is fixed at the open, which is the block's first call (R-03, R-07). Aged withdrawals move the rate by at most the rounding gap (R-04). Spoofing never profits (X-02). Aged exits are free (X-03). Receipts never decrease (E-01). Full list: `docs/PROPERTIES.md`.
