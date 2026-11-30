"""vm.ffi entrypoint: a position's earnings or supplied depth from a pool's entries, by the independent reference
(properties D-05 and E-02).

argv[1] = "e" or "s", argv[2] = "bandBps|lower:upper|block:p:wBid:wAsk;...|block:liquidity;..."
    "e" stdout: abi.encode(uint256 earned0, uint256 earned1)
    "s" stdout: abi.encode(uint256 suppliedBid, uint256 suppliedAsk)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ffi_walk import enc  # noqa: E402
from lowtide_reference import earnings, supplied  # noqa: E402


def _tuples(field: str) -> list[tuple[int, ...]]:
    return [tuple(int(v) for v in item.split(":")) for item in field.split(";") if item]


def main(mode: str, arg: str) -> None:
    if mode not in ("e", "s"):
        raise SystemExit(f"unknown mode {mode}")
    band, ticks, entries, history = arg.split("|")
    lower, upper = (int(v) for v in ticks.split(":"))
    f = earnings if mode == "e" else supplied
    a, b = f(_tuples(entries), lower, upper, _tuples(history), int(band))
    sys.stdout.write(enc(a, b))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
