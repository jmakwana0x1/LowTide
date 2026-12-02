# Build Phases

Hookathon window: Monday 16 November to Thursday 3 December 2026. Internal cutoff: **Wednesday 2 December, 23:59 IST**. Thursday is buffer and submission only.

Each phase has one card. A phase is done when its gate passes and its commit lands, not when its code exists. Phases run in order on Lane A; other lanes start when their inputs exist, so several agents can work at once.

## Lanes

| Lane | Owns | Starts when |
|---|---|---|
| A, core | `src/` | P0 |
| B, harness | `test/invariant/`, `test/recon/`, `test/symbolic/`, `test/utils/` | P0 (fixture), then one phase behind A |
| C, reference | `reference/` and `test/diff/` | P1 |
| D, ship | `script/`, the dashboard, deployments | P5 exit |
| E, story | `README.md`, `private/PRESENTATION.md`, slides, video | P2 exit for drafts; P8 for the final |
| S1, stretch | Appendix A accelerator | P4 exit, separate branch |

Merge rule: `docs/SPEC.md` is the contract between lanes. A lane that needs the spec changed stops and amends it (SPEC 15) before writing code against the change.

## Protocol for every phase

1. `/phase N` loads this card and the spec sections it cites.
2. Plan mode: list the files to create or change and the property tests to write, by ID.
3. Write the property tests first, and watch them fail for the right reason.
4. Implement until they pass. Never weaken a test to make it pass.
5. `/verify` runs the gate. Fix until green.
6. Ask the `spec-guardian` subagent to review the diff against the spec. Resolve every finding.
7. Commit with the message given on the card. One phase, one commit, plus fix-ups.

A gate passes when `make gate` is green locally and every CI job is green on the phase commit. CI is the heavy runner: `make halmos`, deep invariants, `make diff` and `make mutate` run there, not on the 4 GB development machine. Locally, run only `make gate`, `make gas` and the tests in hand (`forge test --match-test <name>`), one suite at a time; after each push, follow the run with `gh run watch`, or `gh run view --log-failed` if it fails.

---

## P0: Scaffold (Fri 27 Nov, evening)

**Status:** done (92fcd06)

**Goal.** A compiling, permission-correct, registered-pool skeleton with CI green.
**Spec.** 2.3, 11, 12.
**Deliverables.**
- Repo from `Uniswap/v4-template` at a pinned commit; dependencies installed and pinned in `foundry.lock`: v4-core, v4-periphery, OpenZeppelin uniswap-hooks v1.1.1, solady, forge-std, halmos-cheatcodes, chimera.
- `foundry.toml`, `remappings.txt` and `Makefile` from this kit, each key confirmed with `forge config`.
- `src/LowtideHook.sol`: `BaseHook` subclass, `getHookPermissions` per SPEC 11, `createPool`, `beforeInitialize` binding, empty callback bodies returning neutral values.
- `src/types/LowtideTypes.sol`, `src/interfaces/ILowtide.sol` with events and errors from SPEC 12.
- `src/libraries/BandEdges.sol` with `stepBound` only, ported from KEEL, because `createPool` needs it (SPEC 2.3 step 3).
- `test/utils/LowtideFixture.sol`: PoolManager, PositionManager, tokens, hook deployed at a mined address.
- `.github/workflows/ci.yml` running.
**Properties.** S-01, S-02.
**Gate.** Locally `make gate`; every CI job green on the phase commit.
**Commit.** `p0: scaffold, permissions and pool binding`.

## P1: The meter (Sat 28 Nov, morning)

**Status:** done (d1525a4)

**Goal.** Exact band depth, proven equal to the pool and to an independent reference.
**Spec.** 4.
**Deliverables.**
- `src/libraries/BandMeter.sol`: KEEL `DepthLib.walk` and `contributionAt` ported, StateLibrary reads.
- `src/libraries/BandEdges.sol`: `_bandEdges` and the sqrt constants. `stepBound` was ported in P0, because `createPool` (SPEC 2.3 step 3) needs it; P1 proves it with M-03.
- `reference/depth_reference.py`, `reference/ffi_walk.py`, `reference/ffi_contribution.py` ported from KEEL.
- `test/diff/`, `test/symbolic/BandSymbolic.t.sol`, `test/utils/Books.sol`.
- A differential fuzz of `stepBound` against the Python reference over the whole registered domain (`bandBps` 50 to 1,000, spacing 1 to 32,767), and an M-03 run at spacing 7 and 2% with a tick initialized at every multiple of the spacing (P0 security review).
**Properties.** M-01 to M-06, S-04 for the meter and closed-form sites. M-01 runs U and F here, its K engine moved to P6; M-03 runs F and X here, its H engine moved to P6. The Halmos checks run on narrowed domains (32-bit or 16-bit price offsets, 16-bit liquidity), each paired with a full-domain fuzz or diff test; `test/symbolic/BandSymbolic.t.sol` states each domain. S-04's meter site ("Depth") is F only: a Halmos check over PoolManager state is out of scope.
**Gate.** Locally `make gate`; every CI job green on the phase commit, including `differential` (`make diff`) and `symbolic (halmos)` (`make halmos`, the Symbolic checks; `LedgerModel` lands in P6).
**Commit.** `p1: band meter, closed form, differential and symbolic proofs`.

## P2: The open and pricing (Sat 28 Nov, afternoon)

**Status:** done (85d7d6d)

**Goal.** One measurement per block at the first call of any kind, priced deterministically.
**Spec.** 3, 5.
**Deliverables.**
- `_openBlock` in `LowtideHook`, wired into `beforeAddLiquidity`, `beforeRemoveLiquidity`, `beforeSwap`.
- `src/libraries/RateCurve.sol` (rate only in this phase), `src/libraries/Withheld.sol`.
- Ring records and `youngUntil` plumbing (written, not yet consumed). The ring record reserves its fourth slot for `Yhat_bid` and `Yhat_ask` (SPEC 3 step 6), filled in P5.
- `test/gas/OpenGas.t.sol`: first call on a healthy pool, first call on a short pool, later swap in the same block.
- Unit test reproducing Appendix B.1 and B.5 exactly.
- `test/unit/Decline.t.sol`: `MeasurementDeclined` wired through `_openBlock` (SPEC 4.3). `exhausted` on a real book near `MIN_SQRT_PRICE`; `anchorMismatch` on a real pool whose stored active liquidity the test overwrites, since the PoolManager never builds such state itself.
**Properties.** M-07, M-08, R-01 to R-03, R-06, R-07, G-01 for these paths. R-03 and R-07 run U and I here; their C engine moved to P6 with `test/recon/`. R-04 and R-05 moved to P5, which owns lots and `W` accrual on removals; P2 ships the accrual and decay math in `Withheld.sol` and checks B.5 at library level. The block close and the carry-forward of `S` (SPEC 3 step 1) are P4's "Block close"; P2 stores `S = 0` at each open.
**Gate.** Locally `make gate && make gas`; every CI job green on the phase commit, including `symbolic (halmos)` (`make halmos`) and `gas snapshots` (`forge snapshot --check`, so the snapshots are committed).
**Commit.** `p2: block open, withheld depth and rate curve`.

## P3: Collection (Sun 29 Nov)

**Status:** done (226e1ee)

**Goal.** The surcharge is charged exactly, only on the short side, and custodied as ERC-6909 claims.
**Spec.** 6.
**Deliverables.**
- Exact-input fee through `BeforeSwapDelta`, exact-output fee through the `afterSwap` return delta, `poolManager.mint` settlement, `S` and `V` bookkeeping, dust waiver.
- `test/invariant/LowtideHandler.sol` first version: traders, clock, LPs without exits; revert classifier.
- Unit test reproducing Appendix B.2 exactly.
**Properties.** C-01 to C-05.
**Gate.** Locally `make gate && make gas`; every CI job green on the phase commit, including `deep invariants` and `gas snapshots`.
**Commit.** `p3: directional surcharge through return deltas`.

## P4: Distribution (Mon 30 Nov)

**Status:** done (82afbfe)

**Hand-off from the P3 session.** Read before planning.
- Design points to settle in plan mode:
  - **Claim ownership needs the PositionManager address.** `claim` checks `ownerOf` on the PositionManager (SPEC 7.4), so the hook needs that address, for example as a constructor immutable. That changes the constructor, the mined address and `LowtideFixture._deployHook`.
  - **Receipts are P5.** SPEC 7.3 says `settle` "updates the receipt", but receipts belong to P5 (SPEC 9). Keep that part out of P4 and note it on the card.
  - **Segment liquidity.** Take `L_after` from the PoolManager (`StateLibrary.getPositionLiquidity`), never from the callback's own arithmetic.
  - **Entries.** One entry is 3 slots: `{block, p_q}`, `w_bid`, `w_ask`. The open at `b` closes the stored open `q`.
  - **When `S` carries.** `S` carries forward when `D` is inexact or zero. When `w` floors to zero, `S` is dust (SPEC 7.5). Write the entry index into `q`'s ring record when one exists.
  - **Handler.** `LowtideHandler._observeOpen` sums `S` as closed plus last, assuming `S` restarts at zero each block. Carry breaks that; update it along with D-01.
- Working on the 4 GB WSL machine:
  - **One forge, halmos or python job at a time.** `FOUNDRY_THREADS=2 make gate` finishes where the default sometimes runs out of memory. Halmos, deep invariants, `make diff` and `make mutate` run on CI only.
  - **`block.number` under via-IR.** It is cached within one test function, so `vm.roll(block.number + 1)` twice lands on the same block. In tests read `vm.getBlockNumber()`; a handler action is its own call, so `block.number` is fine there.
  - **Stale invariant failures.** A failure persisted from a red run replays under `cache/invariant/failures/<Suite>/`. Delete that file, not the whole cache.
  - **Fixing an earlier phase mid-phase.** Commit the fix from the worktree at `cache/chore-wt` (gitignored, `lib/` symlinked). Then fast-forward `main` or cherry-pick it, setting aside the in-progress copies of any shared files first.
- **Halmos on CI** cannot close a check with several symbolic divisions over a symbolic denominator within 60 s. Keep each check to one division, or plan a fuzz twin and an engine move as with R-02.

**Goal.** Each block's surcharge reaches exactly the liquidity present at its open, pro rata to contribution, and can be claimed by the owner only.
**Spec.** 7.
**Deliverables.**
- Block close and `src/libraries/EntryLog.sol`; `src/libraries/PositionLedger.sol` with segments and paged `settle`; `claim` through a PoolManager unlock, burn and take, with `unlockCallback` guarded by `BaseHook`'s `onlyPoolManager` (v4-periphery `SafeCallback` cannot be inherited beside OpenZeppelin `BaseHook`: both declare `poolManager`). The hook takes the PositionManager address as a constructor immutable for the SPEC 7.4 owner check.
- `test/utils/ReferenceLedger.sol` oracle; `reference/lowtide_reference.py` and `test/diff/Ledger.diff.t.sol`.
- Handler gains `agedLP`, `jit`, `settler`; `afterInvariant` checks D-01, D-02, D-05. Once the block close carries `S` forward (SPEC 3 step 1), update `LowtideHandler._observeOpen`, whose closed-plus-last `S` sum assumes `S` restarts at zero each block (P3 spec-guardian).
- Unit test reproducing Appendix B.3 exactly.
**Properties.** D-01 to D-07, S-03, S-05.
**Gate.** Locally `make gate`; every CI job green on the phase commit, including `deep invariants` (`FOUNDRY_PROFILE=ci` on `test/invariant/**`) and `differential` (`make diff`).
**Commit.** `p4: entry list, paged settlement and claims`.

## P5: Exit pricing and receipts (Tue 1 Dec, morning)

**Status:** done (cd59292)

**Hand-off from the P4 session.** Read before planning.
- Spec questions to settle in plan mode, before any code:
  - **Forfeit against claimed earnings.** SPEC 8.2 subtracts a young amount's settled earnings from `owed`, but since P4 an owner can `claim` inside `k` blocks, so `owed` may already be zero. Decide whether the forfeit is capped at `owed` (the rest stays paid), whether `claim` withholds young lots' earnings until they age, or whether the refund delta takes the shortfall.
  - **Forfeits and segments.** P4's `PositionLedger.settle` deletes segments the cursor has passed. "Every segment with `fromBlock >= l.addBlock` is reduced by `x`" (SPEC 8.2) can therefore only touch live segments. That is consistent, since deleted segments cover only settled entries, which the `owed` subtraction handles, but test it.
  - **Receipts in `settle`.** SPEC 7.3 says `settle` updates the receipt, and D-06 says paging leaves the receipt unchanged. Both are deferred to this phase.
- Constraints already in place:
  - **Code size.** The hook is 22,108 bytes against EIP-170's 24,576, so about 2.5 KB remain. Start `ExitPricing` as a linked library, with its heavy functions `external`, as ADR-016 did for `BandMeter.walk` and `PositionLedger.settle`. Run `forge build --sizes` after each piece.
  - **Entry indexes.** Entries already write their index into the ring record (`entryIndex`) when the ring is active. `V` is in the ring record (P3). `W` accrual exists as `Withheld.accrue` but is not wired. R-04 and R-05 land here.
  - **Carried surcharge.** Carried surcharge goes to the next exact open (SPEC 3 step 1, 14.11). Forfeits add to `S_s(b)` the same way.
  - **Handler.** `LowtideHandler` tracks positions in `ReferenceLedger` with a liquidity history that ignores lots. Young-exit forfeits will change earnings, so the oracle must model them, or D-05 will fail.
- The P4 hand-off's working practice still applies: one heavy job at a time on the 4 GB machine; halmos, deep invariants, diff and mutation on CI; `vm.getBlockNumber()` in tests; delete stale persisted invariant failures; fix earlier phases from the `cache/chore-wt` worktree.

**P5a notes (lots, forfeits, withheld accrual, receipts).** Delivered in three green steps (5a, 5b, 5c); the card is marked done after 5c.
- SPEC 1.1.11 and 1.1.12 settled the hand-off questions: a claimed forfeit is taken from the withdrawn principal, receipts are gross, and a young part present at its removal block's open joins the forfeited depth `X`, so that block's entry divides by `D - X`.
- **Code size.** The hook is 24,554 bytes after 5a, 22 under EIP-170. P5b must first move `_openBlock` (and the ghost walk with it) into a linked library, as ADR-016's P5 update describes, and run `forge build --sizes` after each piece.
- Refunds join the same remove delta as the forfeit take, so they must be capped by what remains of the principal after it (PositionManager's `validateMinOut`).
- The settlement gas rows rose by about 60,000 with the receipt writes; the gas-auditor's findings from 5a are recorded in the 5a commit body.
- Carried from the 5a reviews into 5b planning:
  - **Forfeit scan cost.** `_forfeitOf` walks each young part's lifetime separately, so a removal drawing many lots costs about `parts * age` entry visits (about `k^2 / 2` at worst, past a block's gas). An O(k) walk needs SPEC 8.2 to sum one floor per entry over the young liquidity present (`floor(c(Y_q) * w)`), which stays solvent by floor superadditivity but changes the formula: decide it in plan mode, then publish a worst-case young-removal gas row at `k`.
  - **Conversion overflow.** `convertUp` converts the whole shortfall before capping, so an extreme amount at an extreme price can overflow `mulDiv`. Earnings bound it today; refunds reuse it, so cap the request by what the other currency can cover before converting (X-05).
  - **Matured lots.** SPEC 8.1 consumes matured but unexpired lots youngest first and reverses their ghost amounts; 5a's `_consumeLots` stops at the first aged lot, which is right only without the ghost book (X-07).
  - **Receipt net.** SPEC 9 calls `earned - forfeited` the net, but `forfeited` includes the unsettled part (never in `earned`) and converted amounts; settle the wording through SPEC 15.
- **P5b handler.** The card's `youngLP`, `spoofer`, `splitSpoofer` and `withdrawer` actors are `addPosition` (honest young liquidity alongside every spoof), `spoofer` (alone or split across up to three parts), and `removePosition`/`agedWithdrawer`; the ghosts are `ghost_spoofProfits` (X-02) and `ghost_jointShortfalls` (X-06).
- Settled in 5c (SPEC 1.1.18 and 1.1.20): `addedInShortfall` and `withdrawnInShortfall` use the rate in force, including a mixed removal's own young part.
- Settled in 5c (SPEC 1.1.18 to 1.1.21): `ReceiptGatedIncentives` voids on a positive `forfeited` delta, refuses a claim while the position holds young liquidity, settles the position itself, and SPEC 14.13 to 14.15 record the NFT and waiver cases. Originally carried: it should also void on a positive `forfeited` delta (a young LP can settle, then exit young and keep supplied depth), and SPEC 14 should state that a claimed forfeit is taken from whoever removes (an NFT buyer pays for the seller's claim) and that a forfeit above the principal is waived.

**Goal.** Young exits pay exactly the discount they created and forfeit what they earned; receipts record it all.
**Spec.** 8, 9, 10.
**Deliverables.**
- Receipt updates in `settle` (SPEC 7.3 says it updates the receipt; P4 left receipts to this phase).
- Lots, forfeits, refunds through `afterRemoveLiquidityReturnDelta`, `W` accrual for aged removals: `src/libraries/ExitPricing.sol` and the `PositionLedger` extension.
- Receipts in `PositionLedger` (settle, `previewReceipt`, `recordAdd`) and `ExitPricing`, `receiptOf`, `pendingReceipt`, `src/interfaces/IDepthReceipt.sol`. A separate `Receipts.sol` was not needed.
- `src/periphery/ReceiptGatedIncentives.sol`.
- Ghost book of young liquidity: `youngNet`, the young pointer moved at each open, the ghost walk alongside the meter, the FIFO expiry queue with `EXPIRY_PER_OPEN` and permissionless `expire(poolId, n)` (SPEC 8.1, 8.3).
- Joint share with `cup`, refund currency conversion (SPEC 8.3). Consider adding `waived0` and `waived1` to `ExitPriced` through a SPEC 12 amendment.
- Handler gains `youngLP`, `spoofer`, `splitSpoofer`, `withdrawer`; `ghost_spoofSaved`, `ghost_jointDiscount`.
- Unit tests reproducing Appendix B.4, B.6, B.7 and B.8 exactly, including `test_X01_refundCoversChargedDiscount` on the hook (the reference version is in `reference/test_spec_examples.py`); `test_X06_movedInLotsPayJoint` (many small lots one tick outside the band, a one-tick swap, then exits: total refund at least `J`); `test_X07_backlogOverstatesYhat`; `test_X07_pointerAtTickBoundary`.
- Gas rows: the open with and without young lots (ghost walk plus pointer crossings), a young removal at `k` = 128 and at a short stay, `expire`.
**Properties.** X-01 to X-07, E-01 to E-04, R-04 and R-05 (moved from P2: they need the lots and the aged-removal `W` accrual this card wires).
**Gate.** Locally `make gate`; every CI job green on the phase commit, including `deep invariants`, `differential` and `symbolic (halmos)`.
**Commit.** `p5: counterfactual exit pricing, receipts and gated incentives`.

## P6: Hardening (Tue 1 Dec, afternoon; parallel with P7)

**Status:** done (a8f8a22)

**Plan.** Four green steps: 6a static triage and the whole-codebase security review (SPEC 1.1.22 fixes three mediums: adds consume `W`, R-08; the pointer counts words and crossings, X-07; receipts count young exits, E-04); 6b Chimera on Echidna and Medusa; 6c Halmos; 6d mutation.
**Progress.**
- 6a (2a4251c to 0859b4d): Slither gates CI; the security review's three mediums are fixed (SPEC 1.1.22), and the hole the review found in the first fix, a free add-and-remove erasing `W`, is closed by SPEC 1.1.23 (R-05). `ReceiptGatedIncentives` is non-reentrant (SPEC 1.1.24). Aderyn was retired upstream and is removed (ADR-017).
- 6b (4f4402f, 2d1609c): `test/recon` runs the Foundry handlers' actions and the same properties on Echidna, Medusa and Foundry (`make recon`); the handler uses only cheatcodes all three share. CI sizes `src/` only, since `CryticTester`'s initcode is above EIP-3860 by design.
- 6c (f63ed83): `LedgerModel` and the deferred Halmos checks run in CI under `make halmos-all`; statuses in PROPERTIES change only from CI results.
- CI runs every engine on every push (f3cb9ff). Mutation runs one runner per file with one via-IR mutant build at a time against the unit and fuzz suites (3e6709d): with every core, and then with two builds, runners ran out of memory.
**Non-goals, recorded.** Packing `OpenState` into 4 slots with `uint16` rates, and the ring-active bit in `OpenState.flags`: both change the `openOf` ABI or what `flags` means, which is not worth a spec change this late. M-01's `K` engine (`test/fork/MainnetBooks.t.sol`) is dropped and stays open: it needs an RPC secret in CI; the U, F and X engines carry M-01. The remaining gas items from the P2, P3 and P4 reviews are deferred: `src/` is frozen so the mutation score and the deployed bytecode cover the code we submit.
**Goal.** The same properties hold under every engine, the tests kill mutants, and a reviewer finds nothing new.
**Deliverables.**
- `test/recon/`: Chimera `Setup`, `BeforeAfter`, `Properties`, `TargetFunctions`, `CryticTester`, `CryticToFoundry`, reusing the Foundry handler logic; `echidna.yaml`; `medusa.json` from `medusa init`.
- `test/symbolic/LedgerModel.t.sol`: Halmos `invariant_` on the real ledger library with a symbolic entry feed. With it in place, switch the CI `halmos` job from `make halmos` to `make halmos-all`, which adds `make halmos-ledger`.
- Gas items deferred from the P2 gas review, each re-measured against `snapshots/open.json`:
  - cache the bitmap word across steps in `BandMeter.walk`, guarded by M-01, M-03, M-07 and M-08;
  - pack `_youngUntil` into the withheld `lastBlock` slot;
  - pack `OpenState` into 4 slots with `uint16` rates (`maxRatePips <= 50,000`), which changes the `openOf` ABI and needs a SPEC 3 step 6 line;
  - add a cold variant of the later-swap row, since the current one runs with the open slot warm.
- Gas items deferred from the P3 gas review: a ring-active bit in `OpenState.flags` so `_recordSwap` skips the ring read when no lot is young (about 2,000 gas per swap; changes what `flags` means, so it needs a SPEC 3 step 6 line, and the bit must stay out of `BlockRecord.flags`); a hook-only gas row for the surcharge, apart from the router and pool swap.
- Gas items deferred from the P4 gas review: hoist the two band-edge square roots out of the settlement loop (a `BandEdges` helper of factors that depend only on `bandBps`; P1 code); cache the live segment in `PositionLedger.settle`; pass the ledger id and record from `claim` into `_settle`; write `cursor` and `owed` as whole slots; write a new position's record as one struct; a two-segment settlement row.
- Deep invariant time: on 61d4dcd the CI job took about 50 minutes, of which `LowtideInvariants` was 3,010 s against 742 s (`MeterInvariants`) and 760 s (`OpenInvariants`), all at 1,000 runs of 500 calls. Profile its per-call invariants (`ghostMismatches` and the receipt and supply checks loop over every tracked position or tick) and, if they dominate, check them every N calls from the handler while keeping the end-of-run oracles exhaustive; never lower the run count to save time.
- Halmos engines of X-01 (`check_X01_refundNonNegative`) and X-06 (`check_X06_sharesSumAtLeastJ`), moved from P5b on the same policy: symbolic refund terms combine the unfloored ramp, `mulDiv` and the share's ceiling, the shape that exceeded the budget for R-02; the unit, fuzz and invariant engines of both properties land in P5b.
- Halmos engines of R-02 (`check_R02_rateMonotone`, `check_R02_rateBounded`) and R-06 (`check_R06_decayBounded`), moved from P2, and of C-02's exact-input rounding (`check_C02_feeExactInRoundsUp`), moved from P3: on CI they exceeded the 60 s budget even on narrowed domains and config corners. Land them with a stronger solver (for example bitwuzla through `--solver`) or a longer budget, then set PROPERTIES back to `proved`. The full-domain fuzz twins carry both properties meanwhile.
- `make mutate` at or above 85% killed, with `docs/MUTATION.md` triaging every survivor.
- `docs/STATIC_ANALYSIS.md` triaging Slither (Aderyn was retired upstream, ADR-017); remove `continue-on-error` from the CI `static` job.
- `v4-security-reviewer` subagent run against `docs/THREAT_MODEL.md`; every finding fixed or recorded.
- `test/fork/MainnetBooks.t.sol`: M-01's `K` engine, `testDiff_M01_meterEqualsPoolSwap` on real books from the KEEL corpus pool list when `MAINNET_RPC_URL` is set (TESTING 4.6). Moved here from P1, where only the U and F engines of M-01 run, so no locally skipping test lands on `main`.
- `check_M03_stepBoundCoversBand` in `test/symbolic/BandSymbolic.t.sol`: M-03's Halmos engine, run with `--solver-timeout-assertion 0` on a machine with at least 8 GB. Open since P1, where `getTickAtSqrtPrice` on a symbolic price exceeded the 60 s budget on a 4 GB machine; the lemma is fuzzed over the whole domain meanwhile (`testFuzz_M03_edgesWithinStepBound`).
**Properties.** G-02, M-01 (K), M-03 (H), R-03 (C), R-07 (C); every C, D, X, E invariant also green on Echidna and Medusa.
**Gate.** Locally `make gate`; every CI job green on the phase commit, with the `halmos` job on `make halmos-all`, including `echidna and medusa` (`make fuzz-all`) and `static analysis` without `continue-on-error`, which run on every push since 6a. Mutation testing is not part of the gate: G-02 is open and the score is not measured (`docs/MUTATION.md`). The deferred Halmos checks run in their own non-gating jobs.
**Commit.** `p6: multi-engine properties, mutation and static triage`.

## P7: Deployment, demo and backtest (Tue 1 Dec, afternoon to night; parallel with P6)

**Status:** done (a8f8a22)

**Goal.** Everything a judge needs to verify is on chain, scripted, and linked.
**Deliverables.**
- `script/Deploy.s.sol`: deploy the linked libraries `BandMeter` and `PositionLedger` (ADR-016) and link them into the hook's initcode first; mine flags with `HookMiner`, deploy through the CREATE2 deployer with salt and initcode, never `new Hook{salt}`; assert the deployed address equals the mined one; skip mined addresses starting `0x91`.
- `script/CreatePool.s.sol` and `script/Demo.s.sol`: the six demo steps of `private/PRESENTATION.md`, each printing its transaction hash; contracts verified on the explorer.
- `test/fork/UnichainSepolia.t.sol` green against the live deployment.
- Dashboard: one static page that draws the depth bar (the central visual) from live Unichain Sepolia state.
- `reference/backtest/`: corpus replay reporting, per pool, shortfall frequency at plus or minus 2%, surcharge collected under two routing bounds, and the share paid to block-open liquidity.
**Human steps.** Jay runs `make deploy-sepolia` and `make demo-sepolia`; Claude Code is denied `--broadcast`.
**Progress.** On branch `p7`: `script/Deploy.s.sol` (simulated against live Unichain Sepolia), `script/CreatePool.s.sol`, `script/Demo.s.sol` and `script/DemoSteps.sol`, rehearsed end to end on an anvil fork; `test/fork/UnichainSepolia.t.sol` asserts each demo step's claim on a fork; `dashboard/index.html` draws the depth bar from live state. `reference/backtest/run.py` reports shortfall frequency and the average toll when short on the 2% band from daily exact book readings of 23 mainnet pools (`reference/backtest/data/`). Two backtest questions are open, because the data cannot answer them: the toll collected under two routing bounds (one reading a day, and volume without direction), and the share paid to liquidity present at the open (positions are not recorded block by block).
**Gate.** Fork test green; every demo hash resolves on `sepolia.uniscan.xyz`; backtest table regenerates.
**Commit.** `p7: unichain sepolia deployment, scripted demo, dashboard and backtest`.

## P8: Presentation (Wed 2 Dec)

**Goal.** The README is an evidence ledger, the pitch is in Jay's voice, and an auditor finds no unsupported claim.
**Deliverables.**
- `reference/tools/make_report.py` and `make report`: `docs/summary.json` and every README report table.
- `README.md` filled from its skeleton: Claims Ledger and Evidence Index with commit-pinned permalinks, deployments, gas, tests per engine, prior art, limitations.
- `AGENTS.md`, `llms.txt` final; `docs/img/depth-bar.png` exported from the dashboard, with its prose description in the README.
- Slides (8) and the video: a 4:00 master and a 3:00 cut from the same recording, in Jay's own voice.
- `/judge` run: the `readme-auditor` subagent returns zero claim mismatches.
**Gate.** `/judge` clean, `make report` leaves no diff, tag `v1.0.0`.
**Commit.** `p8: evidence ledger, report and presentation`.

## S1: Accelerator (stretch, from P4 exit, separate branch)

**Goal.** O(1) settlement for unchanged positions, equal to the entry list.
**Spec.** Appendix A.
**Ship criterion.** D-05b on every CI invariant run, and a gas table that shows the win. Otherwise it stays on its branch and `docs/ACCELERATOR.md` explains why, with the failing run.
**Commit.** `s1: band-growth accelerator`.

## Thu 3 Dec: buffer and submission

Freeze `main` at `v1.0.0`. Submit the repository, the video, the slides and the deployment addresses. Fixes after the freeze go only to the README's known limitations.
