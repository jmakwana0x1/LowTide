// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";

import {Books} from "../utils/Books.sol";

/// @title LedgerGasTest
/// @notice Property G-01 for distribution (ARCHITECTURE 5, "Settlement"): gas snapshots of the first call of a block
///         that closes a surcharged block into an entry, of settling one entry and eight entries, and of a claim.
/// @dev The book is `thinAsk` and the settled position is the thin ask position, which earns from every entry. Each
///      snapshot wraps exactly one call.
contract LedgerGasTest is Books {
    /// @notice Snapshot group of every row in this file.
    string internal constant GROUP = "ledger";
    /// @notice A surcharged ask swap, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice A bid probe that opens a block without a charge, in token0.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice Entries the multi-entry row settles.
    uint256 internal constant MANY = 8;
    /// @notice Index in `positions` of the thin ask position.
    uint256 internal constant ASK_POSITION = 1;

    /// @notice Registers the default 2% pool on `thinAsk` and rolls past the setup's young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        // The book's lots matured; expiring them is the `expire` row (ExitGas), so these rows are the steady state.
        hook.expire(bookId, type(uint256).max);
    }

    /// @notice Property G-01: the first call of a block whose previous block was surcharged, which closes it into an
    ///         entry before measuring.
    function test_G01_firstCallClosesEntry() public {
        _surchargedBlocks(1);
        vm.roll(vm.getBlockNumber() + 1);

        vm.startSnapshotGas(GROUP, "firstCallClosesEntry");
        _swap(bookKey, true, PROBE_IN);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: settling a position over one entry.
    function test_G01_settleOneEntry() public {
        _surchargedBlocks(1);
        _close();
        bytes32 key = _key();

        vm.startSnapshotGas(GROUP, "settleOneEntry");
        hook.settle(bookId, key, type(uint256).max);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: settling a position over eight entries, so the per-entry cost is the slope against
    ///         `settleOneEntry`.
    function test_G01_settleEightEntries() public {
        _surchargedBlocks(MANY);
        _close();
        bytes32 key = _key();

        vm.startSnapshotGas(GROUP, "settleEightEntries");
        hook.settle(bookId, key, type(uint256).max);
        vm.stopSnapshotGas();
    }

    /// @notice Property G-01: a claim of a settled position, paying one currency through the PoolManager unlock.
    function test_G01_claim() public {
        _surchargedBlocks(1);
        _close();
        bytes32 key = _key();
        hook.settle(bookId, key, type(uint256).max);

        vm.startSnapshotGas(GROUP, "claim");
        hook.claim(bookId, key, address(this), type(uint256).max);
        vm.stopSnapshotGas();
    }

    /// @notice `n` blocks, each with one surcharged ask swap.
    /// @param n Blocks.
    function _surchargedBlocks(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            _swap(bookKey, false, CHARGED_IN);
        }
    }

    /// @notice Opens the next block with a probe, closing the last surcharged block.
    function _close() internal {
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);
    }

    /// @notice The thin ask position's v4 key.
    /// @return The key.
    function _key() internal view returns (bytes32) {
        Position memory p = positions[ASK_POSITION];
        return V4Position.calculatePositionKey(address(posm), p.lower, p.upper, bytes32(p.tokenId));
    }
}
