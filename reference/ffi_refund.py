"""vm.ffi entrypoint: one block's refund on one side, max(individual, share), by the reference (property X-01).

argv[1]: "volume,priced,yhat,c,cup,fees,forfeited,target,thresholdBps,maxRatePips"
stdout:  0x + abi.encode(uint256 refund)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ffi_walk import enc  # noqa: E402
from spec_examples import individual_refund_charged, joint_discount_charged, share_up  # noqa: E402


def main(arg: str) -> None:
    volume, priced, yhat, c, cup, fees, forfeited, target, s0, rmax = (int(v) for v in arg.split(","))
    if volume == 0:
        sys.stdout.write(enc(0))
        return
    individual = individual_refund_charged(volume, priced, c, fees, target, s0, rmax, forfeited)
    share = share_up(joint_discount_charged(volume, priced, yhat, fees, target, s0, rmax), cup, yhat)
    sys.stdout.write(enc(max(individual, share)))


if __name__ == "__main__":
    main(sys.argv[1])
