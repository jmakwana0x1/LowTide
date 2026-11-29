// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BPS} from "../types/LowtideTypes.sol";

/// @title RateCurve
/// @notice The surcharge rate of one side as a function of its priced depth (SPEC 5.3), and the least priced
///         depth at which that rate is zero, which the open uses to stop its walk early (SPEC 3 step 4).
/// @dev Pure arithmetic. Phase 3 adds the exact-input and exact-output fee and the dust waiver (SPEC 6).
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
