"""Unit tests on the reference formulas of docs/SPEC.md. Run: python3 -I reference/test_spec_examples.py

Plain asserts, no test framework, so CI needs nothing beyond Python. The hook gets the same tests in Phase 5.
"""

import random
import sys
from fractions import Fraction
from math import floor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from spec_examples import (  # noqa: E402
    PIPS,
    RATE_SCALE,
    charged_rate_example,
    dust_bound,
    entry_dust,
    individual_refund,
    joint_discount,
    rate_exact,
    rate_pips,
)


def test_X01_refundCoversChargedDiscount() -> None:
    """Property X-01: a refund term is never below V * (floor(rate(P - Y)) - r_s(q)) / PIPS.

    SPEC 8.3 and Appendix B.8: rate_u(P - Yhat) = 5.1 pips and the charged rate is 0.9 pips unfloored, so the
    stored r_s(q) is 0. The discount takers actually received is 50; J must be at least that.
    """
    b8 = charged_rate_example()

    assert b8["rate_u"] == Fraction(51, 10), b8
    assert b8["r_u"] == Fraction(9, 10) and b8["r"] == 0, b8
    assert b8["received"] == 50, b8
    assert b8["joint"] == 51, b8
    assert b8["joint"] >= b8["received"], b8
    assert b8["naive"] == 42 and b8["naive"] < b8["received"], "subtracting the unfloored r undercharges"


def test_X01_refundCoversChargedDiscountSweep() -> None:
    """Property X-01, swept: both refund terms cover the discount takers actually received at the charged rate.

    Domain: target 100,000, threshold 25%, max 0.75%, P in [74,900, 75,100), Yhat in [0, 120), V 10,000,000.
    """
    target, s0, rmax, volume = 100_000, 2_500, 7_500, 10_000_000
    for priced in range(74_900, 75_100):
        r = rate_pips(priced, target, s0, rmax)
        for y_hat in range(0, 120):
            joint = joint_discount(volume, priced, y_hat, r, target, s0, rmax)
            received = volume * (floor(rate_exact(max(priced - y_hat, 0), target, s0, rmax)) - r) // PIPS
            assert joint >= received, ("J", priced, y_hat, joint, received)
            individual = individual_refund(volume, priced, y_hat, r, target, s0, rmax)
            assert individual >= received, ("individual", priced, y_hat, individual, received)


def _check_entry(surcharge: int, steps: list[list[Fraction]]) -> tuple[dict, int]:
    """Asserts M-04 and the SPEC 7.5 dust bound on one entry; returns the entry and its bound."""
    e = entry_dust(surcharge, steps)
    gap = e["depth"] - sum(e["contributions"])
    assert 0 <= gap < e["steps"] + e["n"], ("M-04", gap, e["steps"], e["n"])
    assert sum(e["earnings"]) <= surcharge, ("overpaid", e)
    bound = dust_bound(surcharge, e["depth"], e["steps"], e["n"])
    assert 0 <= e["dust"] < bound, ("D-01", e["dust"], bound, e)
    return e, bound


def _spanning_book(rng: random.Random, n: int, k: int, scale: int) -> list[list[Fraction]]:
    """n positions that all span the band, so each step's input is split in proportion to liquidity, as in v4.

    Position totals have fractional parts skewed toward 1 (each floor loses almost a unit) and the first k - 1
    step totals sit just above an integer (each ceiling gains almost a unit).
    """
    denom = 1 << 20
    totals = [Fraction(rng.randrange(scale), 1) + 1 - Fraction(rng.randrange(1, denom // 8), denom) for _ in range(n)]
    whole = sum(totals, Fraction(0))
    step_totals = []
    left = whole
    for _ in range(k - 1):
        x = Fraction(int(whole / k), 1) + Fraction(rng.randrange(1, denom // 64), denom)
        x = min(x, left / 2)
        step_totals.append(x)
        left -= x
    step_totals.append(left)
    return [[y * x / whole for y in totals] for x in step_totals]


def test_M04_gapBelowStepsPlusPositions() -> None:
    """Property M-04: sum c <= D and D - sum c < steps + n, n counting positions whose contribution rounds to zero.

    SPEC 4.4 counterexample to the old bound: one step, two positions of exact contribution 0.6 each gives D = 2,
    sum c = 0, a gap of 2, above the step count (1) and below steps + n (3).
    """
    e = entry_dust(1, [[Fraction(3, 5), Fraction(3, 5)]])

    assert e["depth"] == 2 and e["contributions"] == [0, 0], e
    assert e["depth"] - sum(e["contributions"]) == 2 > e["steps"], e
    assert e["depth"] - sum(e["contributions"]) < e["steps"] + e["n"], e


def test_D01_dustBelowBound() -> None:
    """Property D-01, per entry (SPEC 7.5): dust_e < n_e + ceil(D_e / 2^96) + ceil(S_e * (k_e + n_e) / D_e).

    Seeded fuzz, 3,000 cases. Domain: 1 to 8 positions, 1 to 32 steps, exact inputs with denominators up to 2^20 and
    position totals up to 2^8 (tiny depth), surcharge 1 to 2^64. Half the cases are random splits, half are books
    whose positions span the band with floors and ceilings both near a full unit. Also asserts the bound is tight:
    some case reaches at least 90% of it, so the bound is not loose by a factor.
    """
    rng = random.Random(20261127)
    best = Fraction(0)
    for case in range(3000):
        n, k = rng.randint(1, 8), rng.randint(1, 32)
        surcharge = rng.randint(1, 1 << 64)
        if case % 2:
            steps = _spanning_book(rng, n, k, 1 << rng.randint(0, 8))
        else:
            denom = 1 << rng.randint(0, 20)
            steps = [[Fraction(rng.randrange(1, 1 << 8 + 20), denom) for _ in range(n)] for _ in range(k)]
        e, bound = _check_entry(surcharge, steps)
        best = max(best, Fraction(e["dust"], bound))
    assert best >= Fraction(9, 10), ("bound never approached", float(best))
    print(f"     max dust / bound over the sweep: {float(best):.4f}")


def test_D01_dustBoundAboveRateScale() -> None:
    """Property D-01, general term (SPEC 7.5): with D_e >= 2^96 the 1 of the headline form is ceil(D_e / 2^96)."""
    rng = random.Random(96)
    for _ in range(200):
        n, k = rng.randint(1, 8), rng.randint(1, 32)
        steps = [[Fraction(rng.randrange(RATE_SCALE << 3, RATE_SCALE << 6), rng.randint(1, 7)) for _ in range(n)]
                 for _ in range(k)]
        e, _ = _check_entry(rng.randint(1, 1 << 128), steps)
        assert e["depth"] >= RATE_SCALE, e


def main() -> None:
    tests = [
        test_X01_refundCoversChargedDiscount,
        test_X01_refundCoversChargedDiscountSweep,
        test_M04_gapBelowStepsPlusPositions,
        test_D01_dustBelowBound,
        test_D01_dustBoundAboveRateScale,
    ]
    for test in tests:
        test()
        print(f"PASS {test.__name__}")
    print(f"{len(tests)} passed")


if __name__ == "__main__":
    main()
