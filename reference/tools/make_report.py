"""Regenerates the README's measured sections and docs/summary.json, so no number in the README is typed by hand.

Reads gas from snapshots/*.json, counts tests per engine from the test sources by name prefix, renders the Claims
Ledger from docs/claims.json with commit-pinned permalinks, and the deployments from deployments/. Writes between
the `<!-- report:begin NAME -->` and `<!-- report:end NAME -->` markers in README.md. Standard library only; run with
`python3 -I reference/tools/make_report.py` (`make report`). Exits nonzero when a claim's test is missing or its
status does not fit the test's engine.
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPO = "https://github.com/jmakwana0x1/LowTide"
EXPLORER = "https://sepolia.uniscan.xyz"
ZERO_ADDRESS = "0x" + "0" * 40

# Engine of a test, by the name prefix the test rules fix (.claude/rules/tests.md), most specific first.
ENGINES = [
    ("testDiff_", "Differential (Python reference)"),
    ("testFuzz_", "Foundry fuzz"),
    ("invariant_", "Foundry invariants"),
    ("check_", "Halmos"),
    ("property_", "Chimera (Echidna, Medusa, Foundry)"),
    ("test_", "Foundry unit"),
]
COMMANDS = {
    "Foundry unit": "`forge test`",
    "Foundry fuzz": "`forge test`",
    "Foundry invariants": "`make invariant`",
    "Chimera (Echidna, Medusa, Foundry)": "`make fuzz-all`",
    "Halmos": "`make halmos-all`",
    "Halmos (deferred, not gating)": "`make halmos-deferred CHECK=...`",
    "Differential (Python reference)": "`make diff`",
}
# Which statuses a test's engine can support.
STATUS_ENGINES = {
    "proved": {"Halmos"},
    "fuzzed": {"Foundry invariants", "Foundry fuzz", "Differential (Python reference)",
               "Chimera (Echidna, Medusa, Foundry)"},
    "unit": {"Foundry unit"},
    "demo": {"Foundry unit"},
}
FUNC = re.compile(r"^\s*function\s+([A-Za-z0-9_]+)\s*\(", re.M)


def _sh(*args: str) -> str:
    return subprocess.run(args, cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def _engine(name: str) -> str | None:
    for prefix, engine in ENGINES:
        if name.startswith(prefix):
            return engine
    return None


def _tests() -> tuple[dict[str, tuple[str, int]], list[tuple[str, str]]]:
    """Every test function in test/: the first definition of each name with its file and line, and every name
    defined, so a name that two suites share (a Foundry invariant and its Chimera wrapper) counts twice."""
    found: dict[str, tuple[str, int]] = {}
    every: list[tuple[str, str]] = []
    for path in sorted((ROOT / "test").rglob("*.sol")):
        text = path.read_text()
        for m in FUNC.finditer(text):
            name = m.group(1)
            if _engine(name):
                every.append((name, str(path.relative_to(ROOT))))
                found.setdefault(name, (str(path.relative_to(ROOT)), text.count("\n", 0, m.start()) + 1))
    return found, every


def _gas() -> tuple[str, dict]:
    rows, data = [], {}
    for path in sorted((ROOT / "snapshots").glob("*.json")):
        group = json.loads(path.read_text())
        data[path.stem] = {k: int(v) for k, v in group.items()}
        for name, gas in group.items():
            rows.append(f"| `{path.stem}` | `{name}` | {int(gas):,} |")
    table = "| Group | Path | Gas |\n|---|---|---|\n" + "\n".join(rows)
    note = ("\n\nMeasured by `make gas` with `vm.startSnapshotGas` around exactly the call named, so router and pool "
            "costs outside the measured call are excluded. Regenerate with `make gas && make report`.")
    return table + note, data


def _counts(every: list[tuple[str, str]]) -> tuple[str, dict]:
    counts: dict[str, int] = {}
    for name, path in every:
        engine = _engine(name)
        # The checks deferred from P1 to P5 run alone and do not gate (docs/TESTING.md 4.4).
        if engine == "Halmos" and "DeferredSymbolic" in path:
            engine = "Halmos (deferred, not gating)"
        counts[engine] = counts.get(engine, 0) + 1
    order = [e for _, e in ENGINES[::-1]]
    order.insert(order.index("Halmos") + 1, "Halmos (deferred, not gating)")
    rows = [f"| {e} | {counts.get(e, 0)} | {COMMANDS[e]} |" for e in order]
    table = "| Engine | Test functions | Command |\n|---|---|---|\n" + "\n".join(rows)
    note = ("\n\nCounted from the test sources by name prefix (`test_`, `testFuzz_`, `invariant_`, `check_`, "
            "`property_`, `testDiff_`). CI runs every engine on every push; the deferred Halmos checks run in their own jobs "
            "and do not gate, and the ones that do not close are open in docs/PROPERTIES.md. Mutation testing is not measured "
            "(G-02 open, [docs/MUTATION.md](docs/MUTATION.md)).")
    return table + note, counts


def _claims(tests: dict, sha: str) -> tuple[str, list]:
    source = json.loads((ROOT / "docs" / "claims.json").read_text())["claims"]
    rows, out, errors = [], [], []
    for i, c in enumerate(source, 1):
        test, status = c["test"], c["status"]
        if status == "open":
            evidence = "none yet"
        else:
            if test not in tests:
                errors.append(f"claim {i}: test {test} not found")
                continue
            engine = _engine(test)
            if engine not in STATUS_ENGINES.get(status, set()):
                errors.append(f"claim {i}: status {status} does not fit {engine} ({test})")
                continue
            path, line = tests[test]
            evidence = f"[`{test}`]({REPO}/blob/{sha}/{path}#L{line})"
        rows.append(f"| {i} | {c['claim']} | {c['property']} | {status} | {evidence} | `{c['command']}` |")
        out.append({**c, "evidence": evidence})
    if errors:
        print("\n".join(errors), file=sys.stderr)
        sys.exit(1)
    table = "| # | Claim | Property | Status | Evidence | Command |\n|---|---|---|---|---|---|\n" + "\n".join(rows)
    note = (f"\n\nPermalinks are pinned to commit `{sha[:7]}`. Statuses: proved (Halmos), fuzzed (invariant, fuzz, "
            "differential or Chimera), unit, demo (fork test of the live demo), open (not backed yet). Every property "
            "is defined in [docs/PROPERTIES.md](docs/PROPERTIES.md).")
    return table + note, out


def _deployments() -> tuple[str, dict]:
    path = ROOT / "deployments" / "unichain-sepolia.json"
    d = json.loads(path.read_text())
    if d.get("hook", ZERO_ADDRESS) == ZERO_ADDRESS:
        return "Not deployed yet: `make deploy-sepolia` then `make create-pool-sepolia` (P7).", d
    rows = []
    for label, key in [("LowtideHook", "hook"), ("ReceiptGatedIncentives", "incentives"),
                       ("Demo token 0", "token0"), ("Demo token 1", "token1"), ("Demo router", "demoRouter")]:
        addr = d.get(key, ZERO_ADDRESS)
        if addr != ZERO_ADDRESS:
            rows.append(f"| {label} | [`{addr}`]({EXPLORER}/address/{addr}) |")
    table = "| Contract | Address (Unichain Sepolia, 1301) |\n|---|---|\n" + "\n".join(rows)
    table += f"\n\nDemo pool id: `{d.get('poolId')}`. Every demo transaction is in `broadcast/Demo.s.sol/1301/`."
    return table, d


def _write(readme: str, name: str, body: str) -> str:
    begin, end = f"<!-- report:begin {name} -->", f"<!-- report:end {name} -->"
    i, j = readme.index(begin) + len(begin), readme.index(end)
    return readme[:i] + "\n" + body + "\n" + readme[j:]


def main() -> int:
    sha = _sh("git", "rev-parse", "HEAD")
    tests, every = _tests()
    gas_md, gas = _gas()
    counts_md, counts = _counts(every)
    claims_md, claims = _claims(tests, sha)
    deploy_md, deploy = _deployments()
    readme_path = ROOT / "README.md"
    readme = readme_path.read_text()
    for name, body in [("tests", counts_md), ("gas", gas_md), ("claims", claims_md), ("deployments", deploy_md)]:
        readme = _write(readme, name, body)
    readme_path.write_text(readme)
    summary = {"commit": sha, "chainId": 1301, "deployments": deploy, "gas": gas,
               "testFunctions": counts, "claims": claims, "mutationScore": None}
    (ROOT / "docs" / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"report: {sum(counts.values())} test functions, {len(claims)} claims, pinned to {sha[:7]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
