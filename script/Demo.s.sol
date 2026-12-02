// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/Script.sol";

import {OpenState, Receipt as DepthReceipt} from "../src/types/LowtideTypes.sol";
import {DemoScript} from "./DemoScript.sol";

/// @title Demo
/// @notice The six demo steps on Unichain Sepolia, one step per run: `make demo-sepolia DEMO_STEP=n`, n from 1 to 6
///         in order, with at least 130 blocks (about two minutes) between steps 1 and 2.
/// @dev Each step's transactions go out with `--slow`, so each lands in a later block than the one before: steps 2,
///      3, 5 and 6 need a new block between their transactions. Every transaction hash is in
///      `broadcast/Demo.s.sol/1301/run-latest.json`. The claims each step shows are asserted on a fork by
///      `test/fork/UnichainSepolia.t.sol`.
contract Demo is DemoScript {
    /// @notice `DEMO_STEP` is not 1 to 6.
    /// @param step The value given.
    error UnknownStep(uint256 step);

    /// @notice Runs the step named by `DEMO_STEP`.
    function run() external {
        _requireChain();
        _load();
        uint256 step = vm.envUint("DEMO_STEP");
        vm.startBroadcast(_key());
        if (step == 1) {
            _step1Baseline();
        } else if (step == 2) {
            _step2Withdraw();
            _step2Probe();
        } else if (step == 3) {
            _step3Push();
            _step3Charged();
        } else if (step == 4) {
            _step4Jit();
        } else if (step == 5) {
            _step5Add();
            _step5Swap();
            _step5Remove();
        } else if (step == 6) {
            _step6Withdraw();
            _step6Claim();
        } else {
            revert UnknownStep(step);
        }
        vm.stopBroadcast();
        if (step == 1) {
            _save(".tokenIdBase", tokenIdBase);
            _save(".tokenIdA", tokenIdA);
            _save(".tokenIdB", tokenIdB);
        }
        _report(step);
    }

    /// @notice Logs the open and the receipts a step's claim rests on.
    /// @param step The step run.
    function _report(uint256 step) internal view {
        OpenState memory o = hook.openOf(_poolId());
        console2.log("step", step);
        console2.log("open block", uint256(o.blockNumber));
        console2.log("rate bid (pips)", uint256(o.rateBid));
        console2.log("rate ask (pips)", uint256(o.rateAsk));
        console2.log("priced ask", uint256(o.pricedAsk));
        (, uint256 wAsk,) = hook.withheldOf(_poolId());
        console2.log("withheld ask W0", wAsk);
        DepthReceipt memory b = hook.receiptOf(_poolId(), _keyOf(0, WIDE_HALF, tokenIdB));
        console2.log("LP B withdrawn in shortfall (ask)", uint256(b.withdrawnInShortfallAsk));
    }
}
