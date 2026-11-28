// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {RateCurve} from "../../src/libraries/RateCurve.sol";
import {Withheld} from "../../src/libraries/Withheld.sol";
import {
    BPS,
    MAX_HALF_LIFE_BLOCKS,
    MAX_MAX_RATE_PIPS,
    MAX_THRESHOLD_BPS,
    MIN_HALF_LIFE_BLOCKS,
    MIN_MAX_RATE_PIPS
} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title RateWithheldTest
/// @notice Properties R-01 and R-02 (the rate curve), R-06 (decay of withheld depth) and M-07 (the early stop never changes the rate), fuzzed over
///         their whole domains. The narrowed Halmos twins are in `test/symbolic/RateSymbolic.t.sol`.
contract RateWithheldTest is Books {
    /// @notice R-06's relative slack divisor: bounds carry `W0 / 10^17` (SPEC 5.2).
    uint256 internal constant RELATIVE_SLACK = 1e17;
    /// @notice Largest elapsed span drawn, in blocks: `uint64` blocks, the width `WithheldState` stores.
    uint256 internal constant MAX_ELAPSED = type(uint64).max;
    /// @notice Most positions in an M-07 random book.
    uint256 internal constant MAX_BOOK_POSITIONS = 12;
    /// @notice Half-width of an M-07 random book, in ticks: twice the 2% band at price 1.
    int24 internal constant BOOK_SPAN = 800;

    // ------------------------------------------------------------------------------------------------ R-01, R-02

    /// @notice Property R-01: the rate is zero whenever `P * 10_000 >= T * (10_000 - s0)`; below that it is nonzero
    ///         exactly when `maxRatePips * num >= den` (SPEC 5.3, 13: the rate rounds down).
    /// @dev Domain: `P` in [0, 2^129 - 1] (the open passes `D + W`), `T` in [1, 2^128 - 1], threshold and maximum
    ///      rate over their SPEC 2.1 ranges. Full-domain twin of `check_R01_zeroAtOrAboveThreshold`.
    function testFuzz_R01_zeroAtOrAboveThreshold(
        uint256 priced,
        uint128 target,
        uint16 thresholdBps,
        uint24 maxRate
    ) public pure {
        priced = bound(priced, 0, (uint256(1) << 129) - 1);
        target = uint128(bound(target, 1, type(uint128).max));
        thresholdBps = uint16(bound(thresholdBps, 0, MAX_THRESHOLD_BPS));
        maxRate = uint24(bound(maxRate, MIN_MAX_RATE_PIPS, MAX_MAX_RATE_PIPS));

        uint24 r = RateCurve.rate(priced, target, thresholdBps, maxRate);

        uint256 den = uint256(target) * (BPS - thresholdBps);
        bool atOrAbove = priced * BPS >= den;
        bool underOnePip = !atOrAbove && uint256(maxRate) * (den - priced * BPS) < den;
        assertEq(r == 0, atOrAbove || underOnePip, "zero at or above the threshold, or under one pip");
    }

    /// @notice Property R-02: the rate is non-increasing in `P`, equals `maxRatePips` at `P = 0`, and never exceeds
    ///         it.
    /// @dev Domain as `testFuzz_R01_zeroAtOrAboveThreshold`, with `P1 <= P2`. Full-domain twin of
    ///      `check_R02_rateMonotoneBounded`.
    function testFuzz_R02_rateMonotoneBounded(
        uint256 p1,
        uint256 p2,
        uint128 target,
        uint16 thresholdBps,
        uint24 maxRate
    ) public pure {
        p2 = bound(p2, 0, (uint256(1) << 129) - 1);
        p1 = bound(p1, 0, p2);
        target = uint128(bound(target, 1, type(uint128).max));
        thresholdBps = uint16(bound(thresholdBps, 0, MAX_THRESHOLD_BPS));
        maxRate = uint24(bound(maxRate, MIN_MAX_RATE_PIPS, MAX_MAX_RATE_PIPS));

        uint24 r1 = RateCurve.rate(p1, target, thresholdBps, maxRate);
        uint24 r2 = RateCurve.rate(p2, target, thresholdBps, maxRate);

        assertGe(r1, r2, "rate increased with priced depth");
        assertLe(r1, maxRate, "rate above its maximum");
        assertEq(RateCurve.rate(0, target, thresholdBps, maxRate), maxRate, "rate at zero depth");
    }

    // ------------------------------------------------------------------------------------------------ R-06

    /// @notice Property R-06: decay is non-increasing in elapsed blocks and never exceeds its input.
    /// @dev Domain: `W0` in [0, 2^128 - 1]; `H` in [1, 2^24]; `d1 <= d2` in [0, 2^64 - 1].
    function testFuzz_R06_decayMonotone(uint128 w0, uint256 halfLife, uint256 d1, uint256 d2) public pure {
        halfLife = bound(halfLife, MIN_HALF_LIFE_BLOCKS, MAX_HALF_LIFE_BLOCKS);
        d1 = bound(d1, 0, MAX_ELAPSED);
        d2 = bound(d2, d1, MAX_ELAPSED);

        uint256 a = Withheld.decay(w0, d1, halfLife);
        uint256 b = Withheld.decay(w0, d2, halfLife);

        assertLe(a, w0, "decay exceeds its input");
        assertLe(b, a, "decay increased with elapsed blocks");
    }

    /// @notice Property R-06: after exactly `H` blocks, decay is `W0 / 2` within `1 + W0 / 10^17` units.
    /// @dev Domain: `W0` in [0, 2^128 - 1]; `H` in [1, 2^24].
    function testFuzz_R06_decayHalvesAfterH(uint128 w0, uint256 halfLife) public pure {
        halfLife = bound(halfLife, MIN_HALF_LIFE_BLOCKS, MAX_HALF_LIFE_BLOCKS);

        uint256 half = Withheld.decay(w0, halfLife, halfLife);

        assertApproxEqAbs(half, uint256(w0) / 2, 1 + uint256(w0) / RELATIVE_SLACK, "not halved after H");
    }

    /// @notice Property R-06: decaying over `d1` then `d2` equals decaying over `d1 + d2` within
    ///         `2 + W0 / 10^17` units.
    /// @dev Domain: `W0` in [0, 2^128 - 1]; `H` in [1, 2^24]; `d1`, `d2` in [0, 2^63 - 1].
    function testFuzz_R06_decayComposes(uint128 w0, uint256 halfLife, uint256 d1, uint256 d2) public pure {
        halfLife = bound(halfLife, MIN_HALF_LIFE_BLOCKS, MAX_HALF_LIFE_BLOCKS);
        d1 = bound(d1, 0, MAX_ELAPSED / 2);
        d2 = bound(d2, 0, MAX_ELAPSED / 2);

        uint256 stepwise = Withheld.decay(Withheld.decay(w0, d1, halfLife), d2, halfLife);
        uint256 direct = Withheld.decay(w0, d1 + d2, halfLife);

        assertApproxEqAbs(stepwise, direct, 2 + uint256(w0) / RELATIVE_SLACK, "decay does not compose");
    }

    // ------------------------------------------------------------------------------------------------ M-07

    /// @notice Property M-07: an early-stop walk to the SPEC 13 target prices its side exactly as the full walk
    ///         does on the same book; when it stops early, both rates are zero.
    /// @dev Domain: a random book of 1 to 12 positions within 800 ticks of price 1 on the default 2% pool, both
    ///      sides; `W` in [0, 2 * D]; target in [1, 2 * D + 1] where `D` is the full-walk depth, so books land
    ///      on both sides of the threshold; threshold 0 to 9,000 bps; maximum rate 1 to 50,000 pips. The target
    ///      is computed here from the SPEC 13 row, independently of the hook.
    function testFuzz_M07_earlyStopNeverChangesRate(uint256 seed) public {
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _randomBook(seed, bound(seed >> 8, 1, MAX_BOOK_POSITIONS), BOOK_SPAN);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        uint16 thresholdBps = uint16(bound(seed >> 16, 0, MAX_THRESHOLD_BPS));
        uint24 maxRatePips = uint24(bound(seed >> 32, MIN_MAX_RATE_PIPS, MAX_MAX_RATE_PIPS));

        for (uint256 s; s < 2; s++) {
            uint160 edge = s == 0 ? eBid : eAsk;
            uint256 entropy = uint256(keccak256(abi.encode(seed, s)));
            BandMeter.Walk memory full = _walk(edge, 0);
            uint256 w = bound(entropy, 0, 2 * full.depth);
            uint256 target = bound(entropy >> 128, 1, 2 * full.depth + 1);

            BandMeter.Walk memory early = _walk(edge, _specEarlyStopTarget(target, thresholdBps, w));

            uint24 rFull = RateCurve.rate(full.depth + w, target, thresholdBps, maxRatePips);
            uint24 rEarly = RateCurve.rate(early.depth + w, target, thresholdBps, maxRatePips);
            assertEq(rEarly, rFull, "early stop changed the rate");
            if (early.proven) assertEq(rFull, 0, "an early stop must prove rate zero");
            assertEq(RateCurve.zeroRateDepth(target, thresholdBps), _ceilThreshold(target, thresholdBps));
        }
    }

    /// @notice The SPEC 13 early-stop target, computed independently: `ceil(T * (1 - s0)) - W`, at least 1.
    /// @param target Target `T`, in the side's input currency.
    /// @param thresholdBps Threshold `s0`, in basis points.
    /// @param w Withheld depth, in the side's input currency.
    /// @return Depth at which the walk may stop, in the side's input currency.
    function _specEarlyStopTarget(uint256 target, uint16 thresholdBps, uint256 w)
        internal
        pure
        returns (uint256)
    {
        uint256 z = _ceilThreshold(target, thresholdBps);
        return z > w + 1 ? z - w : 1;
    }

    /// @notice `ceil(T * (10_000 - s0) / 10_000)`, the least priced depth whose rate is zero (SPEC 5.3).
    /// @param target Target `T`, in the side's input currency.
    /// @param thresholdBps Threshold `s0`, in basis points.
    /// @return Least zero-rate priced depth, in the side's input currency.
    function _ceilThreshold(uint256 target, uint16 thresholdBps) internal pure returns (uint256) {
        uint256 x = target * (BPS - thresholdBps);
        return (x + BPS - 1) / BPS;
    }
}
