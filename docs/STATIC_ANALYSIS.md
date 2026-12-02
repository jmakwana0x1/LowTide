# Static analysis triage

Every finding Slither and Aderyn report on `src/` is listed here as fixed, a false positive, or accepted, with its reason. CI gates on Slither at `fail_on: medium` (ADR-017): a medium or higher finding not listed here fails the `static analysis` job. Each suppression is a `// slither-disable-next-line <detector>` on the one function this document names, never a detector excluded globally.

Tools: Slither 0.11.6 (102 detectors, 53 contracts analyzed), Aderyn 0.6.8. Source: the P6 `workflow_dispatch` run on `cd59292`, rechecked on `2a4251c` (17 results there, every medium listed below).

## Slither: 40 results

### Medium (gate the job)

| Detector | Site | Verdict | Reason |
|---|---|---|---|
| `incorrect-equality` | `LowtideHook._openBlock` (`blockNumber == block.number`) | False positive, suppressed | Compares block numbers, not a balance: "this block is already open" (SPEC 3, R-07). No attacker can move `block.number`. |
| `incorrect-equality` | `LowtideHook._recordSwap` (`rec.blockNumber == block.number`) | False positive, suppressed | The ring slot holds this block's record (SPEC 3 step 6); a stale slot is a different block. |
| `incorrect-equality` | `ExitPricing._priceBlock` (`q == block.number`) | False positive, suppressed | Selects the removal block's own record for the forfeited depth (SPEC 8.2). |
| `incorrect-equality` | `ExitPricing._convertCapped`, `_takeRefunds`, `_takeShortfall` (`== 0`) | False positive, suppressed | Early returns on zero amounts; zero is exact and no balance is compared. |
| `incorrect-equality` | `PositionLedger.recordAdd` (`addBlock == blockNumber`), `recordSegment` (`fromBlock == block.number`) | False positive, suppressed | Merges a second change in the same block into the same lot or segment (SPEC 7.2, 8.1). |
| `reentrancy-no-eth` | `LowtideHook._afterRemoveLiquidity` (state after `priceExit`'s mints) | False positive, suppressed | The only external calls are `PoolManager.mint`, which credits ERC-6909 claims with no receiver callback, inside the PoolManager's own unlock; nothing can reenter between the mint and `_recordLiquidity`. |
| `reentrancy-no-eth` | `LowtideHook._afterSwap` (`_recordSwap` after `mint`) | False positive, suppressed | Same: `PoolManager.mint` has no callback, and the swap's own callbacks are sequenced by the PoolManager (C-03, C-05). |
| `unused-return` | `LowtideHook.claim` (`poolManager.unlock`) | False positive, suppressed | The unlock callback does the payout; its return value carries nothing `claim` needs. |
| `unused-return` | `LowtideHook.createPool` (`poolManager.initialize`) | False positive, suppressed | The returned tick is not needed; registration already validated the price (SPEC 2.3). |
| `unused-return` | `BandMeter.spotParams`, `BandMeter.walk`, `BlockOpen.open`, `GhostBook.advancePointer` (tuple reads) | False positive, suppressed | Destructuring reads of `getSlot0`, `getTickLiquidity` and `SwapMath.computeSwapStep` that keep only the fields the meter uses. |
| `unused-return` | `ReceiptGatedIncentives._settledReceiptOf` (`receipts.settle`) | False positive, suppressed | Settles for completeness; the receipt read after it is what the consumer prices (SPEC 10). |
| `reentrancy-no-eth` | `ReceiptGatedIncentives.claimIncentive` (window written after `IDepthReceipt.settle`), first reported on `2a4251c` | Fixed, then suppressed | `register` and `claimIncentive` are `nonReentrant` (OpenZeppelin `ReentrancyGuardTransient`, SPEC 1.1.24); `test_E04_providerCannotReenter` has a hostile provider call back from `settle`. On `92c3f24` Slither still reports the cross-function path through the view `registrationOf`: read-only, and no contract prices against it, so it is suppressed on `claimIncentive`. |
| `uninitialized-local` | `LowtideHook._afterSwap.unspecified`, `EntryLog.close.wBid` and `wAsk`, `PositionLedger._walk.present` | Fixed | Initialized explicitly (`= 0`, `= false`); behaviour unchanged, since Solidity zero-initializes locals. |

### Low and informational (reported, do not gate)

| Detector | Sites | Verdict | Reason |
|---|---|---|---|
| `missing-zero-check` | `LowtideHook` constructor `positionManager_`; `ReceiptGatedIncentives` constructor `token_` | Accepted | Deployment parameters set once by the deployer; the deploy script (P7) asserts both are nonzero, and a wrong value is visible on the first call. |
| `reentrancy-benign` | `_afterRemoveLiquidity`, `_afterSwap`; `ReceiptGatedIncentives.register`, `claimIncentive` | Accepted | Writes after `PoolManager.mint` (no callback) or after the consumer's call to the trusted LOWTIDE hook's permissionless `settle`, which calls nothing back. The consumer writes its budget and window before its only token transfer. |
| `reentrancy-events` | `_afterSwap` (`Surcharged`), `ExitPricing._collect` (`ExitPriced`), `ExitPricing.priceExit` (`Withheld`), `ReceiptGatedIncentives` (`Registered`, `IncentivePaid`) | Accepted | Events after the same non-reentrant calls; each site also carries a `forge-lint` note with the reason. |
| `assembly` | `LowtideHook._stashExactInFee`, `_takeExactInFee` | Accepted | One `tstore`/`tload` on `EXACT_IN_FEE_SLOT` (EIP-1153), documented at the site and tested by `test_C03_transientFeeClearedBetweenSwaps`. |
| `cyclomatic-complexity` | `BandMeter.walk` (17), `GhostBook.movePointer` (13), `GhostBook.walkYoung` (13) | Accepted | Each is one bounded loop mirroring v4's own swap step; splitting it would separate the step from its crossing and hurt review. Covered by M-01 to M-08 and X-07. |

## Aderyn

Pending the first pinned run (ADR-017): its report is uploaded as the `aderyn-report` artifact of the `static analysis` job and triaged here.
