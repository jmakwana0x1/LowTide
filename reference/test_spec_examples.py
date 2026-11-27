"""Unit tests on the reference formulas of docs/SPEC.md. Run: python3 -I reference/test_spec_examples.py

Plain asserts, no test framework, so CI needs nothing beyond Python. The hook gets the same tests in Phase 5.
"""

import sys
from fractions import Fraction
from math import floor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from spec_examples import (  # noqa: E402
    PIPS,
    charged_rate_example,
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


def main() -> None:
    tests = [test_X01_refundCoversChargedDiscount, test_X01_refundCoversChargedDiscountSweep]
    for test in tests:
        test()
        print(f"PASS {test.__name__}")
    print(f"{len(tests)} passed")


if __name__ == "__main__":
    main()
