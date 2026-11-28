"""vm.ffi entrypoint: a book in, the reference walk out (properties M-01, M-02).

Ported from KEEL `sim/ffi_walk.py` (commit c9a5533).

argv[1]: "sqrt,tick,L,spacing,fee,target" then ";tick:gross:net" per initialized tick
stdout:  0x + abi.encode(uint256 depth, uint256 fee, uint256 steps, uint256 crossings)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from depth_reference import Book, walk  # noqa: E402


def parse_book(arg: str) -> tuple[Book, int]:
    head, *ticks = arg.split(";")
    sqrt, tick, liq, spacing, fee, target = (int(v) for v in head.split(","))
    book = Book(sqrt_price=sqrt, tick=tick, liquidity=liq, tick_spacing=spacing, fee=fee,
                ticks={int(t): [int(g), int(n)] for t, g, n in (x.split(":") for x in ticks if x)})
    return book, target


def enc(*vals: int) -> str:
    return "0x" + "".join(format(int(v), "064x") for v in vals)


def main(arg: str) -> None:
    book, target = parse_book(arg)
    w = walk(book, target)
    sys.stdout.write(enc(w.amount_in, w.fee, w.steps, w.crossings))


if __name__ == "__main__":
    main(sys.argv[1])
