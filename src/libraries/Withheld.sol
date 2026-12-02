// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {WithheldState} from "../types/LowtideTypes.sol";

/// @title Withheld
/// @notice Withheld depth: the band contribution of aged liquidity withdrawn recently, decaying with half-life
///         `H` (SPEC 5.1, 5.2).
/// @dev Stored as `(W0, b0)` and written only by liquidity changes: aged removals add to it, adds consume it (R-08);
///      opens read the decayed value and never write it
///      back, so rounding never compounds (SPEC 5.2).
library Withheld {
    /// @notice 1.0 in 18-decimal fixed point.
    uint256 internal constant WAD = 1e18;
    /// @notice `ln 2` in 18-decimal fixed point, rounded up (ln 2 = 0.693147180559945309417...), so the decay
    ///         exponent's magnitude errs high and the factor errs low (SPEC 13, "Decay of W").
    uint256 internal constant LN2_WAD_UP = 693_147_180_559_945_310;
    /// @notice Exponent magnitude, in WAD, from which the factor is zero: Solady `expWad` returns 0 for every
    ///         `x <= -41.446531673892822313e18`, so 42e18 is past it.
    uint256 internal constant EXP_ZERO_MAGNITUDE_WAD = 42e18;
    /// @notice Largest value a stored side holds; accrual saturates here instead of reverting.
    uint256 internal constant MAX_STORED = type(uint128).max;

    /// @notice Decays `w0` over `elapsed` blocks with half-life `halfLife`: `w0 * 2^(-elapsed / halfLife)`.
    /// @dev SPEC 5.2: `W0 * expWad(-elapsed * LN2_WAD / H) / 1e18`. Rounds down (SPEC 13, "Decay of W"): the
    ///      exponent's magnitude rounds up, so the factor and the product round down, releasing withheld credit
    ///      slightly early. Never exceeds `w0` and is non-increasing in `elapsed` (R-06).
    /// @param w0 Stored withheld depth, in the side's input currency. At most `2^128 - 1`.
    /// @param elapsed Blocks since `w0` was written, in blocks. At most `2^64 - 1`.
    /// @param halfLife Half-life `H`, in blocks. Nonzero by registration.
    /// @return w Decayed withheld depth, in the same currency.
    function decay(uint256 w0, uint256 elapsed, uint256 halfLife) internal pure returns (uint256 w) {
        if (elapsed == 0 || w0 == 0) return w0;
        // Rounds up (SPEC 13, "Decay of W"): a larger magnitude is a smaller factor. elapsed < 2^64 and
        // LN2_WAD_UP < 2^60, so elapsed * LN2_WAD_UP + halfLife is below 2^125 and native arithmetic is exact.
        uint256 magnitude = (elapsed * LN2_WAD_UP + halfLife - 1) / halfLife;
        if (magnitude >= EXP_ZERO_MAGNITUDE_WAD) return 0;
        // magnitude < 42e18, so its negation fits int256; expWad of a negative argument lies in [0, 1e18], so the
        // cast back to uint256 is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 factor = uint256(FixedPointMathLib.expWad(-int256(magnitude)));
        // Rounds down (SPEC 13, "Decay of W"). w0 < 2^128 and factor <= 1e18 < 2^60, so the product is below 2^188.
        w = w0 * factor / WAD;
    }

    /// @notice Both sides' withheld depth at `blockNumber`.
    /// @dev SPEC 5.2, the value an open reads. `blockNumber >= state.lastBlock` always, because `lastBlock` is
    ///      only ever written with the current block.
    /// @param state The stored `(W0, b0)` pair.
    /// @param blockNumber The block to read at, in blocks.
    /// @param halfLife Half-life `H`, in blocks.
    /// @return wBid Bid withheld depth, in token0.
    /// @return wAsk Ask withheld depth, in token1.
    function valueAt(WithheldState memory state, uint256 blockNumber, uint256 halfLife)
        internal
        pure
        returns (uint256 wBid, uint256 wAsk)
    {
        uint256 elapsed = blockNumber - state.lastBlock;
        wBid = decay(state.bid, elapsed, halfLife);
        wAsk = decay(state.ask, elapsed, halfLife);
    }

    /// @notice Adds an aged removal's band contribution to withheld depth and rebases it at `blockNumber`.
    /// @dev SPEC 5.1 and 5.2: `W0 = W(b) + c`, `b0 = b`. Because decay is multiplicative, rebasing never changes
    ///      how earlier withdrawals decay (R-06). Saturates at `2^128 - 1`, so an aged removal can never revert
    ///      here.
    /// @param state The stored `(W0, b0)` pair, updated in place.
    /// @param blockNumber The removal's block, in blocks.
    /// @param halfLife Half-life `H`, in blocks.
    /// @param cBid The removed liquidity's bid contribution at the open price, in token0.
    /// @param cAsk The removed liquidity's ask contribution at the open price, in token1.
    function accrue(
        WithheldState storage state,
        uint256 blockNumber,
        uint256 halfLife,
        uint256 cBid,
        uint256 cAsk
    ) internal {
        (uint256 wBid, uint256 wAsk) = valueAt(state, blockNumber, halfLife);
        state.bid = _saturate(wBid, cBid);
        state.ask = _saturate(wAsk, cAsk);
        // blockNumber is block.number, below 2^48 on every chain this hook targets, so it fits uint64.
        // forge-lint: disable-next-line(unsafe-typecast)
        state.lastBlock = uint64(blockNumber);
    }

    /// @notice Consumes withheld depth by an add's band contribution and rebases it at `blockNumber`.
    /// @dev SPEC 5.1 and 5.2: `W0 = max(W(b) - c, 0)`, `b0 = b`, per side. Depth that comes back is counted once, in
    ///      `D`, so it leaves `W` (R-08). `W` falls by at most `c` while the next open's `D` rises by at least `c`, so an
    ///      add never lowers priced depth `P = D + W`. The subtraction is exact; `c` rounds down (SPEC 13,
    ///      "Contribution"), so an add never consumes more than the depth it brings.
    /// @param state The stored `(W0, b0)` pair, updated in place.
    /// @param blockNumber The add's block, in blocks.
    /// @param halfLife Half-life `H`, in blocks.
    /// @param cBid The added liquidity's bid contribution at the open price, in token0.
    /// @param cAsk The added liquidity's ask contribution at the open price, in token1.
    /// @return uBid Bid withheld depth consumed, `min(W_bid(b), cBid)`, in token0; at most `2^128 - 1`.
    /// @return uAsk Ask withheld depth consumed, `min(W_ask(b), cAsk)`, in token1; at most `2^128 - 1`.
    function consume(
        WithheldState storage state,
        uint256 blockNumber,
        uint256 halfLife,
        uint256 cBid,
        uint256 cAsk
    ) internal returns (uint256 uBid, uint256 uAsk) {
        (uint256 wBid, uint256 wAsk) = valueAt(state, blockNumber, halfLife);
        (uBid, uAsk) = (wBid < cBid ? wBid : cBid, wAsk < cAsk ? wAsk : cAsk);
        // Each difference is at most a decayed W, itself at most 2^128 - 1, so the casts are safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        state.bid = uint128(wBid > cBid ? wBid - cBid : 0);
        // forge-lint: disable-next-line(unsafe-typecast)
        state.ask = uint128(wAsk > cAsk ? wAsk - cAsk : 0);
        // blockNumber is block.number, below 2^48 on every chain this hook targets, so it fits uint64.
        // forge-lint: disable-next-line(unsafe-typecast)
        state.lastBlock = uint64(blockNumber);
    }

    /// @notice `min(a + b, 2^128 - 1)` as a `uint128`.
    /// @param a A decayed withheld depth, at most `2^128 - 1`.
    /// @param b A contribution, below `2^128`.
    /// @return The saturated sum.
    function _saturate(uint256 a, uint256 b) private pure returns (uint128) {
        uint256 sum = a + b;
        // Capped at MAX_STORED = 2^128 - 1 first, so the cast is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(sum > MAX_STORED ? MAX_STORED : sum);
    }
}
