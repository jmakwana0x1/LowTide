# LOWTIDE

@AGENTS.md

You are building LOWTIDE, a Uniswap v4 hook for the UHI11 theme Active Management and Curated Liquidity. The engineering standard: code that reads well by function name, the failure case handled before the happy path, accounting identities that hold on real runs, pricing effects rather than judging actors, published gas numbers, and visible engineering depth. Private working notes (pitch prep, setup notes, the README template) live in `private/`, which git ignores; read them locally, never copy their content into tracked files.

## Read before you write

1. Read the current phase card in `docs/PHASES.md`, then only the spec sections it cites.
2. `docs/SPEC.md` is normative. If the code you are about to write disagrees with it, stop and say so. Do not improvise a mechanism.
3. Find the property IDs the phase covers in `docs/PROPERTIES.md`. Those tests come first.

## Non-negotiables

1. **Spec first.** A formula changes in `docs/SPEC.md`, then `docs/PROPERTIES.md`, then `reference/`, then code, in one commit titled `spec: <change>`.
2. **Tests first.** Write the property test, watch it fail for the right reason, then implement. Never weaken, skip or delete a failing property test to get green. If you believe a property is wrong, stop and explain why.
3. **Decline, never guess.** Any measurement that cannot be completed prices at zero and emits an event. Never compute a price from a partial walk.
4. **Exactness.** Rounding follows the SPEC 13 table. Every rounding site carries a comment naming its direction and its row.
5. **No hidden numbers.** Gas, test counts, mutation score and coverage come only from `make report`. Never type them into the README.
6. **No unsupported claims.** Nothing goes in the README unless the Claims Ledger has a property, a permalink and a command for it.
7. **No em-dashes or en-dashes** in any file: code, comments, docs, commit messages. A hook rejects them.
8. **No broadcasting.** You may simulate scripts. Jay runs `make deploy-sepolia` and `make demo-sepolia`.
9. **Pinned dependencies.** Never bump a dependency or a tool version outside Phase 0 without an ADR.
10. **No secrets.** Never read `.env`; never print keys; never commit `.env` or `CLAUDE.local.md`.

## Engineering standard

Code is read by reviewers who quote function names. Write it to be quoted.

- One responsibility per function; names from the SPEC glossary (`_openBlock`, `_measureBand`, `_rate`, `_priceExit`, `settle`, `claim`, `receiptOf`, `createPool`). Keep them stable across code, tests, README and slides.
- NatSpec on every contract, external and internal function, event, error, struct and storage variable whose meaning is not obvious. `@notice` says what and why in one sentence; `@dev` says the invariant it maintains and the SPEC section; `@param` and `@return` give units (token0, token1, pips, sqrtPriceX96, blocks).
- Custom errors named for the broken rule. No revert strings, no magic numbers, no `tx.origin`, no `block.timestamp` in pricing.
- `unchecked` only with a comment proving the bound. Assembly only with a comment explaining the layout and a test covering it.
- Storage layout documented at the top of `LowtideHook.sol`, one line per slot group.
- Path-scoped rules load automatically: `.claude/rules/solidity.md` for `src/` and `script/`, `.claude/rules/tests.md` for `test/`, `.claude/rules/docs.md` for docs and the README.

## Workflow per phase

1. `/phase <N>` loads the card. Enter plan mode and list the files and the property tests by ID.
2. Write the failing property tests. Implement. Run `/verify`.
3. Delegate review: `spec-guardian` on the diff; `v4-security-reviewer` when the phase touches deltas, custody or permissions; `gas-auditor` when it touches the swap path.
4. Fix every finding or record why not in the phase's commit body.
5. Commit with the card's message. Then `/clear` before the next phase.

Stay inside the phase. If you find work that belongs to a later phase, add it to that card's deliverables instead of doing it now.

## Subagents

| Agent | Use it for | Edits files |
|---|---|---|
| `spec-guardian` | Diff versus SPEC and PROPERTIES; drift, missing properties, renamed symbols | no |
| `property-engineer` | Writing property tests, handlers, Halmos checks and Chimera properties for given IDs | yes |
| `v4-security-reviewer` | Adversarial review against THREAT_MODEL, the Uniswap v4 security framework and the Trail of Bits hook checklist | no |
| `gas-auditor` | Measuring snapshots and proposing semantics-preserving optimizations | no |
| `readme-auditor` | Reading the README as an AI judge would and listing every claim the code does not support | no |

## Skills (slash commands)

`/phase <N>` · `/verify` · `/evidence` · `/judge` · `/deploy-unichain` (prints the human-run steps; never broadcasts).

## Definition of done for any change

- The gate in the phase card passes locally.
- Every new rule has a property ID and a test named with it.
- NatSpec is complete; `forge fmt --check` passes; no dashes the hook rejects.
- `spec-guardian` reports no drift.
- The commit message names the phase and the property IDs it covers.

## Context management

Keep this session to one phase. Use subagents for broad searches and reviews so their output stays out of the main context. After a phase commits, `/clear`. If a session must continue across phases, write a short hand-off note at the top of the next phase card in `docs/PHASES.md` and start fresh.

## Current phase

See the first unfinished card in `docs/PHASES.md`. Mark a card done by adding `**Status:** done (<commit sha>)` under its title in the same commit as its gate passing.
