# LOWTIDE

[![ci](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/jmakwana0x1/LowTide/actions/workflows/ci.yml)

A Uniswap v4 hook for the UHI11 Hookathon (theme: Active Management and Curated Liquidity).

At the first hook call of each block, LOWTIDE measures the exact executable depth within 2% of the block-open price. When a side's depth is short of a curator's target, swaps that consume that side pay a surcharge. Each block's surcharge goes to the liquidity present at that block's open, pro rata to its exact contribution. Young exits pay back the discount they created, and every position keeps a receipt that other contracts can read.

**Status:** in development. Nothing here is a claim until the evidence ledger lands with the final release.

## Where to start

- [Specification](docs/SPEC.md): the mechanism, formulas, permissions, rounding policy and known limitations. Normative.
- [Properties](docs/PROPERTIES.md): every rule as a numbered property with its test engine and test name.
- [Phases](docs/PHASES.md): the build plan and the gate for each phase.
- [Architecture](docs/ARCHITECTURE.md), [Testing](docs/TESTING.md), [Decisions](docs/DECISIONS.md), [Threat model](docs/THREAT_MODEL.md), [Prior art](docs/PRIOR_ART.md).

Built by Jay Makwana with AI coding agents working from the written spec, the property catalogue and the phase plan. Agent instructions are in [AGENTS.md](AGENTS.md).
