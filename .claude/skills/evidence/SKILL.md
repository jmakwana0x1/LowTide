---
name: evidence
description: "Regenerate the README evidence layer for LOWTIDE: summary.json, report tables, commit-pinned permalinks and the Claims Ledger. Use when preparing a presentation commit or after any change to tests, gas or deployments."
disable-model-invocation: true
---

1. Confirm the working tree is clean (`git status`). Evidence is pinned to a commit, so commit first if needed.
2. Run `make report`. It rewrites `docs/summary.json` and every README block between `<!-- report:begin <name> -->` and `<!-- report:end <name> -->`. Never edit those blocks by hand.
3. Rebuild every permalink in the README's Evidence Index and Claims Ledger to `https://github.com/<owner>/lowtide/blob/<HEAD sha>/<path>#L<start>-L<end>`. Resolve line ranges by searching for the function or test name, not by reusing old numbers.
4. For each Claims Ledger row, check the property's status from the report (`proved`, `fuzzed`, `unit`, `demo`, `open`). A row whose evidence is missing becomes `open`; it is never deleted silently.
5. Check that `AGENTS.md`, `llms.txt` and the README name the same functions, files and numbers.
6. Show the diff of README, summary.json and llms.txt, then commit as `evidence: regenerate at <short sha>`.
