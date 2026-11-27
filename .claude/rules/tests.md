---
paths:
  - "test/**/*.sol"
  - "reference/**/*.py"
---

# Test rules

## Names carry the property

`test_<ID>_<behavior>`, `testFuzz_<ID>_<behavior>`, `invariant_<ID>_<name>`, `check_<ID>_<name>` (Halmos), `property_<ID>_<name>` (Chimera), `testDiff_<ID>_<behavior>` (differential; forge runs only names that start with `test` or `invariant`, so the engine is spelled after `test`). IDs are written without the dash in names (`D01`) and with it in prose (`D-01`). A test without a property ID is either a regression test in `test/unit/Regressions.t.sol` or it does not belong.

## Every test states its property

```solidity
/// @notice Property D-03: a position with zero liquidity at the open of block q earns nothing from q.
/// @dev Adds, swaps and removes inside one block, then settles and expects zero earnings for that block.
function test_D03_jitEarnsNothing() public {
```

## Structure

- Arrange, act, assert, in that order, with one blank line between them. One behavior per unit test.
- Build state through the real PoolManager and PositionManager from `LowtideFixture`; mock only what SPEC says is external.
- Fuzz inputs with `bound`, not `vm.assume`, except to exclude measure-zero cases. State the domain in the NatSpec.
- Use named books from `test/utils/Books.sol` and named actors from `test/utils/Actors.sol`; no inline magic numbers.
- Expected values in unit tests come from `reference/` or SPEC Appendix B, never from running the code under test.

## Engines

- Invariants: one handler, `bound`ed actions, ghost variables named `ghost_<quantity>`, `targetSelector` for entrypoints, a call-summary invariant, and `afterInvariant` for end-state oracles.
- Chimera: `test/recon/Properties.sol` restates the Foundry invariants with the same IDs, so a property means the same thing on every engine.
- Halmos: only pure libraries and `LedgerModel`; symbolic values from `svm.createUint256`; domains restricted with `vm.assume`; options in `/// @custom:halmos` comments.
- Differential: only under `FOUNDRY_PROFILE=diff`; Python is called with `python3 -I`; references share no code with `src/`.
- Gas: `vm.startSnapshotGas(group, name)` and `vm.stopSnapshotGas()` around exactly the measured call; first swap of a block and a later swap are separate snapshots.

## Never

Weaken an assertion to pass, raise a tolerance without a SPEC reason, skip a test on `main`, or depend on wall-clock time or network outside `test/fork/` and `test/diff/`.
