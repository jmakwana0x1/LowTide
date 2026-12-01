// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

import {BlockRecord} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";

/// @title GhostDiffTest
/// @notice Property X-07 against the independent reference: the `Yhat` an open stores in its ring record equals
///         `reference/depth_reference.py`'s `ghost_walk` over the same pool book and the young lots the test added.
/// @dev Runs only under `FOUNDRY_PROFILE=diff`. The young state passed to the reference is what this test minted (its
///      ranges and liquidity), not the hook's ghost book, so the reference shares nothing with `GhostBook`.
contract GhostDiffTest is Books {
    using StateLibrary for IPoolManager;

    /// @notice Most young positions a scenario adds.
    uint256 internal constant MAX_YOUNG = 6;
    /// @notice Half-width of the range draw around price 1, in tick spacings.
    int24 internal constant RANGE_SPACINGS = 8;

    /// @notice Registers the default 2% pool on `thinAsk` and rolls past the setup's young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
    }

    /// @notice Property X-07: with 1 to 6 young positions anywhere within 8 spacings of price 1, the next open's
    ///         `Yhat` on both sides equals the reference ghost walk.
    /// @dev Domain: ranges of 1 to 8 spacings, liquidity 1e18 to 1e24, all added in one block; the next block opens
    ///      with a bid probe after the book and young lots are captured, so the reference sees the open's state.
    /// @param seed The scenario.
    function testDiff_X07_yhatMatchesReference(uint256 seed) public {
        uint256 first = positions.length;
        uint256 n = bound(seed, 1, MAX_YOUNG);
        vm.roll(vm.getBlockNumber() + 1);
        for (uint256 i; i < n; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            int24 sp = DEFAULT_TICK_SPACING;
            int24 lower =
                int24(int256(bound(r, 0, uint256(int256(2 * RANGE_SPACINGS))))) * sp - RANGE_SPACINGS * sp;
            int24 width = int24(int256(bound(r >> 16, 1, uint256(int256(RANGE_SPACINGS))))) * sp;
            _addPosition(lower, lower + width, uint128(bound(r >> 32, 1e18, 1e24)));
        }
        vm.roll(vm.getBlockNumber() + 1);
        (uint160 eBid, uint160 eAsk) = _edges(DEFAULT_BAND_BPS);
        string memory young = _youngArg(first);
        string memory bidBook = _bookArg(eBid);
        string memory askBook = _bookArg(eAsk);

        _swap(bookKey, true, -1e15);

        BlockRecord memory rec = hook.blockRecordOf(bookId, vm.getBlockNumber());
        (uint256 yBid,) = abi.decode(_ffi("reference/ffi_ghost.py", young, bidBook), (uint256, uint256));
        (uint256 yAsk,) = abi.decode(_ffi("reference/ffi_ghost.py", young, askBook), (uint256, uint256));
        assertEq(rec.blockNumber, vm.getBlockNumber(), "premise: the ring is active");
        assertEq(rec.youngBid, yBid, "X-07: bid Yhat != reference ghost walk");
        assertEq(rec.youngAsk, yAsk, "X-07: ask Yhat != reference ghost walk");
    }

    /// @notice The young lots in `reference/ffi_ghost.py` format: the liquidity active at the current tick, then each
    ///         young position's `+L` at its lower tick and `-L` at its upper tick.
    /// @param first Index of the first young position in `positions`.
    /// @return s "active;tick:net;..." for the positions from `first` on.
    function _youngArg(uint256 first) internal view returns (string memory s) {
        (, int24 tick,,) = manager.getSlot0(bookId);
        uint256 active;
        string memory nets;
        for (uint256 i = first; i < positions.length; i++) {
            Position memory p = positions[i];
            if (p.lower <= tick && tick < p.upper) active += p.liquidity;
            nets = string.concat(
                nets,
                ";",
                vm.toString(int256(p.lower)),
                ":",
                vm.toString(uint256(p.liquidity)),
                ";",
                vm.toString(int256(p.upper)),
                ":-",
                vm.toString(uint256(p.liquidity))
            );
        }
        s = string.concat(vm.toString(active), nets);
    }
}
