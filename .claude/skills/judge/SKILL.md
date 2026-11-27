---
name: judge
description: "Audit the LOWTIDE README the way an AI hackathon judge would, claim by claim against the repository, and score it against the rubric. Use before recording the pitch and before the final tag."
context: fork
agent: readme-auditor
disable-model-invocation: true
---

Audit `README.md` at the current commit.

1. Extract every claim, including numbers, adjectives, addresses, hashes, prior-art statements and limitations.
2. Find the evidence for each claim yourself, in code, tests, reports and deployments, and classify it as supported, mismatch, unsupported or stale, with `file:line`.
3. Score each rubric row from `private/PRESENTATION.md` section 1 as this judge would, citing the evidence weighed: Original Idea 30%, Unique Execution 25%, Impact 20%, Functionality 15%, Presentation 10%. Give the weighted total.
4. List the three changes that would raise the total most, each tied to a row.

Return the `claims_mismatches` table first, then the scores, then the three changes, then `verdict: clean` or the mismatch count.
