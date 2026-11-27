"""Scan the Atrium UHI Hook Directory export for LOWTIDE's prior art.

Usage:
    git clone https://github.com/AtriumAcademy/UHI-Hook-Data /tmp/uhi   # in its own empty directory
    python3 -I reference/prior_art_scan.py /tmp/uhi/hook_directory.md

Prints, for each claim in docs/PRIOR_ART.md "What is new", the entries whose text matches it, plus
every entry whose title collides with the project name. Rerun before recording the pitch and paste
any new hit into docs/PRIOR_ART.md with a one-line difference.
"""
from __future__ import annotations

import re
import sys

CLAIMS = {
    "name collision": r"^#\s+(lowtide|isobath|holdfast)\b",
    "depth measured inside a price band": (
        r"(depth|liquidity)[^.\n]{0,60}(within|inside|in)\s+(a\s+)?(\+/-|±|plus or minus)?\s*\d+(\.\d+)?\s*%"
        r"|executable depth|depth (meter|measurement|oracle)|measur\w+ (the )?depth"
    ),
    "payout by share of depth": r"(share|portion|contribution)[^.\n]{0,40}(of|to)\s+(the\s+)?(pool'?s\s+)?depth",
    "fee rises when liquidity is thin": r"(fee|surcharge|surge)[^.\n]{0,80}(\bthin\b|shallow|low liquidity|liquidity is low)",
    "counterfactual exit pricing": r"(counterfactual|discount (it|they) (created|caused)|refund[^.\n]{0,40}(discount|rate))",
    "LP receipt or reputation": r"(receipt|reputation|track record|attestation)[^.\n]{0,80}(\bLP\b|liquidity provider|position)",
    "pays LPs who stay": r"(LPs?|liquidity providers?) who (stay|stayed|remain)|tenure|loyal",
}


def title(entry: str) -> str:
    match = re.search(r"^#\s+(.+)$", entry, re.M)
    return match.group(1).strip() if match else entry[:40].strip()


def cohort(entry: str) -> str:
    match = re.search(r"Cohort:\s*(\S+)", entry)
    return match.group(1) if match else "?"


def main(path: str) -> None:
    entries = open(path, encoding="utf-8").read().split("\n---\n")
    print(f"{len(entries)} entries in {path}\n")
    for claim, pattern in CLAIMS.items():
        regex = re.compile(pattern, re.I | re.M)
        hits = [(title(e), cohort(e), regex.search(e).group(0)) for e in entries if regex.search(e)]
        print(f"== {claim}: {len(hits)} hit(s)")
        for name, coh, snippet in hits[:40]:
            print(f"   {name[:48]:48s} {coh:6s} | {snippet[:70]!r}")
        print()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
