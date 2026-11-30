"""Independent band-depth reference for LOWTIDE, in exact integer arithmetic.

Ported from KEEL `sim/depth_reference.py` (commit c9a5533), which was written from the concentrated-liquidity
specification (Uniswap v3 whitepaper section 6 and the published swap-step and bitmap-stepping semantics) and
verified against QuoterV2 on 2,500 real mainnet walks. It shares no code with `src/`.

Added for LOWTIDE, written from docs/SPEC.md rather than from the Solidity:
    band_edges(p, band_bps)       SPEC 1 "Band" and SPEC 13 "Band edges"
    step_bound(band_bps, spacing) SPEC 2.3 step 3 and SPEC 13 "Step bound"
    tick_at_sqrt(s)               the largest tick whose sqrt price is at most s, by bisection on sqrt_at_tick

Measured quantity (SPEC 4.1): the pre-fee input that moves the price from the open price to a band edge. Every
step reaches its step target, so each step's input is the amount delta over the step, rounded up as the pool
rounds it. Zero-liquidity intervals cost nothing to cross.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from fractions import Fraction
from math import isqrt

Q96 = 1 << 96
BPS = 10_000
PIPS = 1_000_000
MIN_TICK, MAX_TICK = -887272, 887272
MIN_SQRT = 4295128739
MAX_SQRT = 1461446703485210103287273052203988822378723970342
SQRT_INPUT_SCALE = 10**32  # (1e18)^2 / BPS: isqrt((BPS -/+ x) * 1e32) is sqrt(1 -/+ x) in 1e18 fixed point
WAD = 10**18

# getSqrtRatioAtTick: the canonical constants, sqrt(1.0001)^(-2^i) in Q128.
_RATIOS = [
    0xfffcb933bd6fad37aa2d162d1a594001, 0xfff97272373d413259a46990580e213a, 0xfff2e50f5f656932ef12357cf3c7fdcc,
    0xffe5caca7e10e4e61c3624eaa0941cd0, 0xffcb9843d60f6159c9db58835c926644, 0xff973b41fa98c081472e6896dfb254c0,
    0xff2ea16466c96a3843ec78b326b52861, 0xfe5dee046a99a2a811c461f1969c3053, 0xfcbe86c7900a88aedcffc83b479aa3a4,
    0xf987a7253ac413176f2b074cf7815e54, 0xf3392b0822b70005940c7a398e4b70f3, 0xe7159475a2c29b7443b29c7fa6e889d9,
    0xd097f3bdfd2022b8845ad8f792aa5825, 0xa9f746462d870fdf8a65dc1f90e061e5, 0x70d869a156d2a1b890bb3df62baf32f7,
    0x31be135f97d08fd981231505542fcfa6, 0x9aa508b5b7a84e1c677de54f3e99bc9, 0x5d6af8dedb81196699c329225ee604,
    0x2216e584f5fa1ea926041bedfe98, 0x48a170391f7dc42444e8fa2,
]
_UINT256_MAX = (1 << 256) - 1


def sqrt_at_tick(tick: int) -> int:
    """sqrt(1.0001^tick) as Q96, rounded up, from the canonical constants."""
    a = abs(tick)
    assert a <= MAX_TICK
    ratio = _RATIOS[0] if a & 1 else 1 << 128
    for i in range(1, 20):
        if a & (1 << i):
            ratio = (ratio * _RATIOS[i]) >> 128
    if tick > 0:
        ratio = _UINT256_MAX // ratio
    return (ratio >> 32) + (1 if ratio & 0xFFFFFFFF else 0)


def tick_at_sqrt(s: int) -> int:
    """The largest tick t with sqrt_at_tick(t) <= s. sqrt_at_tick is strictly increasing, so bisection is exact."""
    assert MIN_SQRT <= s < MAX_SQRT
    lo, hi = MIN_TICK, MAX_TICK
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if sqrt_at_tick(mid) <= s:
            lo = mid
        else:
            hi = mid - 1
    return lo


def band_edges(p: int, band_bps: int) -> tuple[int, int]:
    """SPEC 1: (e_bid, e_ask) for open price p and half-width band_bps.

    SPEC 13 "Band edges": floor sqrt in 1e18 fixed point, floor the product with p, clamp into
    [MIN_SQRT + 1, MAX_SQRT - 1], then cap at p.
    """
    f_bid = isqrt((BPS - band_bps) * SQRT_INPUT_SCALE)  # down: floor sqrt
    f_ask = isqrt((BPS + band_bps) * SQRT_INPUT_SCALE)  # down: floor sqrt
    raw_bid = p * f_bid // WAD  # down: floor of the product
    raw_ask = p * f_ask // WAD  # down: floor of the product
    e_bid = min(p, max(raw_bid, MIN_SQRT + 1))
    e_ask = max(p, min(raw_ask, MAX_SQRT - 1))
    return e_bid, e_ask


def step_bound(band_bps: int, spacing: int) -> int:
    """SPEC 2.3 step 3: the downward side spans R ticks; a walk takes at most R // spacing + 3 steps.

    SPEC 13 "Step bound": floor sqrt, floor the division, floor tick; each only widens R.
    """
    f = isqrt((BPS - band_bps) * SQRT_INPUT_SCALE)  # down: floor sqrt
    t = tick_at_sqrt(f * Q96 // WAD)  # down: floor division, then the largest tick at or below
    r = -t + 1
    return r // spacing + 3


def _div_up(a: int, b: int) -> int:
    return -(-a // b)


def amount0_delta(sa: int, sb: int, liq: int, up: bool) -> int:
    if sa > sb:
        sa, sb = sb, sa
    n1, n2 = liq << 96, sb - sa
    if up:
        return _div_up(_div_up(n1 * n2, sb), sa)
    return (n1 * n2 // sb) // sa


def amount1_delta(sa: int, sb: int, liq: int, up: bool) -> int:
    if sa > sb:
        sa, sb = sb, sa
    return _div_up(liq * (sb - sa), Q96) if up else liq * (sb - sa) // Q96


@dataclass
class Book:
    """Pool state sufficient to walk: price, current tick, active liquidity, and per-tick
    (liquidityGross, liquidityNet). A tick is initialized iff its gross is nonzero."""
    sqrt_price: int
    tick: int
    liquidity: int
    tick_spacing: int
    fee: int  # pips
    ticks: dict[int, list[int]] = field(default_factory=dict)  # tick -> [gross, net]
    _bitmap: dict[int, int] | None = None

    def bitmap(self) -> dict[int, int]:
        if self._bitmap is None:
            bm: dict[int, int] = {}
            for t, (g, _) in self.ticks.items():
                if g:
                    c = t // self.tick_spacing
                    bm[c >> 8] = bm.get(c >> 8, 0) | (1 << (c & 0xFF))
            self._bitmap = bm
        return self._bitmap

    def next_initialized(self, tick: int, lte: bool) -> tuple[int, bool]:
        """Next initialized tick within one 256-bit bitmap word, else the word boundary."""
        ts = self.tick_spacing
        c = tick // ts  # floor division rounds toward negative infinity, as the bitmap compresses
        bm = self.bitmap()
        if lte:
            word, bit = c >> 8, c & 0xFF
            masked = bm.get(word, 0) & ((1 << (bit + 1)) - 1)
            if masked:
                return (c - (bit - (masked.bit_length() - 1))) * ts, True
            return (c - bit) * ts, False
        c += 1
        word, bit = c >> 8, c & 0xFF
        masked = bm.get(word, 0) & ~((1 << bit) - 1) & _UINT256_MAX
        if masked:
            lsb = (masked & -masked).bit_length() - 1
            return (c + (lsb - bit)) * ts, True
        return (c + (255 - bit)) * ts, False


@dataclass
class Walk:
    amount_in: int  # pre-fee input, D
    fee: int
    steps: int
    crossings: int  # initialized ticks crossed


def walk(book: Book, limit: int) -> Walk:
    """Walk from the book's price to sqrt-price `limit`, uncapped. limit == price is the empty band (SPEC 4.1)."""
    if limit == book.sqrt_price:
        return Walk(0, 0, 0, 0)
    zero_for_one = limit < book.sqrt_price
    assert (MIN_SQRT < limit) if zero_for_one else (limit < MAX_SQRT)
    sp, tick, liq = book.sqrt_price, book.tick, book.liquidity
    a_in = fee_total = steps = crossings = 0
    fpips = book.fee
    while sp != limit:
        nxt, init = book.next_initialized(tick, zero_for_one)
        nxt = max(MIN_TICK, min(MAX_TICK, nxt))
        s_next = sqrt_at_tick(nxt)
        target = limit if (s_next < limit if zero_for_one else s_next > limit) else s_next
        # SPEC 13 "Depth": up, per step, as the pool rounds the input
        step_in = amount0_delta(target, sp, liq, True) if zero_for_one else amount1_delta(sp, target, liq, True)
        step_fee = _div_up(step_in * fpips, PIPS - fpips)
        a_in += step_in
        fee_total += step_fee
        sp = target
        steps += 1
        if sp == s_next:
            if init:
                net = book.ticks[nxt][1]
                liq += -net if zero_for_one else net
                assert liq >= 0
                crossings += 1
            tick = nxt - 1 if zero_for_one else nxt
    return Walk(a_in, fee_total, steps, crossings)


def ghost_walk(book: Book, young_net: dict[int, int], young_active: int, limit: int) -> tuple[int, int]:
    """SPEC 8.3 "Young depth": the ghost book's depth from the book's price to sqrt-price `limit`, as (yhat, steps).
    Steps follow the pool's own bitmap exactly as `walk` does; each step's amount uses the young liquidity active over
    it with v4's amount formulas rounded **down** (SPEC 13, "Young depth"), and each initialized tick crossed applies
    `young_net` with v4's direction convention. `young_active` is the young liquidity active at the book's tick."""
    if limit == book.sqrt_price:
        return 0, 0
    zero_for_one = limit < book.sqrt_price
    sp, tick, young = book.sqrt_price, book.tick, young_active
    yhat = steps = 0
    while sp != limit:
        nxt, init = book.next_initialized(tick, zero_for_one)
        nxt = max(MIN_TICK, min(MAX_TICK, nxt))
        s_next = sqrt_at_tick(nxt)
        target = limit if (s_next < limit if zero_for_one else s_next > limit) else s_next
        # SPEC 13 "Young depth": down, per step, so Yhat never exceeds the young lots' exact depth
        yhat += amount0_delta(target, sp, young, False) if zero_for_one else amount1_delta(sp, target, young, False)
        sp = target
        steps += 1
        if sp == s_next:
            if init:
                net = young_net.get(nxt, 0)
                young += -net if zero_for_one else net
                assert young >= 0
            tick = nxt - 1 if zero_for_one else nxt
    return yhat, steps


def contribution_truth(liq: int, s_lower: int, s_upper: int, s_anchor: int, s_target: int) -> Fraction:
    """SPEC 4.4, real valued: the depth that liquidity `liq` on [s_lower, s_upper) supplies between the anchor
    and the target, as an exact rational. The closed form is floor of this (SPEC 13 "Contribution")."""
    if s_target > s_anchor:
        lo, hi = max(s_anchor, s_lower), min(s_target, s_upper)
        return Fraction(liq * (hi - lo), Q96) if hi > lo else Fraction(0)
    if s_target < s_anchor:
        lo, hi = max(s_target, s_lower), min(s_anchor, s_upper)
        return Fraction(liq * Q96 * (hi - lo), lo * hi) if hi > lo else Fraction(0)
    return Fraction(0)


def _self_check() -> None:
    """Fixed points any reader can check by hand."""
    assert sqrt_at_tick(0) == Q96
    assert tick_at_sqrt(Q96) == 0 and tick_at_sqrt(Q96 - 1) == -1
    assert tick_at_sqrt(MIN_SQRT) == MIN_TICK
    e_bid, e_ask = band_edges(Q96, 200)
    assert e_bid < Q96 < e_ask
    assert band_edges(MIN_SQRT, 200)[0] == MIN_SQRT and band_edges(MIN_SQRT + 1, 200)[0] == MIN_SQRT + 1
    assert band_edges(MAX_SQRT - 1, 200)[1] == MAX_SQRT - 1
    # SPEC 2.3: at plus or minus 2%, spacing 7 registers and spacing 6 does not.
    assert step_bound(200, 7) <= 32 < step_bound(200, 6)
    # A one-position book, walked down: D equals the amount0 delta rounded up.
    book = Book(Q96, 0, 10**18, 60, 3000, {-600: [10**18, 10**18], 600: [10**18, -(10**18)]})
    w = walk(book, e_bid)
    assert w.amount_in == amount0_delta(e_bid, Q96, 10**18, True) and w.crossings == 0
    print("depth_reference self-check ok:", w.amount_in, w.steps, step_bound(200, 7), step_bound(200, 60))


if __name__ == "__main__":
    _self_check()
