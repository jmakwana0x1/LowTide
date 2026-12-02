---
name: verify
description: "Run the LOWTIDE verification gate (format, build, tests, symbolic checks, gas, dash rule) and summarize the result as a table. Use before any commit and at the end of every phase."
allowed-tools: Bash(forge *), Bash(make *), Bash(halmos *), Bash(python3 -I *), Bash(git status *)
---

Run each step and record pass or fail with the key number from its output. Do not stop at the first failure; run them all, then report.

1. `forge fmt --check`
2. `make build`, which runs `forge build --sizes` on `src/` (note the hook's runtime size against the 24,576-byte limit)
3. `forge test` (passed, failed, skipped)
4. `make halmos` if `test/symbolic/` has tests (checks proved, counterexamples)
5. `make gas-check` if `snapshots/` exists (regressions by path)
6. `make diff` if `test/diff/` has tests and Python is available
7. Dash rule: `python3 -I -c "import pathlib,sys; skip={'lib','.git','out','cache','broadcast','node_modules'}; exts={'.sol','.md','.py','.toml','.json','.yml','.yaml','.txt','.sh'}; bad=[str(p) for p in pathlib.Path('.').rglob('*') if p.is_file() and not skip & set(p.parts) and p.suffix in exts and any(c in p.read_text(errors='ignore') for c in (chr(0x2013), chr(0x2014)))]; print(*bad, sep=chr(10)); sys.exit(1 if bad else 0)"`

Report a table `step | result | detail`, then list every failure with its first relevant error lines and the property ID it maps to. End with `gate: green` or `gate: red (<n> failing)`. Never edit tests to make this pass.
