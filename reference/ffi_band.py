"""vm.ffi entrypoint: band geometry from the spec (properties M-03, M-06).

argv[1] = "edges",     argv[2] = "p,bandBps"        stdout: abi.encode(uint256 eBid, uint256 eAsk)
argv[1] = "stepbound", argv[2] = "bandBps,spacing"  stdout: abi.encode(uint256 stepBound)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from depth_reference import band_edges, step_bound  # noqa: E402
from ffi_walk import enc  # noqa: E402


def main(mode: str, arg: str) -> None:
    a, b = (int(v) for v in arg.split(","))
    if mode == "edges":
        sys.stdout.write(enc(*band_edges(a, b)))
    elif mode == "stepbound":
        sys.stdout.write(enc(step_bound(a, b)))
    else:
        raise SystemExit(f"unknown mode {mode}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
