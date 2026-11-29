"""vm.ffi entrypoint: a position's earnings from a pool's entries, by the independent reference (property D-05).

argv[1] = "e", argv[2] = "bandBps|lower:upper|block:p:wBid:wAsk;...|block:liquidity;..."
    stdout: abi.encode(uint256 earned0, uint256 earned1)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ffi_walk import enc  # noqa: E402
from lowtide_reference import earnings  # noqa: E402


def _tuples(field: str) -> list[tuple[int, ...]]:
    return [tuple(int(v) for v in item.split(":")) for item in field.split(";") if item]


def main(mode: str, arg: str) -> None:
    if mode != "e":
        raise SystemExit(f"unknown mode {mode}")
    band, ticks, entries, history = arg.split("|")
    lower, upper = (int(v) for v in ticks.split(":"))
    e0, e1 = earnings(_tuples(entries), lower, upper, _tuples(history), int(band))
    sys.stdout.write(enc(e0, e1))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
