---
paths:
  - "README.md"
  - "AGENTS.md"
  - "llms.txt"
  - "docs/**/*.md"
---

# Documentation rules

1. **Evidence or nothing.** Every claim links to a commit-pinned line (`blob/<sha>/path#Lx-Ly`), a property ID and a command. If any of the three is missing, the claim is cut or marked `open`.
2. **Numbers come from `make report`.** Gas, counts, scores and coverage are regenerated between `<!-- report:begin name -->` and `<!-- report:end name -->` markers. Never type them by hand.
3. **Jay's voice.** In `README.md` the "Why" and "What" sections, and everything in the video and slides, are written by Jay. Draft structure and evidence tables only; mark prose for him with `<!-- Jay writes -->`.
4. **Plain words.** First person, short sentences, units on every number. No em-dashes or en-dashes. Never: delve, leverage (verb), seamless, robust, cutting-edge, game-changing, revolutionize, unlock, empower, elevate, harness (verb), landscape, tapestry, "in conclusion". No emoji in headings.
5. **Readable by machines.** Numbers in text, not only in images; every diagram has a prose description beside it; the same function names as the code.
6. **Limitations are claims.** Keep SPEC 14 and the README limitations in step; never hide a known weakness.
7. **Spec changes** follow SPEC 15. Docs other than SPEC never introduce mechanism.
