// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";

import {Entry, Receipt as DepthReceipt} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title LedgerDiffTest
/// @notice Properties D-05 and E-02 against the independent reference: a position's settled earnings and supplied
///         depth equal `reference/lowtide_reference.py` over the pool's entries and the liquidity history the test
///         recorded, with young removals forfeited.
/// @dev Runs only under `FOUNDRY_PROFILE=diff`. The history passed to the reference is what this test minted and
///      burned, not the hook's segments, so the reference shares nothing with `PositionLedger`.
contract LedgerDiffTest is Books {
    /// @notice Most blocks a scenario runs.
    uint256 internal constant MAX_BLOCKS = 6;
    /// @notice Half-width of the target position's range draw around price 1, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 8;
    /// @notice Largest target liquidity: small enough that the thin ask stays short, so blocks are surcharged.
    uint128 internal constant MAX_TARGET_LIQUIDITY = 1e24;

    /// @notice The target position's recorded history, as `block:liquidity` pairs for the reference.
    string internal history;

    /// @notice Registers the default 2% pool on `thinAsk` and rolls past the setup's young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
    }

    /// @notice Property D-05: over 2 to 6 blocks of surcharged ask swaps and bid swaps, with the target position added
    ///         at the start and possibly removed partway, its settled earnings equal the reference's.
    /// @dev Domain in `_scenario`. A removal inside the young window forfeits (SPEC 8.2), so the reference sees the
    ///      forfeited history and expects zero.
    function testDiff_D05_matchesReference(uint256 seed) public {
        (Position memory target, bytes32 key) = _scenario(seed);

        (uint256 e0, uint256 e1) = hook.settle(bookId, key, type(uint256).max);

        (uint256 r0, uint256 r1) =
            abi.decode(_ffi("reference/ffi_ledger.py", "e", _arg(target)), (uint256, uint256));
        assertEq(e0, r0, "token0 earnings != reference");
        assertEq(e1, r1, "token1 earnings != reference");
    }

    /// @notice Property E-02: over the same scenarios, the receipt's supplied bid and ask depth after settlement equal
    ///         the reference's contributions over the entries whose side's rate is positive.
    /// @dev Domain in `_scenario`.
    function testDiff_E02_suppliedMatchesReference(uint256 seed) public {
        (Position memory target, bytes32 key) = _scenario(seed);

        hook.settle(bookId, key, type(uint256).max);

        DepthReceipt memory r = hook.receiptOf(bookId, key);
        (uint256 sBid, uint256 sAsk) =
            abi.decode(_ffi("reference/ffi_ledger.py", "s", _arg(target)), (uint256, uint256));
        assertEq(r.suppliedBid, sBid, "supplied bid != reference");
        assertEq(r.suppliedAsk, sAsk, "supplied ask != reference");
    }

    /// @notice Builds one scenario: the target added, 2 to 6 blocks of swaps, the target possibly removed, and a final
    ///         block opened so the last block's entry exists.
    /// @dev Domain: target range of 1 to 8 spacings anywhere within 8 spacings of price 1; liquidity 1e18 to 1e24;
    ///      ask swaps 1e18 to 1e22 token1 and bid swaps 1e15 to 1e21 token0; the target removed in one drawn block or
    ///      kept to the end. Half the seeds age the target past `k` before any swap, so its removal is aged and the
    ///      history keeps what it earned; otherwise the removal is young (`MAX_BLOCKS < k`) and the recorded history is
    ///      the SPEC 8.2 forfeit: the target's liquidity is dropped from its add block on.
    /// @param seed The fuzz seed.
    /// @return target The target position.
    /// @return key Its v4 position key.
    function _scenario(uint256 seed) internal returns (Position memory target, bytes32 key) {
        int24 sp = DEFAULT_TICK_SPACING;
        int24 lower =
            int24(int256(bound(seed, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp - RANGE_SPACINGS * sp;
        int24 width = int24(int256(bound(seed >> 16, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
        uint128 liquidity = uint128(bound(seed >> 32, 1e18, MAX_TARGET_LIQUIDITY));
        uint256 blocks = bound(seed >> 160, 2, MAX_BLOCKS);
        uint256 removeAt = bound(seed >> 168, 0, blocks);
        bool aged = (seed >> 176) & 1 == 1;

        vm.roll(vm.getBlockNumber() + 1);
        uint256 addBlock = vm.getBlockNumber();
        _addPosition(lower, lower + width, liquidity);
        target = positions[positions.length - 1];
        _record(addBlock, target.liquidity);
        if (aged) vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS);
        for (uint256 i; i < blocks; i++) {
            vm.roll(vm.getBlockNumber() + 1);
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            _swap(bookKey, false, -int256(bound(r, 1e18, 1e22)));
            _swap(bookKey, true, -int256(bound(r >> 128, 1e15, 1e21)));
            if (i + 1 == removeAt) {
                _removePosition(positions.length - 1);
                if (aged) {
                    _record(vm.getBlockNumber(), 0);
                } else {
                    history = "";
                    _record(addBlock, 0);
                }
            }
        }
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, -1e15);

        key = V4Position.calculatePositionKey(
            address(posm), target.lower, target.upper, bytes32(target.tokenId)
        );
    }

    /// @notice Appends one `block:liquidity` pair to the target's history.
    /// @param blockNumber The block of the change.
    /// @param liquidity Liquidity after it.
    function _record(uint256 blockNumber, uint128 liquidity) internal {
        history = string.concat(history, vm.toString(blockNumber), ":", vm.toString(uint256(liquidity)), ";");
    }

    /// @notice The reference's argument: band, the target's ticks, every entry, and the target's history.
    /// @param target The target position.
    /// @return The argument string.
    function _arg(Position memory target) internal view returns (string memory) {
        string memory entries;
        uint256 n = hook.entryCount(bookId);
        for (uint256 i; i < n; i++) {
            Entry memory e = hook.entryAt(bookId, i);
            entries = string.concat(
                entries,
                vm.toString(uint256(e.blockNumber)),
                ":",
                vm.toString(uint256(e.sqrtPriceX96)),
                ":",
                vm.toString(e.wBid),
                ":",
                vm.toString(e.wAsk),
                ";"
            );
        }
        return string.concat(
            vm.toString(uint256(DEFAULT_BAND_BPS)),
            "|",
            vm.toString(int256(target.lower)),
            ":",
            vm.toString(int256(target.upper)),
            "|",
            entries,
            "|",
            history
        );
    }
}
