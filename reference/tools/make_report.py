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
    "Halmos (deferred, not gating)": "`make halmos-deferred CHECK=...` (by hand)",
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
# Event topics: keccak256 of each signature, as `cast keccak` computes it (src/interfaces/ILowtide.sol,
# src/periphery/ReceiptGatedIncentives.sol).
TOPIC_SURCHARGED = "0x53b6cbefe01d231db98503c27ea75abd19da159cc009ff27812716ef5cadf3ca"
TOPIC_EXIT_PRICED = "0x52df75a3f3c08936a5ae3c1260aba16ce9c44fc621172efd273e19cd08bcd7c0"
TOPIC_WITHHELD = "0xd755cf2b2d13a7d7f419a7b856de1b7b90e8246beac5f84657f9a5632e731b22"
TOPIC_INCENTIVE_PAID = "0x5dcd47054f619252fcd1f5112e9e2461f66eab6bead2ccd724ee9cb15c1c7727"
DEMO_STEPS = [
    ("1", "Baseline: the base book, LP A and LP B add liquidity; LP A and LP B start incentive windows.", "R-01"),
    ("2", "LP B withdraws half its aged liquidity; the next buy opens a new block.", "R-04"),
    ("3", "A large buy pushes the price past the base book; the next buy pays on the short ask.", "C-01, C-03"),
    ("4", "JIT: add, buy and remove in one transaction.", "D-03"),
    ("5", "A spoof adds young depth, a buy prices against it, the spoof leaves young.", "X-01"),
    ("6", "LP B withdraws during the shortfall; both positions settle and claim their windows.", "E-04"),
]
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
            "`property_`, `testDiff_`). CI runs every other engine on every push; the deferred Halmos checks run by hand, and "
            "docs/PROPERTIES.md records each result. Mutation testing is not measured "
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


def _toml_value(text: str, section: str, key: str) -> int:
    """An integer setting from one section of foundry.toml."""
    m = re.search(r"^\[" + re.escape(section) + r"\]\s*$(.*?)(?=^\[|\Z)", text, re.M | re.S)
    v = re.search(r"^" + key + r"\s*=\s*([0-9_]+)", m.group(1), re.M)
    return int(v.group(1).replace("_", ""))


def _depth() -> str:
    """How hard each engine runs, read from the configs CI uses."""
    toml = (ROOT / "foundry.toml").read_text()
    inv_runs, inv_depth = _toml_value(toml, "profile.ci.invariant", "runs"), _toml_value(toml, "profile.ci.invariant", "depth")
    fuzz_runs = _toml_value(toml, "fuzz", "runs")
    echidna = (ROOT / "echidna.yaml").read_text()
    e_limit = int(re.search(r"^testLimit:\s*([0-9]+)", echidna, re.M).group(1))
    e_seq = int(re.search(r"^seqLen:\s*([0-9]+)", echidna, re.M).group(1))
    medusa = json.loads((ROOT / "medusa.json").read_text())["fuzzing"]
    suites = sorted(p.stem.replace(".t", "") for p in (ROOT / "test" / "invariant").glob("*Invariants.t.sol"))
    rows = [
        f"| Foundry invariants (deep, CI) | {len(suites)} suites ({', '.join(suites)}), {inv_runs:,} runs of {inv_depth:,} calls: "
        f"{inv_runs * inv_depth:,} handler calls per suite, every invariant checked after each call |",
        f"| Foundry fuzz | {fuzz_runs:,} runs per fuzz test, on every push |",
        f"| Echidna | {e_limit:,} calls, sequences of {e_seq}, on the Chimera properties |",
        f"| Medusa | {medusa['timeout']:,} s on {medusa['workers']} workers, sequences of {medusa['callSequenceLength']}, on the same properties |",
        "| Halmos | every input of the stated width at once: a proof, not a sample |",
        "| Differential | zero tolerance against independent Python references (`reference/`) |",
    ]
    return "| Engine | How hard it runs |\n|---|---|\n" + "\n".join(rows)


def _tokens(x: int) -> str:
    """An 18-decimal amount in whole tokens, to two places."""
    return f"{x / 10**18:,.2f}"


def _demo() -> str:
    """The live demo: each step's transactions with explorer links and the values its events emitted."""
    tracked = _sh("git", "ls-files", "broadcast/Demo.s.sol/1301").split("\n")
    runs = sorted(f for f in tracked if re.search(r"run-[0-9]+\.json$", f))
    if len(runs) != len(DEMO_STEPS):
        return "The demo has not been recorded yet: `make sepolia-all`."
    word = lambda data, i: int(data[2 + 64 * i: 2 + 64 * (i + 1)], 16)
    rows = []
    for (step, what, props), path in zip(DEMO_STEPS, runs):
        run = json.loads((ROOT / path).read_text())
        txs = ", ".join(f"[`{t['hash'][:10]}`]({EXPLORER}/tx/{t['hash']})" for t in run["transactions"])
        shown = []
        for r in run["receipts"]:
            ok = int(r["status"], 16) == 1
            if not ok:
                shown.append("a transaction failed")
            for log in r["logs"]:
                t0, d = log["topics"][0], log["data"]
                if t0 == TOPIC_SURCHARGED:
                    shown.append(f"surcharge {_tokens(word(d, 2))} on {_tokens(word(d, 1))} net input ({'ask' if word(d, 0) else 'bid'})")
                elif t0 == TOPIC_WITHHELD:
                    shown.append(f"withheld {_tokens(word(d, 1))} ask, {_tokens(word(d, 0))} bid")
                elif t0 == TOPIC_EXIT_PRICED:
                    shown.append(f"young exit: refund {_tokens(word(d, 1) + word(d, 2))}, forfeit {_tokens(word(d, 3) + word(d, 4))}")
                elif t0 == TOPIC_INCENTIVE_PAID:
                    shown.append(f"incentive {_tokens(word(d, 0))}{' (voided)' if word(d, 1) else ''}")
        rows.append(f"| {step} | {what} | {props} | {'; '.join(shown) or 'no LOWTIDE event'} | {txs} |")
    head = "| Step | What happens | Property | What the chain shows | Transactions |\n|---|---|---|---|---|\n"
    note = ("\n\nDecoded from the committed broadcast records (`broadcast/Demo.s.sol/1301/`) by `make report`; every "
            "transaction links to the explorer. Amounts are in demo-token units. The same six claims are asserted on a fork "
            "of Unichain Sepolia against the live hook by `test/fork/UnichainSepolia.t.sol`.")
    return head + "\n".join(rows) + note


def _backtest() -> str:
    """The backtest's tables, as `reference/backtest/run.py` prints them."""
    out = subprocess.run([sys.executable, "-I", str(ROOT / "reference" / "backtest" / "run.py")], cwd=ROOT,
                         check=True, capture_output=True, text=True).stdout.strip()
    return out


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
    sections = [("tests", counts_md), ("gas", gas_md), ("claims", claims_md), ("deployments", deploy_md),
                ("depth", _depth()), ("demo", _demo()), ("backtest", _backtest())]
    for name, body in sections:
        if f"<!-- report:begin {name} -->" in readme:
            readme = _write(readme, name, body)
    readme_path.write_text(readme)
    summary = {"commit": sha, "chainId": 1301, "deployments": deploy, "gas": gas,
               "testFunctions": counts, "claims": claims, "mutationScore": None}
    (ROOT / "docs" / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"report: {sum(counts.values())} test functions, {len(claims)} claims, pinned to {sha[:7]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
