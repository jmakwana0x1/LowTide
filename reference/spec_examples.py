"""Worked examples for docs/SPEC.md, computed with the spec's integer formulas.

Run: python3 -I reference/spec_examples.py
Every number quoted in SPEC.md Appendix B is printed by this script. If you change a formula in the
spec, change it here first and paste the new output into Appendix B.
"""

from decimal import ROUND_FLOOR, Decimal, getcontext

PIPS = 1_000_000
BPS = 10_000


def rate_pips(priced: int, target: int, threshold_bps: int, max_rate_pips: int) -> int:
    """SPEC 5.3. Linear ramp from zero at the threshold shortfall to max_rate at zero priced depth."""
    den = target * (BPS - threshold_bps)
    num = den - priced * BPS
    if num <= 0:
        return 0
    return max_rate_pips * num // den


def fee_exact_in(gross_in: int, r: int) -> int:
    """SPEC 6.1. fee = ceil(A * r / (1e6 + r)); a fee that would consume the whole input is waived."""
    if r == 0:
        return 0
    fee = -(-gross_in * r // (PIPS + r))
    return 0 if fee >= gross_in else fee


def fee_exact_out(net_in: int, r: int) -> int:
    """SPEC 6.2. fee = ceil(N * r / 1e6)."""
    if r == 0:
        return 0
    return -(-net_in * r // PIPS)


def decay(w0: int, delta_blocks: int, half_life: int) -> int:
    """SPEC 5.2. Exponential half-life, W0 * 2^(-d/H), rounded down.

    Solidity computes the factor with Solady expWad in 18-decimal fixed point; this reference uses
    60-digit decimal arithmetic, so the two agree to within one unit at these magnitudes.
    """
    getcontext().prec = 60
    factor = Decimal(2) ** (Decimal(-delta_blocks) / Decimal(half_life))
    return int((Decimal(w0) * factor).to_integral_value(rounding=ROUND_FLOOR))


def main() -> None:
    target, s0, rmax, H = 100_000, 2_500, 10_000, 300

    print("== B.1 Rate curve (target 100,000; threshold 25%; max 1.00%)")
    for priced in (100_000, 80_000, 75_000, 67_500, 60_000, 30_000, 0):
        print(f"priced {priced:>7,} -> rate {rate_pips(priced, target, s0, rmax):>6,} pips")

    print("\n== B.2 Collection at rate 2,000 pips (0.20%)")
    r = rate_pips(60_000, target, s0, rmax)
    a = 10_020
    f_in = fee_exact_in(a, r)
    print(f"exact-in  gross {a:,} -> fee {f_in}, net to pool {a - f_in:,}")
    n = 10_000
    print(f"exact-out net   {n:,} -> fee {fee_exact_out(n, r)}, swapper pays {n + fee_exact_out(n, r):,}")
    print(f"dust      gross 1 at max rate -> fee {fee_exact_in(1, rmax)} (waived)")

    print("\n== B.3 Distribution of one block's surcharge")
    s_ask, d_ask, c_a, c_b = 20, 60_000, 40_000, 20_000
    q = 1 << 96
    w = s_ask * q // d_ask
    earn_a, earn_b = c_a * w // q, c_b * w // q
    print(f"S={s_ask}, D={d_ask:,}: A({c_a:,}) earns {earn_a}, B({c_b:,}) earns {earn_b}, dust {s_ask - earn_a - earn_b}")

    print("\n== B.4 Cross-block spoof and its refund")
    d_before, c_spoof = 60_000, 30_000
    v_spoofer, v_others = 40_000, 10_000
    r_with = rate_pips(d_before + c_spoof, target, s0, rmax)
    r_without = rate_pips(d_before, target, s0, rmax)
    saved = v_spoofer * (r_without - r_with) // PIPS
    refund = (v_spoofer + v_others) * (r_without - r_with) // PIPS
    print(f"rate with spoof {r_with} pips, without {r_without} pips")
    print(f"spoofer saved {saved}, refund charged {refund}, net to spoofer {saved - refund}")

    print("\n== B.5 Withheld depth after an aged withdrawal of 30,000 (H = 300 blocks)")
    for blocks in (0, 150, 300, 600, 900):
        w_left = decay(30_000, blocks, H)
        priced = 60_000 + w_left
        print(f"+{blocks:>3} blocks: W {w_left:>6,} priced {priced:>6,} rate {rate_pips(priced, target, s0, rmax):>5,} pips")


if __name__ == "__main__":
    main()
