# Test Harness

The harness exists to make one sentence true: every claim in the README is a property in `docs/PROPERTIES.md`, and every property is checked by the engine best suited to it, with results anyone can reproduce with one command.

Toolchain, pinned in `Makefile` and CI: Foundry 1.8.x, Halmos 0.3.3, Echidna 2.3.3, Medusa 1.5.1, Python 3.12 (standard library only), Slither at the version CI installs (Aderyn was retired upstream, ADR-017). Phase 0 records the exact versions in `docs/summary.json`.

## 1. Layout

```
test/
  utils/
    LowtideFixture.sol       PoolManager, PositionManager, tokens, mined hook, registered pools
    Books.sol                Named books: balanced, thinAsk, thinBid, floodedBand, emptyBand
    Actors.sol               Address book and pranking helpers for the handler
    ReferenceLedger.sol      Test-only brute-force oracle: every entry, segment and lot, no shortcuts
  unit/                      One file per source file, test_<ID>_<behavior>
  fuzz/                      testFuzz_<ID>_<behavior>, bounded inputs
  invariant/
    LowtideHandler.sol       Actors and actions; ghost variables; revert classifier
    LowtideInvariants.t.sol  invariant_<ID>_<name>, afterInvariant, call summary
  recon/                     Chimera: Setup, BeforeAfter, Properties, TargetFunctions, CryticTester, CryticToFoundry
  symbolic/                  Halmos: check_<ID>_<name> on pure libraries; invariant_ on LedgerModel
  diff/                      testDiff_<ID>_<behavior>, vm.ffi to reference/, profile `diff` only
  fork/                      Unichain Sepolia and mainnet forks
  gas/                       vm.startSnapshotGas paths from ARCHITECTURE 5
```

## 2. Fixtures and books

`LowtideFixture` deploys the v4 PoolManager and PositionManager, two test tokens and the hook at a mined address with exactly the SPEC 11 flags, then registers pools through `createPool` only. Books are built by adding real positions through the PositionManager, so every test runs against real v4 state:

| Book | Shape | Used by |
|---|---|---|
| `balanced` | Both sides above target | Baseline, no surcharge |
| `thinAsk` | Ask depth at 60% of target | Ask surcharge, Appendix B numbers |
| `thinBid` | Bid depth at 60% of target | Bid surcharge |
| `floodedBand` | Every tick spacing in the band initialized with dust | M-03, G-01 |
| `emptyBand` | No liquidity in the band on one side | Carried surcharge, declined paths |

## 3. The invariant handler

One handler, used by Foundry invariants and, through Chimera, by Echidna and Medusa.

**Actors.** Each is a strategy, not just an address.

| Actor | Behavior |
|---|---|
| `agedLP` | Adds wide or narrow ranges, holds at least `k` blocks, then removes in pieces |
| `youngLP` | Adds and removes within `k` blocks |
| `jit` | Adds, swaps and removes in the same block |
| `spoofer` | Adds at the end of block N, swaps at the top of N + 1, removes |
| `splitSpoofer` | Same as `spoofer`, with the liquidity split across 1 to 8 lots and up to 3 owners (X-06) |
| `trader` | Exact input and exact output in both directions, sizes from dust to beyond the band |
| `withdrawer` | Removes aged liquidity while a side is short |
| `settler` | Settles random positions with random page sizes, and claims |
| `clock` | Advances 1 to 3 blocks (`max_block_delay = 3`), so block boundaries are fuzzed |

**Ghost variables.** `ghost_collected[currency]`, `ghost_claimed[currency]`, `ghost_refund[currency]`, `ghost_forfeit[currency]`, `ghost_spoofSaved[currency]` (the spoofer's own volume times the counterfactual rate difference, recomputed independently), `ghost_jointDiscount[block][side]` (`J` recomputed from a brute-force sum of the handler's young lots' contributions at each open), `ghost_rateAtOpen[block][side]`, and `ghost_hookReverts` (incremented when a swap reverts with a selector from `src/`).

**Rules.** Inputs use `bound`, never `vm.assume` on wide domains. `targetSelector` restricts fuzzing to handler entrypoints. A call-summary invariant proves every action ran. `afterInvariant` settles every position fully and checks D-01, D-02 and D-05 on the final state against `ReferenceLedger`.

## 4. Engines

### 4.1 Foundry unit and fuzz

```
forge test                                 # default profile: unit, fuzz, invariant (short)
FOUNDRY_PROFILE=ci forge test              # 10,000 fuzz runs, 1,000 invariant runs at depth 500
```

### 4.2 Foundry invariants

Configured in `foundry.toml` `[invariant]`: `runs`, `depth`, `fail_on_revert = false` (reverts are classified by the handler, C-05), `shrink_run_limit`, `show_metrics`, `check_interval = 1`, `max_block_delay = 3`, and `corpus_dir` for coverage-guided fuzzing. Extremes use optimization mode: `invariant_opt_maxFeeShare` returns `int256` to search for the largest fee relative to swap size, and `invariant_opt_maxDust` for the worst rounding loss.

### 4.3 Chimera on Echidna and Medusa

`test/recon/Properties.sol` restates the I-engine invariants as Chimera properties with the same IDs (`property_D01_conservation`). One property file, three engines. The targets wrap the Foundry handlers (`LowtideHandler`, `OpenHandler`), which use only cheatcodes all three engines share: swap amounts come from the swap's returned `BalanceDelta`, exit refunds and forfeits from the receipt, and block numbers from `BlockClock`. The hook's linked libraries are deployed at fixed addresses (`echidna.yaml`, `medusa.json`). `make test` skips `test/recon`; the `echidna and medusa` job runs `make recon` first.

```
echidna . --contract CryticTester --config echidna.yaml
medusa fuzz                                 # medusa.json generated by `medusa init`, see section 6
make recon                                  # the same properties as Foundry invariants (CryticToFoundry)
```

### 4.4 Halmos

CI gates on `make halmos-all`: `BandSymbolic` and `RateSymbolic`, ten checks that close in about two minutes. The checks deferred from P1 to P5 (`DeferredSymbolic`) and `LedgerModel` time out, exceed 30 minutes or run a runner out of memory without a counterexample, so they run by hand (`.github/workflows/symbolic-deferred.yml`, `make halmos-deferred CHECK=...`, `make halmos-ledger`); `docs/PROPERTIES.md` records each result with the fuzz or invariant test that carries the property.

Halmos runs on the pure libraries (`BandEdges`, `RateCurve`, `Withheld`, `BandMeter.contributionAt`, `ExitPricing` arithmetic) and on `LedgerModel`, a test-only contract that drives the real `PositionLedger` with a symbolic entry feed. It is never pointed at the PoolManager.

```
halmos --match-contract Symbolic --function check_ --loop 4 --solver-timeout-assertion 60000
halmos --match-contract LedgerModel --function invariant_ --invariant-depth 2
```

Symbolic inputs use `svm.createUint256` from halmos-cheatcodes, restricted to valid domains with `vm.assume` (valid ticks, nonzero liquidity, `sqrtPrice` within `TickMath` bounds). Per-test options go in `/// @custom:halmos` comments.

### 4.5 Differential

`reference/` holds independent implementations in exact integer and rational arithmetic, sharing no code with `src/`. The meter reference is KEEL's `depth_reference.py`, ported. The ledger reference recomputes every earning, forfeit, refund and receipt from the event log.

```
FOUNDRY_PROFILE=diff forge test --match-path 'test/diff/**'
```

`ffi` is enabled only in the `diff` profile, because Foundry's mutation testing rejects projects with `ffi = true`, and so that no default test can shell out.

### 4.6 Fork

`test/fork/UnichainSepolia.t.sol` deploys the hook against the live PoolManager (`vm.createSelectFork("https://sepolia.unichain.org")`) and checks permission bits, router compatibility and the demo sequence. `test/fork/MainnetBooks.t.sol` runs M-01 on real books from the KEEL corpus pool list when `MAINNET_RPC_URL` is set.

### 4.7 Gas

Every path in ARCHITECTURE 5 is a test in `test/gas/` using `vm.startSnapshotGas(group, name)` and `vm.stopSnapshotGas()`, written to `snapshots/`. The first swap of a block and a later swap in the same block are separate snapshots, for both a healthy and a short pool. CI runs `forge snapshot --check`.

### 4.8 Mutation

```
make mutate SRC_MUTATE=src/libraries/Withheld.sol MUTATION_REPORT=reports/mutation-Withheld.json   # one file
```

Mutation has its own workflow (`.github/workflows/mutation.yml`), which runs only when `src/`, `test/unit/`, `test/fuzz/` or `test/utils/` change. It runs one job per file in `src/libraries/` and `src/LowtideHook.sol`, one via-IR mutant build at a time (two at a time ran a runner out of memory), each mutant against the unit and fuzz suites. Target: at least 85% of mutants killed across `src/`. Every survivor is listed in `docs/MUTATION.md` with one of: killed by a new test, equivalent mutant (with the reason), or accepted gap (with the reason). If the native tool misbehaves, `reference/tools/mutate_solidity.py` (ported from KEEL) is the fallback.

### 4.9 Static analysis and coverage

```
slither . --config-file slither.config.json
forge coverage --report lcov --report summary
```

Findings are triaged in `docs/STATIC_ANALYSIS.md`: fixed, false positive (with the reason), or accepted. Coverage is reported, not targeted; the mutation score is the strength measure.

## 5. Conventions

1. A test name carries its property ID: `test_`, `testFuzz_`, `testDiff_`, `invariant_`, `check_` (Halmos), `property_` (Chimera), then `<ID>_<behavior>`. Differential tests start with `test` because forge runs only names that start with `test` or `invariant`.
2. Every test has NatSpec: `/// @notice Property D-01: <the property sentence from PROPERTIES.md>`.
3. A failing property is never weakened to pass. Either the code is wrong, or the spec is, and a spec change goes through SPEC 15.
4. No sleeps, no wall-clock time, no network outside `fork/` and `diff/`.
5. Seeds that found bugs are kept as named regression tests in `test/unit/Regressions.t.sol`.

## 6. Configuration files

- `foundry.toml`: profiles `default`, `ci`, `diff`, plus `[fuzz]`, `[invariant]`, `[mutation]`.
- `echidna.yaml`: assertion mode, corpus in `cache/echidna`, sequence length 100, test limit set by CI.
- `medusa.json`: generate with `medusa init`, then set `fuzzing.targetContracts = ["CryticTester"]`, `fuzzing.corpusDirectory = "cache/medusa"`, assertion testing on, property testing on with prefix `property_`, and compilation through crytic-compile with `--foundry-compile-all`.
- `slither.config.json`: filter `lib/` and `test/`.

## 7. Reports

`make report` runs the suites that are fast enough locally, parses their output and writes:

- `docs/summary.json`: chain id, hook address, permission bitmap, test counts per engine, Halmos checks proved, invariant runs and depth, mutation score, coverage, gas per path, toolchain versions, commit hash;
- the README tables between `<!-- report:begin <name> -->` and `<!-- report:end <name> -->` markers.

No number in the README is typed by hand.
