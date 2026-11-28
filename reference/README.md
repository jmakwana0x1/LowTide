# reference/

Independent implementations of the LOWTIDE mechanism in exact integer and rational arithmetic. They share no code with `src/`. Python 3.12, standard library only, always run with `python3 -I`.

| File | Purpose | Phase |
|---|---|---|
| `spec_examples.py` | Prints every number in SPEC Appendix B. Present now. | done |
| `prior_art_scan.py` | Scans the UHI directory export for each "what is new" claim. Present now. | done |
| `depth_reference.py` | Band depth by tick walk from the concentrated-liquidity specification, ported from KEEL `sim/depth_reference.py`. | P1 |
| `ffi_walk.py`, `ffi_contribution.py` | `vm.ffi` entrypoints: ABI-encoded book in, ABI-encoded depth or contribution out. | P1 |
| `ffi_band.py` | `vm.ffi` entrypoint: band edges (SPEC 1) and `stepBound` (SPEC 2.3) from `depth_reference.py`. | P1 |
| `lowtide_reference.py` | Entries, segments, earnings, forfeits, refunds and receipts, recomputed from an event log. | P4, P5 |
| `ffi_ledger.py` | `vm.ffi` entrypoint for the ledger reference. | P4 |
| `tools/make_report.py` | Builds `docs/summary.json` and the README report tables. | P8 |
| `tools/mutate_solidity.py` | Fallback mutator ported from KEEL. | P6 |
| `backtest/` | Corpus replay for the Impact section: shortfall frequency, surcharge under two routing bounds, share paid to block-open liquidity. | P7 |

Rules: no floating point anywhere a number is compared with Solidity; `fractions.Fraction` for exact rationals; every rounding mirrors SPEC 13 explicitly, with a comment naming the row.
