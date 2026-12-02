// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {IDepthReceipt} from "../../src/interfaces/IDepthReceipt.sol";
import {Receipt} from "../../src/types/LowtideTypes.sol";

/// @title MockDepthReceipt
/// @notice A scripted `IDepthReceipt` for `ReceiptGatedIncentives` unit tests: each position's owner, settlement and
///         receipt are set by the test.
/// @dev SPEC 10's consumer reads LOWTIDE only through `IDepthReceipt`, an external interface, so its arithmetic and
///      gating are tested here against exact receipts; the real hook path is tested in `IncentivesHookTest`.
contract MockDepthReceipt is IDepthReceipt {
    /// @notice Each position's scripted receipt.
    mapping(bytes32 positionKey => Receipt receipt) internal _receipts;
    /// @notice Each position's scripted owner.
    mapping(bytes32 positionKey => address owner) internal _owners;
    /// @notice Each position's scripted settlement.
    mapping(bytes32 positionKey => bool settled) internal _settled;
    /// @notice Each position's scripted youth.
    mapping(bytes32 positionKey => bool young) internal _young;
    /// @notice A contract `settle` calls back, to test the consumer's reentrancy guard; zero for none.
    address internal _reenterTarget;
    /// @notice The calldata of that call back.
    bytes internal _reenterCall;

    /// @notice Scripts a position.
    /// @param positionKey The v4 position key.
    /// @param owner Its owner.
    /// @param settled Whether it is settled.
    /// @param r Its receipt.
    function set(bytes32 positionKey, address owner, bool settled, Receipt memory r) external {
        (_owners[positionKey], _settled[positionKey], _receipts[positionKey]) = (owner, settled, r);
    }

    /// @notice Scripts whether a position holds young liquidity.
    /// @param positionKey The v4 position key.
    /// @param young Whether it does.
    function setYoung(bytes32 positionKey, bool young) external {
        _young[positionKey] = young;
    }

    /// @inheritdoc IDepthReceipt
    function hasYoungLots(PoolId, bytes32 positionKey) external view returns (bool) {
        return _young[positionKey];
    }

    /// @notice Scripts a call back from `settle`, as a hostile receipt provider would make.
    /// @param target The contract to call.
    /// @param data The calldata.
    function setReentry(address target, bytes calldata data) external {
        (_reenterTarget, _reenterCall) = (target, data);
    }

    /// @inheritdoc IDepthReceipt
    /// @dev Scripted: settlement is whatever `set` said; this records nothing. With a reentry scripted, it makes the
    ///      call back and bubbles up its revert.
    function settle(PoolId, bytes32, uint256) external returns (uint256, uint256) {
        if (_reenterTarget != address(0)) {
            (bool ok, bytes memory ret) = _reenterTarget.call(_reenterCall);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(ret, 0x20), mload(ret))
                }
            }
        }
        return (0, 0);
    }

    /// @inheritdoc IDepthReceipt
    function receiptOf(PoolId, bytes32 positionKey) external view returns (Receipt memory) {
        return _receipts[positionKey];
    }

    /// @inheritdoc IDepthReceipt
    function pendingReceipt(PoolId, bytes32 positionKey, uint256) external view returns (Receipt memory) {
        return _receipts[positionKey];
    }

    /// @inheritdoc IDepthReceipt
    function ownerOf(PoolId, bytes32 positionKey) external view returns (address) {
        return _owners[positionKey];
    }

    /// @inheritdoc IDepthReceipt
    function isSettled(PoolId, bytes32 positionKey) external view returns (bool) {
        return _settled[positionKey];
    }
}
