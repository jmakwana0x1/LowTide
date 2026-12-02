"""Independent ledger reference for LOWTIDE: what a position earns from a pool's entries (SPEC 7.1, 7.2).

Written from docs/SPEC.md, sharing no code with src/. Band edges and the real-valued contribution come from
depth_reference.py, itself independent of the Solidity. All arithmetic is exact: contributions are exact
rationals floored once (SPEC 13 "Contribution"), and each earning is floor(c * w / 2^96) (SPEC 13 "Earnings").

    entry_rate(S, D, X)                   SPEC 3 step 1: w = floor(S * 2^96 / (D - X))
    liquidity_at_open(history, q)         SPEC 7.2: the last change strictly before block q, else zero
    earnings(entries, lower, upper, history, band_bps)
                                          SPEC 7.1, summed over entries, per side
    supplied(entries, lower, upper, history, band_bps)
                                          SPEC 9: contributions summed over entries with w > 0, per side
    withheld_after_add(w_at_b, c)         SPEC 5.1: an add consumes withheld depth by its contribution, floored at 0
    consumed_by_add(w_at_b, c)            SPEC 5.1: u = min(W(b), c), the amount stored on the lot
    given_back_share(u, x, lot_liquidity) SPEC 5.1: floor(u * x / L), before decay, for a young part x of a lot
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from depth_reference import Q96, band_edges, contribution_truth, sqrt_at_tick  # noqa: E402


def entry_rate(surcharge: int, depth: int, forfeited: int = 0) -> int:
    """SPEC 3 step 1: the entry rate of a side over its depth less the forfeited depth of SPEC 8.2, rounded down
    (SPEC 13 "Entry rate w")."""
    return surcharge * Q96 // (depth - forfeited)


def liquidity_at_open(history: list[tuple[int, int]], q: int) -> int:
    """SPEC 7.2: the position's liquidity at the open of block q, the last change with block < q, else zero.
    `history` is (block, liquidity after the change), in block order; a later change in the same block wins."""
    liq = 0
    for block, value in history:
        if block < q:
            liq = value
    return liq


def earnings(entries: list[tuple[int, int, int, int]], lower: int, upper: int, history: list[tuple[int, int]],
             band_bps: int) -> tuple[int, int]:
    """SPEC 7.1: (earned0, earned1) from `entries` = (block, sqrtPriceX96, w_bid, w_ask)."""
    s_lower, s_upper = sqrt_at_tick(lower), sqrt_at_tick(upper)
    e0 = e1 = 0
    for block, p, w_bid, w_ask in entries:
        liq = liquidity_at_open(history, block)
        if liq == 0:
            continue
        e_bid, e_ask = band_edges(p, band_bps)
        c_bid = math.floor(contribution_truth(liq, s_lower, s_upper, p, e_bid))  # down, once
        c_ask = math.floor(contribution_truth(liq, s_lower, s_upper, p, e_ask))  # down, once
        e0 += c_bid * w_bid // Q96  # down (SPEC 13 "Earnings")
        e1 += c_ask * w_ask // Q96  # down (SPEC 13 "Earnings")
    return e0, e1


def supplied(entries: list[tuple[int, int, int, int]], lower: int, upper: int, history: list[tuple[int, int]],
             band_bps: int) -> tuple[int, int]:
    """SPEC 9: (suppliedBid, suppliedAsk), the position's contributions over the entries whose side's w is positive."""
    s_lower, s_upper = sqrt_at_tick(lower), sqrt_at_tick(upper)
    s_bid = s_ask = 0
    for block, p, w_bid, w_ask in entries:
        liq = liquidity_at_open(history, block)
        if liq == 0:
            continue
        e_bid, e_ask = band_edges(p, band_bps)
        if w_bid:
            s_bid += math.floor(contribution_truth(liq, s_lower, s_upper, p, e_bid))  # down, once
        if w_ask:
            s_ask += math.floor(contribution_truth(liq, s_lower, s_upper, p, e_ask))  # down, once
    return s_bid, s_ask


def withheld_after_add(w_at_b: int, contribution: int) -> int:
    """SPEC 5.1: withheld depth of one side after an add whose contribution on that side, at the add's block, is
    `contribution`; `w_at_b` is the decayed value at that block (SPEC 5.2). Depth that comes back is counted once,
    in D, so it leaves W; W never goes below zero (property R-08)."""
    return max(w_at_b - contribution, 0)


def consumed_by_add(w_at_b: int, contribution: int) -> int:
    """SPEC 5.1: the withheld depth an add consumes on one side, stored on its lot."""
    return min(w_at_b, contribution)


def given_back_share(consumed: int, drawn: int, lot_liquidity: int) -> int:
    """SPEC 5.1 and 13: a young part's share of what its lot consumed, rounded down, before decay."""
    return consumed * drawn // lot_liquidity


def _self_check() -> None:
    # Appendix B.3: surcharge 20 over depth 60,000 pays contributions 40,000 and 20,000 13 and 6, dust 1.
    w = entry_rate(20, 60_000)
    assert (40_000 * w // Q96, 20_000 * w // Q96) == (13, 6)
    assert liquidity_at_open([(5, 7), (9, 0)], 5) == 0
    assert liquidity_at_open([(5, 7), (9, 0)], 6) == 7
    assert liquidity_at_open([(5, 7), (9, 0)], 10) == 0
    # SPEC 5.1: a re-add of the withdrawn 30,000 clears W; a larger add floors it at zero; a smaller one leaves the rest.
    assert withheld_after_add(30_000, 30_000) == 0
    assert withheld_after_add(30_000, 50_000) == 0
    assert withheld_after_add(30_000, 10_000) == 20_000
    # SPEC 5.1: an add and a same-block young removal of the whole lot leave W where it was.
    u = consumed_by_add(30_000, 10_000)
    assert withheld_after_add(30_000, 10_000) + given_back_share(u, 7, 7) == 30_000
    assert given_back_share(10_000, 1, 3) == 3_333


if __name__ == "__main__":
    _self_check()
    print("lowtide_reference: self-check passed")
