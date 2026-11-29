// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BPS, PIPS} from "../types/LowtideTypes.sol";

/// @title RateCurve
/// @notice The surcharge rate of one side as a function of its priced depth (SPEC 5.3), the fee that rate implies
///         on exact-input and exact-output swaps (SPEC 6.1, 6.2), and the least priced depth at which the rate is
///         zero, which the open uses to stop its walk early (SPEC 3 step 4).
/// @dev Pure arithmetic in native `uint256`: every product is bounded at its site, far below `2^256`.
library RateCurve {
    /// @notice Computes the surcharge rate for one side from its priced depth.
    /// @dev SPEC 5.3. Zero until the shortfall `1 - P/T` exceeds the threshold, then linear up to `maxRatePips`
    ///      at zero priced depth (R-01, R-02). Rounds down (SPEC 13, "Rate"), so rounding never overcharges a
    ///      taker. Overflow-free for `priced` up to `2^129` (the open passes `D + W`, each below `2^128`) and `target`
    ///      below `2^128`: both products stay below `2^143`.
    /// @param priced Priced depth `D + W`, in the side's input currency.
    /// @param target Curator target `T`, in the same currency. Nonzero by registration.
    /// @param thresholdBps Shortfall below which the rate is zero, in basis points. At most 9,000.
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
        // Rounds down (SPEC 13, "Rate"). maxRatePips < 2^24 and den - scaled <= den < 2^143, so the product is below
        // 2^167 and native arithmetic is exact; den - scaled <= den, so the result is at most maxRatePips and the cast
        // is safe.
        // forge-lint: disable-next-line(unsafe-typecast)
        ratePips = uint24(uint256(maxRatePips) * (den - scaled) / den);
    }

    /// @notice The exact-input surcharge on gross input `A`: `ceil(A * r / (PIPS + r))`, or zero when it would
    ///         consume the whole input.
    /// @dev SPEC 6.1. With `fee` taken from `A`, the pool swaps `A - fee`, and `fee` is `r` applied to that net input.
    ///      Rounds up (SPEC 13, "Fee"), so the liquidity being paid never receives less; a fee of `A` or more is
    ///      waived instead (C-04), so the pool always swaps a nonzero amount. Zero when `r` is zero (C-01).
    /// @param grossIn Gross input `A`, in the side's input currency. At most `2^128 - 1` (SPEC 6.1's cap).
    /// @param r The side's rate for the block, in pips.
    /// @return fee Surcharge, in the same currency; zero when waived.
    function feeExactIn(uint256 grossIn, uint24 r) internal pure returns (uint256 fee) {
        if (r == 0) return 0;
        uint256 den = PIPS + r;
        // Rounds up (SPEC 13, "Fee"). grossIn < 2^128 and r < 2^24, so grossIn * r + den is below 2^153.
        fee = (grossIn * r + den - 1) / den;
        if (fee >= grossIn) fee = 0;
    }

    /// @notice The exact-output surcharge on net input `N`: `ceil(N * r / PIPS)`.
    /// @dev SPEC 6.2: `N` is what the pool's swap took, so the fee is `r` applied to the net input. Rounds up
    ///      (SPEC 13, "Fee"). Zero when `r` is zero (C-01).
    /// @param netIn Net input `N`, in the side's input currency. At most `2^127`, the magnitude of an `int128` delta.
    /// @param r The side's rate for the block, in pips.
    /// @return fee Surcharge, in the same currency.
    function feeExactOut(uint256 netIn, uint24 r) internal pure returns (uint256 fee) {
        if (r == 0) return 0;
        // Rounds up (SPEC 13, "Fee"). netIn <= 2^127 and r < 2^24, so netIn * r + PIPS is below 2^152.
        fee = (netIn * r + PIPS - 1) / PIPS;
    }

    /// @notice The least priced depth whose rate is zero: `ceil(T * (10_000 - thresholdBps) / 10_000)`.
    /// @dev SPEC 3 step 4 and 5.3. Rounds up (SPEC 13, "Early-stop depth target"), which is exact: for an integer
    ///      `P`, `P >= zeroRateDepth` holds exactly when `P * 10_000 >= T * (10_000 - thresholdBps)`, that is,
    ///      exactly when `rate(P) == 0` (M-07).
    /// @param target Curator target `T`, in the side's input currency.
    /// @param thresholdBps Shortfall below which the rate is zero, in basis points.
    /// @return depth The least zero-rate priced depth, in the same currency.
    function zeroRateDepth(uint256 target, uint16 thresholdBps) internal pure returns (uint256 depth) {
        uint256 x = target * (BPS - thresholdBps);
        // Rounds up (SPEC 13, "Early-stop depth target"). x < 2^142 for target < 2^128, so x + BPS cannot overflow.
        depth = (x + BPS - 1) / BPS;
    }
}
