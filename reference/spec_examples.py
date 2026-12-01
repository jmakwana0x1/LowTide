"""Worked examples for docs/SPEC.md, computed with the spec's integer formulas.

Run: python3 -I reference/spec_examples.py
Every number quoted in SPEC.md Appendix B is printed by this script. If you change a formula in the
spec, change it here first and paste the new output into Appendix B.
"""

from decimal import ROUND_FLOOR, Decimal, getcontext
from fractions import Fraction
from math import floor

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


def rate_exact(priced: int, target: int, threshold_bps: int, max_rate_pips: int) -> Fraction:
    """SPEC 8.3: the SPEC 5.3 ramp without its final floor, as an exact fraction of pips."""
    den = target * (BPS - threshold_bps)
    num = den - priced * BPS
    return Fraction(0) if num <= 0 else Fraction(max_rate_pips * num, den)


def individual_refund(volume: int, priced: int, c_x: int, r: int, target: int, s0: int, rmax: int) -> int:
    """SPEC 8.3, per-lot term: floor(V * (rate_u(P - c) - r) / 1e6). Counterfactual unfloored, r as stored, one floor."""
    return floor(volume * (rate_exact(max(priced - c_x, 0), target, s0, rmax) - r) / PIPS)


def joint_discount(volume: int, priced: int, y_hat: int, r: int, target: int, s0: int, rmax: int) -> int:
    """SPEC 8.3, joint discount J: floor(V * (rate_u(max(P - Yhat, 0)) - r) / 1e6). r as stored, one floor."""
    return floor(volume * (rate_exact(max(priced - y_hat, 0), target, s0, rmax) - r) / PIPS)


def individual_refund_charged(volume: int, priced: int, c_x: int, fees: int, target: int, s0: int, rmax: int,
                              forfeited: int = 0) -> int:
    """SPEC 8.3 (1.1.17): max(0, floor(V * rate_u(P - X - c) / 1e6 - F)), with F the fees actually charged in the block
    and X the block's forfeited depth when the term is priced."""
    return max(0, floor(volume * rate_exact(max(priced - forfeited - c_x, 0), target, s0, rmax) / PIPS - fees))


def joint_discount_charged(volume: int, priced: int, y_hat: int, fees: int, target: int, s0: int, rmax: int) -> int:
    """SPEC 8.3 (1.1.15): J = max(0, floor(V * rate_u(max(P - Yhat, 0)) / 1e6 - F))."""
    return max(0, floor(volume * rate_exact(max(priced - y_hat, 0), target, s0, rmax) / PIPS - fees))


def share_up(joint: int, c_up_x: int, y_hat: int) -> int:
    """SPEC 8.3, a lot's share of J: ceil(J * cup / Yhat), against the remover (SPEC 13, "Refund, joint share").

    cup is the lot's contribution at the block's open rounded up; Yhat is the ghost walk rounded down per step.
    """
    if y_hat == 0:
        return 0
    return -(-joint * c_up_x // y_hat)


def convert_up(amount: int, sqrt_price_x96: int, zero_to_one: bool) -> int:
    """SPEC 8.3, refund conversion at a block's open price, rounded up twice against the remover.

    token0 -> token1: ceil(ceil(a * p / 2^96) * p / 2^96). token1 -> token0: ceil(ceil(a * 2^96 / p) * 2^96 / p).
    """
    q96 = 1 << 96
    if zero_to_one:
        t = -(-amount * sqrt_price_x96 // q96)
        return -(-t * sqrt_price_x96 // q96)
    t = -(-amount * q96 // sqrt_price_x96)
    return -(-t * q96 // sqrt_price_x96)


def decay(w0: int, delta_blocks: int, half_life: int) -> int:
    """SPEC 5.2. Exponential half-life, W0 * 2^(-d/H), rounded down.

    Solidity computes the factor with Solady expWad in 18-decimal fixed point; this reference uses
    60-digit decimal arithmetic, so the two agree to within one unit at these magnitudes.
    """
    getcontext().prec = 60
    factor = Decimal(2) ** (Decimal(-delta_blocks) / Decimal(half_life))
    return int((Decimal(w0) * factor).to_integral_value(rounding=ROUND_FLOOR))


RATE_SCALE = 1 << 96


def _ceil(x: Fraction) -> int:
    return -((-x.numerator) // x.denominator)


def entry_dust(surcharge: int, steps: list[list[Fraction]]) -> dict:
    """SPEC 4.4 and 7.5 for one entry, from exact per-step, per-position inputs.

    `steps[j][i]` is position i's exact real-valued input over walk step j. The meter rounds each step's total up
    (SPEC 13, "Depth"), each contribution is the position's exact total rounded down once (SPEC 13,
    "Contribution"), `w = floor(S * Q / D)` and each earning is `floor(c * w / Q)`. Requires D > 0.
    """
    n_pos = len(steps[0])
    depth = sum(_ceil(sum(step, Fraction(0))) for step in steps)
    exact = [sum((step[i] for step in steps), Fraction(0)) for i in range(n_pos)]
    contributions = [floor(y) for y in exact]
    w = surcharge * RATE_SCALE // depth
    earnings = [c * w // RATE_SCALE for c in contributions]
    # n counts positions in the band: a nonzero exact contribution, even one that rounds down to zero.
    nonzero = sum(1 for y in exact if y > 0)
    return {
        "depth": depth, "contributions": contributions, "w": w, "earnings": earnings,
        "dust": surcharge - sum(earnings), "steps": len(steps), "n": nonzero,
    }


def dust_bound(surcharge: int, depth: int, steps: int, n: int) -> int:
    """SPEC 7.5: dust_e < n_e + ceil(D_e / 2^96) + ceil(S_e * (k_e + n_e) / D_e). Returns the strict bound."""
    return n + -(-depth // RATE_SCALE) + -(-surcharge * (steps + n) // depth)


def main() -> None:
    target, s0, rmax, H = 100_000, 2_500, 10_000, 60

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

    print("\n== B.5 Withheld depth after an aged withdrawal of 30,000 (H = 60 blocks)")
    for blocks in (0, 30, 60, 120, 180):
        w_left = decay(30_000, blocks, H)
        priced = 60_000 + w_left
        print(f"+{blocks:>3} blocks: W {w_left:>6,} priced {priced:>6,} rate {rate_pips(priced, target, s0, rmax):>5,} pips")

    print("\n== B.6 Coalition spoof: young lots that each look harmless alone (measured at the block's open)")
    volume, r_q = v_spoofer + v_others, r_with
    for lots in (2, 3):
        c_lot = c_spoof // lots
        y_hat = c_lot * lots
        joint = joint_discount(volume, d_before + y_hat, y_hat, r_q, target, s0, rmax)
        ind = individual_refund(volume, d_before + y_hat, c_lot, r_q, target, s0, rmax)
        share = share_up(joint, c_lot, y_hat)
        per_lot = max(ind, share)
        total = per_lot * lots
        print(
            f"{lots} lots of {c_lot:,}: J {joint}, per lot individual {ind} share {share} -> pays {per_lot}; "
            f"total {total} (>= J: {total >= joint}); spoofer net {saved - total}"
        )

    print("\n== B.7 Refund currency: a bid refund against a token1-only withdrawal")
    sqrt_p = (1 << 96) * 11 // 10  # price 1.21 token1 per token0
    refund0, withdrawn0, withdrawn1 = 100, 0, 5_000
    taken0 = min(refund0, withdrawn0)
    converted1 = min(convert_up(refund0 - taken0, sqrt_p, True), withdrawn1)
    print(f"refund {refund0} token0, withdrawn {withdrawn0} token0 and {withdrawn1:,} token1, sqrtPriceX96 = 1.1 * 2^96")
    owed1 = convert_up(refund0 - taken0, sqrt_p, True)
    waived1 = owed1 - converted1
    print(f"taken {taken0} token0 and {converted1} token1 (to S_ask); waived {waived1} token1")

    print("\n== B.8 Charged rate subtracted as stored (target 100,000; threshold 25%; max 0.75%)")
    b8 = charged_rate_example()
    print(f"P {b8['priced']:,}, Yhat {b8['y_hat']}: rate_u(P - Yhat) = {float(b8['rate_u'])} pips, charged r = floor({float(b8['r_u'])}) = {b8['r']} pips")
    print(f"V {b8['volume']:,}: J {b8['joint']}, discount actually received {b8['received']}; subtracting unfloored r gives {b8['naive']}")


def charged_rate_example() -> dict:
    """SPEC 8.3 and Appendix B.8: rate_u(P - Yhat) = 5.1 pips, unfloored charged rate 0.9 pips, stored r = 0."""
    target, s0, rmax = 100_000, 2_500, 7_500
    priced, y_hat, volume = 74_991, 42, 10_000_000
    r_u = rate_exact(priced, target, s0, rmax)
    r = rate_pips(priced, target, s0, rmax)
    rate_u = rate_exact(priced - y_hat, target, s0, rmax)
    joint = joint_discount(volume, priced, y_hat, r, target, s0, rmax)
    received = volume * (floor(rate_u) - r) // PIPS
    naive = floor(volume * (rate_u - r_u) / PIPS)
    return {
        "priced": priced, "y_hat": y_hat, "volume": volume, "r_u": r_u, "r": r,
        "rate_u": rate_u, "joint": joint, "received": received, "naive": naive,
    }


if __name__ == "__main__":
    main()
