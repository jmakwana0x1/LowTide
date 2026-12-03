"""Regenerates the measured sections of README.md and docs/DEEP_DIVE.md, and docs/summary.json, so no number in
either file is typed by hand.

Reads gas from snapshots/*.json, counts tests per engine from the test sources by name prefix, counts the numbered
properties per family in docs/PROPERTIES.md, renders the Claims Ledger from docs/claims.json with commit-pinned
permalinks, the deployments from deployments/, and the demo and its money ledger from the committed broadcast
records. Writes between the `<!-- report:begin NAME -->` and `<!-- report:end NAME -->` markers of each file in
TARGETS that has them; a block a file does not mark is left out of that file. Standard library only; run with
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
# Settled(bytes32,bytes32,uint256,uint256,uint256,uint256): PoolId is a bytes32 value type in the signature.
TOPIC_SETTLED = "0x59fd378c6c9325f7736a9923f7b79b5875ae059bd27c3d65db9a5c2522b7dd5d"
# Bar colour for the generated Mermaid charts, so they read on GitHub's light and dark themes.
XY_INIT = '%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2f6fdb"}}}}%%'
# Files whose report blocks this script fills; a missing file is skipped.
TARGETS = ["README.md", "docs/DEEP_DIVE.md"]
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


def _demo_ledger() -> tuple[str, dict]:
    """The demo's money in and out (D-01 on the live hook): every surcharge, young-exit refund and forfeit the hook
    took, against every amount it settled to a position, from the same broadcast records as the demo table. Step 6
    settles LP A, then LP B (script/DemoSteps.sol), so the settled amounts are labelled in that order."""
    tracked = _sh("git", "ls-files", "broadcast/Demo.s.sol/1301").split("\n")
    runs = sorted(f for f in tracked if re.search(r"run-[0-9]+\.json$", f))
    if len(runs) != len(DEMO_STEPS):
        return "The demo has not been recorded yet: `make sepolia-all`.", {}
    word = lambda data, i: int(data[2 + 64 * i: 2 + 64 * (i + 1)], 16)
    flows_in, flows_out = [], []
    for (step, _, _), path in zip(DEMO_STEPS, runs):
        run = json.loads((ROOT / path).read_text())
        for r in run["receipts"]:
            block = int(r["blockNumber"], 16)
            for log in r["logs"]:
                t0, d = log["topics"][0], log["data"]
                if t0 == TOPIC_SURCHARGED:
                    ask = bool(word(d, 0))
                    amounts = (0, word(d, 2)) if ask else (word(d, 2), 0)
                    flows_in.append((f"Surcharge on {'an ask' if ask else 'a bid'}-side swap", step, block, amounts))
                elif t0 == TOPIC_EXIT_PRICED:
                    if word(d, 1) or word(d, 2):
                        flows_in.append(("Young-exit refund", step, block, (word(d, 1), word(d, 2))))
                    if word(d, 3) or word(d, 4):
                        flows_in.append(("Young-exit forfeit", step, block, (word(d, 3), word(d, 4))))
                elif t0 == TOPIC_SETTLED:
                    who = "LP A" if not flows_out else "LP B" if len(flows_out) == 1 else f"position {len(flows_out) + 1}"
                    flows_out.append((f"Settled to {who}", step, block, (word(d, 2), word(d, 3))))
    tin = [sum(f[3][k] for f in flows_in) for k in (0, 1)]
    tout = [sum(f[3][k] for f in flows_out) for k in (0, 1)]
    dust = [tin[k] - tout[k] for k in (0, 1)]
    cols = [k for k in (0, 1) if tin[k] or tout[k]] or [1]
    amt = lambda a: " | ".join(f"{a[k] / 10**18:,.4f}" for k in cols)
    raw = lambda a: " | ".join(f"{a[k]:,}" for k in cols)
    head = ("| Flow | Step | Block | " + " | ".join(f"Token {k} (tokens)" for k in cols) + " | "
            + " | ".join(f"Token {k} (base units)" for k in cols) + " |\n|---|---|---|" + "---|" * (2 * len(cols)) + "\n")
    rows = [f"| {w} | {st} | {b:,} | {amt(a)} | {raw(a)} |" for w, st, b, a in flows_in]
    rows.append(f"| **Into the hook** | | | {amt(tin)} | {raw(tin)} |")
    rows += [f"| {w} | {st} | {b:,} | {amt(a)} | {raw(a)} |" for w, st, b, a in flows_out]
    rows.append(f"| **Out to positions** | | | {amt(tout)} | {raw(tout)} |")
    rows.append(f"| Rounding dust left in the hook (D-01) | | | | {raw(dust)} |")
    ratio = ""
    if len(flows_out) == 2 and flows_out[1][3][cols[-1]]:
        a, b = flows_out[0][3][cols[-1]], flows_out[1][3][cols[-1]]
        ratio = f"\n\nLP A received {a / b:.4f} times what LP B received ({a:,} to {b:,} base units)."
    k = cols[-1]
    nodes = "\n".join(f'    I{i}["{w}, step {st}<br/>{f[k] / 10**18:,.4f}"] --> H' for i, (w, st, _, f) in enumerate(flows_in))
    outs = "\n".join(f'    H --> O{i}["{w}<br/>{f[k] / 10**18:,.4f}"]' for i, (w, _, _, f) in enumerate(flows_out))
    chart = ("\n\n```mermaid\nflowchart LR\n" + nodes + f'\n    H(("Hook ledger<br/>{tin[k] / 10**18:,.4f} in<br/>'
             f'{tout[k] / 10**18:,.4f} out"))\n' + outs + f'\n    H -.-> D["{dust[k]:,} base units of dust<br/>stay in the hook"]\n```')
    note = ("\n\nDecoded by `make report` from the `Surcharged`, `ExitPriced` and `Settled` events in "
            "`broadcast/Demo.s.sol/1301/`. Settled amounts are owed to the position until it calls `claim`.")
    data = {"in": {f"token{k}": tin[k] for k in (0, 1)}, "out": {f"token{k}": tout[k] for k in (0, 1)},
            "dust": {f"token{k}": dust[k] for k in (0, 1)},
            "flows": [{"what": w, "step": st, "block": b, "amount0": a[0], "amount1": a[1]} for w, st, b, a in flows_in + flows_out]}
    return head + "\n".join(rows) + ratio + chart + note, data


def _properties() -> tuple[str, dict]:
    """The numbered properties per family in docs/PROPERTIES.md; stretch rows such as D-05b are left out."""
    text = (ROOT / "docs" / "PROPERTIES.md").read_text()
    families = []
    for m in re.finditer(r"^## ([A-Z]): (.+?) \((.+?)\)\s*$(.*?)(?=^## |\Z)", text, re.M | re.S):
        letter, title, where, body = m.groups()
        ids = sorted(set(re.findall(r"^\| \*{0,2}(" + letter + r"-[0-9]{2})\*{0,2} \|", body, re.M)))
        families.append((letter, title, where, ids))
    total = sum(len(ids) for *_, ids in families)
    rows = [f"| {l} | {t} | {w} | {len(ids)} | {ids[0]} to {ids[-1]} |" for l, t, w, ids in families if ids]
    table = ("| Family | What it guards | Where in the SPEC | Properties | IDs |\n|---|---|---|---|---|\n" + "\n".join(rows)
             + f"\n| | **Total** | | **{total}** | |")
    top = max(len(ids) for *_, ids in families) + 2
    chart = ("\n\n```mermaid\n" + XY_INIT + "\nxychart-beta horizontal\n    title \"" + f"{total} numbered properties, by family" + "\"\n    x-axis ["
             + ", ".join(f'"{l} {t.replace("the ", "")}"' for l, t, _, ids in families if ids) + f"]\n    y-axis \"Properties\" 0 --> {top}\n    bar ["
             + ", ".join(str(len(ids)) for *_, ids in families if ids) + "]\n```")
    note = "\n\nCounted by `make report` from the rows of [docs/PROPERTIES.md](docs/PROPERTIES.md); D-05b is a stretch goal and not counted."
    return table + chart + note, {l: len(ids) for l, _, _, ids in families}


def _tests_chart(counts: dict) -> str:
    """The test functions per engine as a bar chart, the same numbers as the tests table."""
    short = {"Foundry unit": "Unit", "Foundry fuzz": "Fuzz", "Foundry invariants": "Invariants",
             "Chimera (Echidna, Medusa, Foundry)": "Chimera", "Halmos": "Halmos",
             "Halmos (deferred, not gating)": "Halmos, by hand", "Differential (Python reference)": "Differential"}
    order = [e for e in short if e in counts or e == "Halmos (deferred, not gating)"]
    top = (max(counts.values()) // 20 + 1) * 20
    return ("```mermaid\n" + XY_INIT + "\nxychart-beta horizontal\n    title \"" + f"{sum(counts.values())} test functions, by engine" + "\"\n    x-axis ["
            + ", ".join(f'"{short[e]}"' for e in order) + f"]\n    y-axis \"Test functions\" 0 --> {top}\n    bar ["
            + ", ".join(str(counts.get(e, 0)) for e in order) + "]\n```")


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
    ledger_md, ledger = _demo_ledger()
    props_md, props = _properties()
    sections = [("tests", counts_md), ("gas", gas_md), ("claims", claims_md), ("deployments", deploy_md),
                ("depth", _depth()), ("demo", _demo()), ("backtest", _backtest()), ("demo-ledger", ledger_md),
                ("properties", props_md), ("tests-chart", _tests_chart(counts))]
    for target in TARGETS:
        path = ROOT / target
        if not path.exists():
            continue
        text = path.read_text()
        for name, body in sections:
            if f"<!-- report:begin {name} -->" in text:
                # A file under docs/ links to its neighbours without the docs/ prefix the README needs.
                text = _write(text, name, body.replace("](docs/", "](") if target.startswith("docs/") else body)
        path.write_text(text)
    summary = {"commit": sha, "chainId": 1301, "deployments": deploy, "gas": gas,
               "testFunctions": counts, "properties": props, "demoLedger": ledger, "claims": claims,
               "mutationScore": None}
    (ROOT / "docs" / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"report: {sum(counts.values())} test functions, {sum(props.values())} properties, {len(claims)} claims, "
          f"pinned to {sha[:7]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
