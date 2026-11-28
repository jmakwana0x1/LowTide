"""vm.ffi entrypoint: exact real-valued contributions (properties M-04, M-05, S-04).

Ported from KEEL `sim/ffi_contribution.py` (commit c9a5533). Ground truth is the real-valued quantity of SPEC 4.4
on Q96 sqrt prices, as an exact Fraction; the closed form in src/ must equal its floor (SPEC 13 "Contribution").

argv[1] = "s", argv[2] = "L,sqrtLower,sqrtUpper,sqrtAnchor,sqrtTarget"
    stdout: abi.encode(uint256 floor(T), bool T is an integer)
argv[1] = "g", argv[2] = a book in ffi_walk.py's format, then "|" and "L:lower:upper" per position, joined by ";"
    The M-04 gap check. Walks the book to its target, and sums each position's contribution on its tick range.
    stdout: abi.encode(uint256 D, uint256 sum floor(c), uint256 steps, uint256 n)
    where n counts positions with a nonzero real-valued contribution, even one that floors to zero (SPEC 4.4).
"""
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from depth_reference import contribution_truth, sqrt_at_tick, walk  # noqa: E402
from ffi_walk import enc, parse_book  # noqa: E402


def gap(arg: str) -> str:
    book_arg, _, pos_arg = arg.partition("|")
    book, target = parse_book(book_arg)
    w = walk(book, target)
    total = n = 0
    for item in (x for x in pos_arg.split(";") if x):
        liq, lower, upper = (int(v) for v in item.split(":"))
        t = contribution_truth(liq, sqrt_at_tick(lower), sqrt_at_tick(upper), book.sqrt_price, target)
        total += math.floor(t)  # SPEC 13 "Contribution": down, once
        n += t > 0
    return enc(w.amount_in, total, w.steps, n)


def main(mode: str, arg: str) -> None:
    if mode == "s":
        t = contribution_truth(*(int(x) for x in arg.split(",")))
        sys.stdout.write(enc(math.floor(t), t.denominator == 1))
    elif mode == "g":
        sys.stdout.write(gap(arg))
    else:
        raise SystemExit(f"unknown mode {mode}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
