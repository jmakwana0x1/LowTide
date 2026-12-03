# Property Catalogue

Every rule in `docs/SPEC.md` is a numbered property here. Every property has at least one engine and one named test. Tests carry the ID in their name (`invariant_D01_conservation`, `check_R02_rateMonotone`) and in their NatSpec, so `grep D01` finds the rule, the test and the README claim.

**Engines.** `H` Halmos symbolic, `U` Foundry unit, `F` Foundry fuzz, `I` Foundry handler invariant, `C` Chimera suite on Echidna and Medusa, `X` differential against `reference/` via `vm.ffi`, `K` fork test, `G` gas snapshot, `M` mutation run.

**Status** column is filled by `make report` from test results: `proved` (H), `fuzzed` (I, C, F, X), `unit`, `open`.

## M: the meter (SPEC 4)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| M-01 | `D_s(b)` equals the pre-fee input the PoolManager charges to swap from `p_b` to `e_s(b)`, at zero tolerance. | U, F, K | `testDiff_M01_meterEqualsPoolSwap_ask`, `testDiff_M01_meterEqualsPoolSwap_bid`, `test_M01_allTiersWithGap`, `test_M01_emptyBandAtDomainEdge`, `test_M01_differentialCoverage` | 1 (U, F). The K engine (`test/fork/MainnetBooks.t.sol`) is open: dropped from P6, since it needs an RPC secret in CI. |
| M-02 | `D_s(b)` equals the Python reference on fuzzed books. | X | `testDiff_M02_meterEqualsReference` | 1 |
| M-03 | For every config `createPool` accepts, every walk completes within `stepBound <= MAX_WALK_STEPS`; `capped` never fires, even with every tick in the band initialized. | H, F | `check_M03_stepBoundCoversBand`, `testFuzz_M03_floodedBandNeverCaps`, `testFuzz_M03_edgesWithinStepBound` | 1 (F), 6 (H). The H engine is open until P6, so the status stays `fuzzed`, not `proved`. Halmos result (P6, run 46878954291): `check_M03_stepBoundCoversBand` did not close within its 30-minute job; no counterexample. The H engine stays open; the fuzz twins carry M-03. |
| M-04 | The sum of all positions' contributions never exceeds `D_s(b)`, and, for a walk of at least one step, `D_s(b)` minus that sum is less than the walk's step count plus the number of positions with liquidity in the band, counting those whose contribution rounds down to zero (SPEC 4.4). | F, I, X | `invariant_M04_contributionsNeverExceedDepth`, `test_M04_gapBelowStepsPlusPositions` (reference) | 1 |
| M-05 | `contributionAt` is monotone in liquidity and in range, zero outside the band, and splitting a range changes the total by at most one unit. | H | `check_M05_contributionMonotone`, `check_M05_contributionSplit` | 1 |
| M-06 | `e_bid < p < e_ask` for `p` in `[MIN_SQRT_PRICE + 2, MAX_SQRT_PRICE - 2]`, with both edges in `[MIN_SQRT_PRICE + 1, MAX_SQRT_PRICE - 1]`; outside that domain the side's edge equals `p` (empty band, SPEC 1); and one function supplies the edges to the meter, the closed form and the reference. | H, U | `check_M06_edgesBracketPrice_low`, `_mid`, `_high`, `test_M06_edgeDomainBoundaries` | 1 |
| M-07 | An early-stop walk that stops implies rate zero, and the full walk on the same book also gives rate zero. | F, I | `testFuzz_M07_earlyStopNeverChangesRate`, `invariant_M07_earlyStopNeverChangesRate`, `test_M07_ringActiveWalksFull`, `test_M07_withheldEarlyStopTarget` | 2 |
| M-08 | A walk that reports `anchorMismatch`, `exhausted` or `capped` prices its side at zero for the block, stores that side's `D` and `P` as zero with neither flag, and emits `MeasurementDeclined` with that reason; no rate or stored depth is ever derived from a partial walk (SPEC 4.3). | U, F | `test_M08_anchorMismatchDeclines`, `test_M08_exhaustedDeclines`, `testFuzz_M08_declinedSideNeverCharges` | 2 |

## R: pricing (SPEC 5)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| R-01 | The rate is zero whenever `P >= T * (1 - s0)`; below that it is `floor(maxRatePips * num / den)`, so it is nonzero exactly when `maxRatePips * num >= den`, with `den = T * (10_000 - s0)` and `num = den - P * 10_000` (SPEC 5.3, 13). | H, U, F | `check_R01_zeroAtOrAboveThreshold`, `testFuzz_R01_zeroAtOrAboveThreshold`, `test_R01_appendixB1Rates`, `test_R01_shortSidePricedFromMeasuredDepth`, `test_R01_openedEventFields` | 2 |
| R-02 | The rate is non-increasing in `P`, equals `maxRatePips` at `P = 0`, and never exceeds it. | H, F | `check_R02_rateMonotone`, `check_R02_rateBounded`, `testFuzz_R02_rateMonotoneBounded` | 2 (F), 6 (H). The H engine (`check_R02_rateMonotone`, `check_R02_rateBounded`) is open until P6: it exceeded the CI solver budget, so the status stays `fuzzed`. Halmos result (P6, run 46878954291): both checks timed out at 600 s per query; no counterexample. The H engine stays open; `testFuzz_R02_rateMonotoneBounded` carries R-02. |
| R-03 | Every swap in a block sees the rate stored at that block's open, raised only by young exits earlier in the block to `rate(P - X)`; the rate a swap pays never falls within a block (SPEC 5.3). | I, U, C | `invariant_R03_rateFixedPerBlock`, `invariant_R03_rateNeverFallsInBlock`, `test_R03_laterSwapSeesStoredRate`, `test_R03_youngExitRaisesRate`, `property_R03_rateNeverFallsInBlock`, `property_R03_rateFixedPerBlock` | 2 (I, U), 6 (C) |
| R-04 | An aged withdrawal at an unmoved price changes priced depth at the next open, before decay, by less than the M-04 gap `g` (the walk's steps plus the positions in the band at the open), so the rate there lies within `[rate(P + g), rate(P - g)]`: at most 1 pip above this open's rate whenever `T * (10,000 - s0) >= maxRatePips * g * 10,000`, the 1-pip case being rounding down at an emptied band (SPEC 5.1, 14.19). | U, I, C | `test_R04_agedWithdrawalNeutral`, `test_R04_emptiedBandMovesOnePip`, `invariant_R04_withdrawalNeverRaisesRate`, `test_R04_medusaCounterexample` (Medusa's counterexample to the exact-equality form, CI run 46917207242) | 5 |
| R-05 | A young withdrawal returns priced depth to its level before that liquidity arrived: it adds to `W` exactly what its own add consumed, pro rata to the liquidity drawn and decayed from the add block, rounded down, and nothing more; adding and removing liquidity in one block leaves `W` unchanged (SPEC 5.1). | U, I | `test_R05_youngWithdrawalNeutral`, `test_R05_flashAddKeepsWithheld`, `test_R05_youngExitGivesBackConsumed` | 5, 6 |
| R-06 | Decay is monotone non-increasing in elapsed blocks, halves after `H` blocks within `1 + W0 / 10^17` units, never exceeds its input, and composes: decaying over `d1` then `d2` equals decaying over `d1 + d2` within `2 + W0 / 10^17` units (SPEC 5.2). | F, H | `testFuzz_R06_decayMonotone`, `testFuzz_R06_decayHalvesAfterH`, `testFuzz_R06_decayComposes`, `check_R06_decayBounded`, `test_R06_appendixB5Withheld` | 2 (F), 6 (H). The H engine (`check_R06_decayBounded`) is open until P6: `expWad` on a symbolic exponent exceeded the CI solver budget, so the status stays `fuzzed`. Halmos result (P6, run 46878954291): `check_R06_decayBounded` timed out at 1,043 s; no counterexample. The H engine stays open; the fuzz twins carry R-06. |
| R-07 | Liquidity added or removed after a block's open never changes that block's depth or rate. | I, U, C | `invariant_R07_openIsFirstCall`, `test_R07_openRunsOnFirstCallOfAnyKind`, `test_R07_laterAddDoesNotRemeasure`, `property_R07_openIsFirstCall` | 2 (I, U), 6 (C) |
| R-08 | An add consumes withheld depth `W` on both sides by its own contribution at the add's block, floored at zero, so removing aged liquidity and re-adding it, from any position, never leaves priced depth `D + W` counting the same depth twice (SPEC 5.1). | U | `test_R08_readdConsumesWithheld`, `test_R08_cycleNeverInflatesPriced` | 6 |

## C: collection (SPEC 6)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| C-01 | A `zeroForOne` swap pays a surcharge only if `r_bid > 0`, and a `oneForZero` swap only if `r_ask > 0`; a swap on a side with a positive rate always pays one unless its fee is waived under C-04 or, for exact output, its net input is zero (SPEC 6.4). | I, U, C | `invariant_C01_onlyShortSidePays`, `test_C01_healthySideNeverCharged`, `test_C01_bidSideCharged` | 3 |
| C-02 | An exact-input swapper pays exactly `A` and the pool receives `A - fee`; an exact-output swapper receives exactly `amountSpecified` and pays `N + fee`. | U, F, H | `testFuzz_C02_exactInAmounts`, `testFuzz_C02_exactOutAmounts`, `testFuzz_C02_bidExactInAmounts`, `test_C02_appendixB2ExactIn`, `test_C02_appendixB2ExactOut`, `check_C02_feeExactOutRoundsUp` | 3; the exact-input Halmos check (`check_C02_feeExactInRoundsUp`) is open until P6, after exceeding the CI solver budget. Halmos result (P6, run 46878954291): `check_C02_feeExactOutRoundsUp` passes in the gating job; `check_C02_feeExactInRoundsUp` timed out at 600 s, no counterexample, so exact input stays fuzzed. |
| C-03 | The hook's ERC-6909 balance rises by exactly the fee on each surcharged swap and by exactly the refund on each young exit; `S_s` and, while the ring is active, the ring record's `F_s` gain exactly each fee, and while the ring is active the ring record's `V_s` gains exactly each swap's net input `N`, surcharged or not (SPEC 6.3). | U, I | `invariant_C03_custodyMatchesLedger`, `test_C03_surchargedEventFields`, `test_C03_transientFeeClearedBetweenSwaps`, `test_C03_ringVolumeRecordsNetInput` | 3 |
| C-04 | When the fee would consume the whole input it is waived, and the swap succeeds. | F, U, H | `testFuzz_C04_dustWaived`, `test_C04_appendixB2Dust`, `check_C04_feeExactInBelowInput` | 3 |
| C-05 | Any swap the bare pool would accept succeeds through the hook, except an exact-input swap stopped by its price limit on a positive-rate side, which owes the fee on its full input `A` and cannot settle it (SPEC 6.1, 14.10); the handler fails the run on any revert originating in the hook. | I, C | `invariant_C05_noHookReverts`, `test_C05_swapToPriceOnShortSideOwesFullFee` | 3 |

## D: distribution (SPEC 7)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| D-01 | Per currency, `collected = claimed + owed + pending + open + dust`, with `0 <= dust <= sum over closed (block, side) pairs e with S > 0, exact D and nonzero D - X of (n_e + ceil(D_e / 2^96) + ceil(S_e * (k_e + n_e) / D_e) - 1)`, where `D_e = D - X` is the entry denominator net of forfeited depth, `n_e` is the positions with liquidity in the band and `k_e` the walk's steps (SPEC 7.5); a young exit's share of its removal block is redistributed, never stranded (SPEC 8.2). | I, C, H (ledger model), X | `invariant_D01_conservation` (per call, without `pending`), the identity with `pending` and the dust bound in `LowtideInvariants.afterInvariant`, `invariant_D01_ledgerNeverOverpays` and `invariant_D01_ledgerDustBounded` (Halmos `LedgerModel`, P6), `test_D01_dustBelowBound`, `test_D01_dustBoundAboveRateScale` (reference), `test_D01_youngExitShareRedistributed` | 4 Halmos result (P6, run 46878954291): `LedgerModel` (`invariant_D01_ledgerNeverOverpays`, `invariant_D01_ledgerDustBounded`) timed out at a 300 s query budget; no counterexample. It runs outside the gate; `invariant_D01_conservation` and the end-of-run oracle carry D-01. |
| D-02 | The hook's ERC-6909 balance per currency is at least `owed + pending + open`. | I, C | `invariant_D02_solvency` (per call, without `pending`), the full check with `pending` in `LowtideInvariants.afterInvariant` | 4 |
| D-03 | A position with zero liquidity at the open of block `q` earns nothing from `q`; same-block JIT earns zero. | I, C, U | `invariant_D03_presentAtOpen`, `test_D03_jitEarnsNothing` | 4 |
| D-04 | Two positions present at an open earn in the ratio of their contributions, within one unit. | F, U | `testFuzz_D04_proRata`, `test_D04_appendixB3Distribution` | 4 |
| D-05 | Every position's settled earnings equal the brute-force reference over entries and segments. | I, X, U | `invariant_D05_matchesOracle` (Solidity oracle; shares `contributionAt` with `src/`), `testDiff_D05_matchesReference` (Python reference, independent of `src/`), `test_D05_closeAppendsEntryAndSettles` | 4 |
| D-05b | Stretch: accelerator credit equals entry-list credit within the number of entries processed, and never exceeds the real-valued credit. | I, X | `invariant_D05b_acceleratorEqualsEntryList` | S1 |
| D-06 | Any sequence of page sizes yields the same earnings and receipt as one full settlement. | F | `testFuzz_D06_pagingInvariant`, `test_D06_pagingAcrossSegments` | 4 |
| D-07 | Adds and removals succeed with any number of unsettled entries. | I, U | `invariant_D07_changesNeverWait`, `test_D07_changesNeverWaitForSettlement` | 4 |

## X: exit pricing (SPEC 8)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| X-01 | A young exit's refund owed equals the reference sum over the ring records of `max(individual, share)` on the removal's young amount present at each block's open, priced as one amount per block (SPEC 8.3), is never negative and never below the counterfactual fee on the block's volume less the fees actually charged (`F`, exact however often young exits raised the rate), with the individual term's counterfactual net of the block's forfeited depth `X`, so a later exiter is never credited with an earlier exit's raise, and is taken in the side's currency first, then converted at each block's open price, within the withdrawal in both currencies. | U, F, X, H | `test_X01_spoofRefundB4`, `test_X01_coalitionSharesB6`, `test_X01_refundCoversChargedDiscount` (B.8), `testFuzz_X01_noVolumeNoRefund`, `test_X01_refundMatchesSpec` (hook, SPEC 8.3 over ring records), `testDiff_X01_refundTermMatchesReference` (Python reference), `check_X01_refundNonNegative` (Halmos, P6) | 5 Halmos result (P6, run 46878954291): `check_X01_refundNonNegative` did not close within its 30-minute job; no counterexample. The H engine stays open; the unit, fuzz and differential tests carry X-01. |
| X-02 | For any sequence, a spoofer's surcharge saved, the discount on its own executed volume, never exceeds its refund plus forfeit plus rounding up to one base unit (1 wei of the token) per swap and per block for each young amount removed (SPEC 8.4), including a spoofer whose liquidity is split across any number of lots and owners alongside honest young liquidity. | I, C | `invariant_X02_spoofNeverProfits`, `test_X02_removeBeforeSwapNeverProfits`, `test_X02_splitExitAroundSwapNeverProfits` | 5 |
| X-03 | Removing liquidity older than `k` blocks never pays a refund or a forfeit. | I, C | `invariant_X03_agedExitsFree` | 5 |
| X-04 | A forfeit equals exactly what the removal's young amount earned, priced as one amount per entry (at most what the position earned, never less than the per-lot sum); `owed` never goes negative, and the part of a forfeit already claimed is taken from the withdrawn principal (never the LP fees, so a PositionManager removal never reverts), in its own currency first, converted at `p_b`, the rest waived (SPEC 8.2); lots match youngest first however a removal is split. | F, I | `testFuzz_X04_forfeitExact`, `invariant_X04_owedNonNegative`, `test_X04_claimedForfeitTakenFromWithdrawal` | 5 |
| X-05 | Each part of a refund taken in a currency never exceeds the removal's withdrawn principal in that currency, net of other parts taken there, and the claimed-forfeit take draws only on what the refund leaves; the uncollectable remainder is waived, a conversion never overflows, and a refund never makes a removal revert; a removal's exit pricing costs one evaluation per ring record however many lots it draws. | F, I | `test_X05_refundCurrencyB7`, `testFuzz_X05_conversionNeverReverts`, `invariant_D07_changesNeverWait` (removals with refunds through PositionManager) | 5 |
| X-06 | While the expiry queue is current, for every block `q` and side `s`, the joint shares of all young lots present at `q`'s open sum to at least `J_s(q)`, however the liquidity is split across lots and owners and wherever it was added; each lot's refund for a block is at least its share. Checked on split spoofs as: the parts' refunds sum to at least `J * (cup - 1) / Yhat` of the whole spoof, less one base unit per part (each share is a ceiling of a quotient whose `cup` sum is at least `cup` of the whole less one). | H, I, C, U | `invariant_X06_splitNeverBeatsJoint`, `test_X01_coalitionSharesB6`, `check_X06_sharesSumAtLeastJ` (Halmos, P6), `test_X06_movedInLotsPayJoint` | 5 Halmos result (P6, run 46878954291): `check_X06_sharesSumAtLeastJ` ran the runner out of memory; no counterexample. The H engine stays open; `invariant_X06_splitNeverBeatsJoint` carries X-06. |
| X-07 | `Yhat_s(q)` equals the reference ghost walk (v4 amounts rounded down per step) over the unexpired lots exactly, and lies in `[exact - steps, exact]`, where `exact` is the young lots' exact band depth at `q` and `steps` the walk's step count; with a lagging queue it is at least its current-queue value; one open expires at most `EXPIRY_PER_OPEN` lots; a crossing at an exact tick price follows v4's tick convention; one open moves the pointer across at most `POINTER_WORDS_PER_OPEN` distinct bitmap words and `POINTER_CROSSINGS_PER_OPEN` initialized ticks, several initialized ticks in one word cost one word, a lagging pointer makes the open store `Yhat = D` on both sides, and with an empty young book the pointer moves to the open's tick at no cost. | I, X, U | `invariant_X07_ghostMatchesLots`, `testDiff_X07_yhatMatchesReference`, `test_X07_ghostTracksLots`, `test_X07_yhatWithinWalkSteps`, `test_X07_backlogOverstatesYhat`, `test_X07_backlogYhatAtLeastCurrent`, `test_X07_pointerAtTickBoundary`, `test_X07_hugeMoveCapsPointer`, `test_X07_hugeMoveEmptyBookJumps`, `test_X07_denseWordDoesNotLag`, `test_X07_crossingBudgetCapsPointer` | 5, 6 |

## E: receipts (SPEC 9, 10)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| E-01 | Every receipt field is non-decreasing. | I, C | `invariant_E01_receiptsMonotone` | 5 |
| E-02 | `suppliedBid` and `suppliedAsk` equal the reference sum of contributions over entries present. | I, X | `invariant_E02_suppliedMatchesOracle`, `testDiff_E02_suppliedMatchesReference` | 5 |
| E-03 | `withdrawnInShortfall` grows exactly when aged liquidity is removed while that side's rate in force is positive, and `addedInShortfall` by an add's contribution while it is, the rate in force being the open's rate raised by any earlier young exit in the block (SPEC 8.5, 9). | U | `test_E03_shortfallWithdrawalRecorded`, `test_E03_youngShortfallWithdrawalNotRecorded`, `test_E03_shortfallUsesRateInForce`, `test_E03_addInShortfallUsesRateInForce`, `test_E03_mixedRemovalUsesOwnRaise` | 5 |
| E-04 | `ReceiptGatedIncentives` pays exactly `floor(ratePerBidDepth * dSuppliedBid / 1e18) + floor(ratePerAskDepth * dSuppliedAsk / 1e18)` over a window, zero for any window with a refund, a forfeit, a shortfall withdrawal or a young exit (`youngExits`, even when its forfeit floors to zero), only to the position's owner, only for a position it has itself settled and that holds no young liquidity, never twice for one window even if the receipt provider calls back, and never beyond its budget, whatever the rates (SPEC 10). | U, F | `test_E04_gatedByReceipt`, `test_E04_onlyOwnerClaims`, `test_E04_requiresSettled`, `test_E04_windowMustElapse`, `test_E04_claimRefusedWhileYoung`, `test_E04_fundCreditsReceived`, `testFuzz_E04_budgetCap`, `test_E04_providerCannotReenter` (against a scripted `IDepthReceipt`, the consumer's only dependency), `test_E04_realHookPaysSuppliedDepth`, `test_E04_realHookPayoutFollowsNft`, `test_E04_realYoungExitVoidsWindow`, `test_E04_settlesItselfDespiteNewEntries`, `test_E04_youngExitCounted` (on the real hook) | 5, 6 |

## S: safety (SPEC 2.3, 7.4, 11, 13)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| S-01 | The mined address validates against the permission table, and removing any single flag breaks a named test. | U | `test_S01_permissionsValidate`, `test_S01_eachFlagRequired` | 0 |
| S-02 | Only `createPool` can initialize a pool on this hook, only the PoolManager can call hook callbacks, and `createPool` binds a pool only when every SPEC 2.3 check passes, each failing with its named error. | U | `test_S02_directInitializeReverts`, `test_S02_onlyPoolManager`, `test_S02_createPool*` | 0 |
| S-03 | Only the PositionManager owner of `salt`, or the sender for other positions, can claim; `hookData` never changes identity. | U, F | `testFuzz_S03_onlyOwnerClaims`, `test_S03_directSenderOwnsItsPosition`, `test_S03_sameKeyTwoPoolsAreTwoPositions`, `test_S03_claimInsideUnlock` | 4 |
| S-04 | Each rounding site follows SPEC 13 at its boundary values. | H, F | `check_S04_*` per site | 1 to 5 |
| S-05 | `claim` cannot be re-entered, and `unlockCallback` accepts only the PoolManager. | U | `test_S05_claimNonReentrant`, `test_S05_unlockCallbackOnlyPoolManager` | 4 |

## G: budgets (ARCHITECTURE 5)

| ID | Property | Engines | Test | Phase |
|---|---|---|---|---|
| G-01 | Every gas path has a snapshot, the walk never exceeds `2 * MAX_WALK_STEPS` steps, young-pointer crossings are published as their own row (`firstCallPointerCrossings`, and `firstCallCrossingCapped` at `POINTER_CROSSINGS_PER_OPEN`), and `forge snapshot --check` passes. | G | `test/gas/*.t.sol` | 2 onward |
| G-02 | The mutation score on `src/` meets the target in `docs/TESTING.md`, and every survivor is triaged in `docs/MUTATION.md`. | M | `make mutate` | 6. Open: not measured, since one full via-IR rebuild per mutant exceeds the 30-second mutant limit and most files exceed GitHub's six-hour job limit (`docs/MUTATION.md`). Next step: sampling mutants per file. |

## Property to threat map

| Threat (THREAT_MODEL) | Properties |
|---|---|
| T-01 same-block spoof | R-07 |
| T-02 cross-block spoof | X-01, X-02 |
| T-03 manufactured scarcity | R-04 |
| T-04 `W` inflation by churn | R-05 |
| T-05 price push before the open | C-01 |
| T-06 rate gaming inside a block | R-03 |
| T-07 rounding drain | D-01, D-02, S-04 |
| T-08 JIT capture | D-03 |
| T-09 forfeit evasion | X-04 |
| T-10 claim theft | S-03, S-05 |
| T-11 paging manipulation | D-06 |
| T-12 tick flooding | M-03, G-01 |
| T-13 distribution griefing | D-07, G-01 |
| T-14 blocked withdrawals | D-07, X-05 |
| T-15 hook-induced swap reverts | C-04, C-05 |
| T-16 permission mismatch | S-01 |
| T-17, T-18 foreign pools, callback spoofing | S-02, S-05 |
| T-19 identity through `hookData` | S-03 |
| T-21 block-number assumptions | R-07 |
| T-23 single-token withdrawal dodges the refund | X-01, X-05 |
| T-24 split spoof | X-06, X-02, X-07 |
| T-25 expiry backlog | X-07 |
