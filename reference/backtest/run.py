"""Backtest: how often the 2% band runs short on 23 mainnet pools, if each pool's target were its usual depth.

Data (reference/backtest/data/): one exact book reading per pool, side and day at several band widths, 90 days to
23 Nov, for 23 Uniswap v3 pools on mainnet split into blue chips and others. Standard library only; run with
`python3 -I reference/backtest/run.py` (`make backtest`).

Method, per pool and side, on the 2% band:
- depth is the exact executable depth to the band edge in token units (`true_raw`);
- the target is that side's own 90-day median depth, the depth a curator would call usual;
- a reading is short when depth is below 75% of the target (SPEC 5.3 with `thresholdBps = 2500`);
- the toll is the SPEC 5.3 ramp, `maxRatePips * (1 - P / (0.75 * T))` with `maxRatePips = 10,000` (1%);
- readings with zero depth are declined walks (property M-08): no toll, and left out of the counts.

The readings are daily samples, so the result is a share of sampled blocks, not of every block. Two backtest
questions the data cannot answer are open: the toll collected under routing bounds (one reading a day, and volume
without direction), and the share paid to liquidity present at the open (positions are not block by block).
"""
from __future__ import annotations

import csv
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

DATA = Path(__file__).resolve().parent / "data"
BAND_PCT = 2.0
THRESHOLD = 0.75  # short below 75% of the target: SPEC 2.1 default thresholdBps = 2500
MAX_TOLL_PCT = 1.0  # SPEC 2.1 default maxRatePips = 10,000, which is 1%

# The table published in the README; the script fails if the data no longer reproduces it.
EXPECTED = {"blue": (223, 1440, 0.21), "other": (501, 2613, 0.39)}
EXPECTED_P99_RATIO = 1.5746


def _readings() -> tuple[list[dict], int]:
    """The 2% band readings with a measured depth, and the count of all 2% readings; zero-depth readings carry no
    ratio and are declined walks."""
    with open(DATA / "phase0_saturation_books.csv", newline="") as f:
        rows = [r for r in csv.DictReader(f) if r["x_pct"] and float(r["x_pct"]) == BAND_PCT]
    return [r for r in rows if r["ratio"]], len(rows)


def _pools() -> dict[str, dict]:
    """Pool metadata by lowercase address: pair name, fee tier and group."""
    with open(DATA / "phase0_universe.json") as f:
        pools = json.load(f)["pools"]
    return {
        p["pool"].lower(): {
            "name": f"{p['token0']}/{p['token1']} {p['fee'] / 10000:.2f}%",
            "group": "blue" if p["group"] == "blue" else "other",
        }
        for p in pools
    }


def _p99(values: list[float]) -> float:
    """The 99th percentile by linear interpolation between closest ranks."""
    v = sorted(values)
    k = 0.99 * (len(v) - 1)
    lo = int(k)
    return v[lo] + (v[min(lo + 1, len(v) - 1)] - v[lo]) * (k - lo)


def main() -> int:
    readings, all_count = _readings()
    pools = _pools()
    by_side: dict[tuple[str, str], list[tuple[str, float]]] = defaultdict(list)
    for r in readings:
        by_side[(r["pool"].lower(), r["side"])].append((r["date"], float(r["true_raw"])))

    groups = defaultdict(lambda: {"short": 0, "total": 0, "tolls": []})
    short_days: dict[str, set[str]] = defaultdict(set)
    for (pool, _side), series in by_side.items():
        target = statistics.median(depth for _, depth in series)
        g = groups[pools[pool]["group"]]
        for date, depth in series:
            g["total"] += 1
            if depth < THRESHOLD * target:
                g["short"] += 1
                g["tolls"].append(MAX_TOLL_PCT * (1 - depth / (THRESHOLD * target)))
                short_days[pool].add(date)

    p99 = _p99([float(r["ratio"]) for r in readings])
    print("| Group | Readings short | Average toll when short |")
    print("|---|---|---|")
    label = {"blue": "Blue chips", "other": "Others"}
    result = {}
    for key in ("blue", "other"):
        g = groups[key]
        n_pools = sum(1 for p in {k[0] for k in by_side} if pools[p]["group"] == key)
        toll = statistics.mean(g["tolls"])
        result[key] = (g["short"], g["total"], round(toll, 2))
        print(
            f"| {label[key]} ({n_pools} pools) | {g['short']} of {g['total']:,} ({100 * g['short'] / g['total']:.1f}%) "
            f"| {toll:.2f}% |"
        )
    print()
    print("| Pool | Group | Days with a side short |")
    print("|---|---|---|")
    days = {p: len(short_days.get(p, ())) for p in {k[0] for k in by_side}}
    for pool in sorted(days, key=lambda p: (-days[p], pools[p]["name"])):
        print(f"| {pools[pool]['name']} | {label[pools[pool]['group']]} | {days[pool]} |")
    print()
    print(f"Declined walks (zero depth, no toll, not counted): {all_count - len(readings)} readings.")
    print(f"Naive in-band depth over exact depth, 2% band, p99 over {len(readings):,} readings: {p99:.4f}.")

    if result != EXPECTED or round(p99, 4) != EXPECTED_P99_RATIO:
        print(f"MISMATCH: expected {EXPECTED} and p99 {EXPECTED_P99_RATIO}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
