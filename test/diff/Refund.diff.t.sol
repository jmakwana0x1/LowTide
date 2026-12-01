// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ExitPricing} from "../../src/libraries/ExitPricing.sol";
import {MAX_MAX_RATE_PIPS, MAX_THRESHOLD_BPS, MIN_MAX_RATE_PIPS} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title RefundDiffTest
/// @notice Property X-01 against the independent reference: one block's refund on one side, `max(individual, share)`
///         of SPEC 8.3, equals `reference/spec_examples.py` over the whole input domain.
/// @dev Runs only under `FOUNDRY_PROFILE=diff`. The reference computes the counterfactual ramp as an exact fraction and
///      floors once, sharing no code with `ExitPricing`.
contract RefundDiffTest is Books {
    /// @notice Property X-01: `ExitPricing._refundTerm` equals the reference for any volume, priced depth, young depth,
    ///         contribution and curve.
    /// @dev Domain: volume and priced depth below 2^120; `Yhat` and `c` at most `P` (both are parts of the measured
    ///      depth); `cup` within one of `c`; fees charged up to 2% of the volume, so terms run both positive and clamped
    ///      at zero; target in `[1, 2^120)`; threshold and maximum rate over SPEC 2.1's range.
    /// @param seed The draw.
    function testDiff_X01_refundTermMatchesReference(uint256 seed) public {
        uint256 volume = bound(uint256(keccak256(abi.encode(seed, "v"))), 0, (1 << 120) - 1);
        uint256 priced = bound(uint256(keccak256(abi.encode(seed, "p"))), 0, (1 << 120) - 1);
        uint256 yhat = bound(uint256(keccak256(abi.encode(seed, "y"))), 0, priced);
        uint256 c = bound(uint256(keccak256(abi.encode(seed, "c"))), 0, priced);
        uint256 cup = c + (seed & 1);
        uint256 fees = bound(uint256(keccak256(abi.encode(seed, "f"))), 0, volume / 50);
        uint256 forfeited = bound(uint256(keccak256(abi.encode(seed, "x"))), 0, priced);
        ExitPricing.ExitArgs memory a;
        a.thresholdBps = uint16(bound(uint256(keccak256(abi.encode(seed, "s"))), 0, MAX_THRESHOLD_BPS));
        a.maxRatePips =
            uint24(bound(uint256(keccak256(abi.encode(seed, "m"))), MIN_MAX_RATE_PIPS, MAX_MAX_RATE_PIPS));
        uint256 target = bound(uint256(keccak256(abi.encode(seed, "t"))), 1, (1 << 120) - 1);

        uint256 got = ExitPricing._refundTerm(volume, priced, yhat, c, cup, fees, forfeited, target, a);

        string memory arg = string.concat(
            vm.toString(volume),
            ",",
            vm.toString(priced),
            ",",
            vm.toString(yhat),
            ",",
            vm.toString(c),
            ",",
            vm.toString(cup),
            ",",
            vm.toString(fees),
            ",",
            vm.toString(forfeited),
            ",",
            vm.toString(target),
            ",",
            vm.toString(uint256(a.thresholdBps)),
            ",",
            vm.toString(uint256(a.maxRatePips))
        );
        uint256 want = abi.decode(_ffi("reference/ffi_refund.py", "", arg), (uint256));
        assertEq(got, want, "X-01: refund term != reference");
    }
}
