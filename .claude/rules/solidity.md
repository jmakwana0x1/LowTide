---
paths:
  - "src/**/*.sol"
  - "script/**/*.sol"
---

# Solidity rules

## File shape

1. `// SPDX-License-Identifier: MIT`, then `pragma solidity 0.8.26;`.
2. Named imports only, grouped: v4-core, v4-periphery, OpenZeppelin, solady, local. `forge fmt` sorts them.
3. One contract or library per file. Order inside: constants, immutables, types, storage, events, errors, modifiers, constructor, external, public, internal, private, then views and pure helpers last within each group.
4. `LowtideHook.sol` opens with a storage-layout comment, one line per slot group, naming its SPEC section.

## NatSpec standard

Every contract, library, function (including internal and private), event, error and struct carries NatSpec. Write it for a judge who will quote it.

- `@title` and `@notice` on contracts: what the contract is, in one sentence.
- `@notice` on functions: what it does and why, in one sentence.
- `@dev`: the invariant it maintains, the SPEC section, and the rounding direction if it rounds.
- `@param` and `@return`: meaning and unit (token0, token1, pips, basis points, sqrtPriceX96, blocks, liquidity).
- Events and errors: `@notice` for when they fire, `@param` for every field.

```solidity
/// @notice Computes the surcharge rate for one side from its priced depth.
/// @dev SPEC 5.3. Zero until the shortfall exceeds the threshold, then linear up to `maxRatePips` at zero
///      priced depth. Rounds down (SPEC 13, "Rate"), so rounding never overcharges a taker.
/// @param priced Priced depth `D + W`, in the side's input currency.
/// @param target Curator target `T`, in the same currency. Nonzero by registration.
/// @param thresholdBps Shortfall below which the rate is zero, in basis points.
/// @param maxRatePips Rate at zero priced depth, in pips (1e6 = 100%).
/// @return ratePips Surcharge rate for the block, in pips.
function rate(uint256 priced, uint256 target, uint16 thresholdBps, uint24 maxRatePips)
    internal
    pure
    returns (uint24 ratePips)
{
    uint256 den = target * (BPS - thresholdBps);
    uint256 scaled = priced * BPS;
    if (scaled >= den) return 0;
    // Rounds down (SPEC 13, "Rate"). den - scaled <= den, so the result never exceeds maxRatePips.
    ratePips = uint24(FullMath.mulDiv(maxRatePips, den - scaled, den));
}
```

## Comments inside bodies

Comment the why, never the what. Every rounding site, every `unchecked` block, every external call and every place a value is trusted gets one line saying why it is safe, citing SPEC or a property ID. No commented-out code, no TODOs on `main`.

## Hard rules

- Custom errors named for the broken rule (`BandTooWideForSpacing(stepBound, max)`); no revert strings.
- No magic numbers: named constants with units in the name or the NatSpec (`MAX_WALK_STEPS`, `RING_SIZE`, `PIPS`).
- Callbacks go through `BaseHook`; `unlockCallback` through `SafeCallback`. Never trust `hookData` for identity.
- Return-delta signs are asserted by tests (C-02, C-03), not by comments alone.
- No `tx.origin`, no `block.timestamp` in pricing, no `selfdestruct`, no `delegatecall`, no unbounded loops on any swap path.
- Loops over entries, lots or ring records are bounded by a parameter or a constant named in the loop's comment.
- Scripts never hardcode private keys; they read `PRIVATE_KEY` from the environment at broadcast time, which only Jay runs.
