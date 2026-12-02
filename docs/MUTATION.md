# Mutation testing

**Mutation score: not measured (G-02 open).**

Run 46832654723, on `src/` as of 7ef283e: BlockOpen (105 mutants) and EntryLog (144) finished. Every mutant that compiled hit the 30-second limit after a via-IR rebuild of 70 to 80 seconds, so none was judged killed or survived. The other eight files ran for more than four and a half hours without finishing and were cancelled. With one full via-IR rebuild per mutant, most files can't finish inside GitHub's six-hour job limit. The next step is sampling mutants per file.

| File | Mutants | Killed | Survived | Timed out | Invalid | Run time |
|---|---|---|---|---|---|---|
| `src/libraries/BlockOpen.sol` | 105 | 0 | 0 | 96 | 9 | 10,672 s |
| `src/libraries/EntryLog.sol` | 144 | 0 | 0 | 133 | 11 | 14,029 s |
| The other eight files | not finished | | | | | cancelled after more than 4.5 h |

The reports are the `mutation-BlockOpen` and `mutation-EntryLog` artifacts of run 46832654723. Mutation runs by hand only (`.github/workflows/mutation.yml`, `workflow_dispatch`) until sampling lands; the other engines carry the properties meanwhile (`docs/PROPERTIES.md`).
