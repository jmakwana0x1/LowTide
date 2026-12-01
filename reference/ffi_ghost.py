"""vm.ffi entrypoint: a book and its young lots in, the reference ghost walk out (property X-07).

argv[1]: "active" then ";tick:net" per tick with young liquidityNet
argv[2]: the pool book, as reference/ffi_walk.py reads it ("sqrt,tick,L,spacing,fee,target;tick:gross:net...")
stdout:  0x + abi.encode(uint256 yhat, uint256 steps)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from depth_reference import ghost_walk  # noqa: E402
from ffi_walk import enc, parse_book  # noqa: E402


def main(young: str, book_arg: str) -> None:
    head, *nets = young.split(";")
    young_net: dict[int, int] = {}
    for item in nets:
        if item:
            t, n = item.split(":")
            young_net[int(t)] = young_net.get(int(t), 0) + int(n)
    book, target = parse_book(book_arg)
    yhat, steps = ghost_walk(book, young_net, int(head), target)
    sys.stdout.write(enc(yhat, steps))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
