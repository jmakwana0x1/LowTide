---
name: phase
description: "Start an LOWTIDE build phase by loading its card from docs/PHASES.md and running the phase protocol. Use when the user says to start, resume or continue a phase."
argument-hint: "[phase id, e.g. 2 or S1]"
disable-model-invocation: true
---

Start phase $ARGUMENTS of LOWTIDE.

1. Open `docs/PHASES.md` and read the card titled `P$ARGUMENTS` (or `$ARGUMENTS` for `S1`). If its status line says done, stop and report the commit.
2. Read only the `docs/SPEC.md` sections the card cites, and the `docs/PROPERTIES.md` rows for the properties it lists.
3. Check the previous card's gate still passes with `make gate`. If not, fix that first and say so.
4. Enter plan mode. Present: the files to create or change, the property tests to write by ID and engine, and the order you will work in. Wait for approval.
5. Write the failing property tests first. Show each one failing for the stated reason.
6. Implement until they pass. Follow `CLAUDE.md` non-negotiables and the path-scoped rules.
7. Run `/verify`. Then ask `spec-guardian` to review the diff, plus `v4-security-reviewer` if the card touches deltas, custody, permissions or exit pricing, and `gas-auditor` if it touches the swap path.
8. Resolve every finding, then commit with the card's commit message and the property IDs in the body. Mark the card done with its commit hash.
