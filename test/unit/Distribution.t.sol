// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position as V4Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {ILowtide} from "../../src/interfaces/ILowtide.sol";
import {BandEdges} from "../../src/libraries/BandEdges.sol";
import {BandMeter} from "../../src/libraries/BandMeter.sol";
import {EntryLog} from "../../src/libraries/EntryLog.sol";
import {PositionLedger} from "../../src/libraries/PositionLedger.sol";
import {Entry, OpenState, Owed, RATE_SCALE} from "../../src/types/LowtideTypes.sol";
import {Books} from "../utils/Books.sol";
import {ClaimingRouter} from "../utils/ClaimingRouter.sol";
import {ReentrantToken} from "../utils/ReentrantToken.sol";

/// @title DistributionTest
/// @notice Properties D-03, D-04, D-05, D-06, D-07, S-03 and S-05 on the real PoolManager and PositionManager:
///         each closed surcharged block becomes an entry, positions present at its open earn pro rata to their
///         exact contribution, settlement pages without changing results, and only the owner claims (SPEC 7).
/// @dev The book is `thinAsk`, so ask-side swaps (token1 in) are surcharged and the ask position
///      `[0, BOOK_HALF_WIDTH)` is the one that earns. Expected entry rates and earnings are SPEC 3 step 1 and 7.1
///      written out with `FullMath`, on contributions from `BandMeter.contributionAt`: these tests check the entry
///      rate, the segment selection and the floor independently, while the contribution itself is proved by M-04 and
///      M-05 and checked against the independent Python reference by `testDiff_D05_matchesReference`.
contract DistributionTest is Books {
    using CurrencyLibrary for Currency;

    /// @notice Appendix B.3 surcharge, in base units.
    uint256 internal constant B3_SURCHARGE = 20;
    /// @notice Appendix B.3 depth, in base units.
    uint256 internal constant B3_DEPTH = 60_000;
    /// @notice Appendix B.3 contributions, in base units.
    uint256 internal constant B3_C1 = 40_000;
    /// @notice Appendix B.3 second contribution, in base units.
    uint256 internal constant B3_C2 = 20_000;
    /// @notice Size of a surcharged ask swap, in token1.
    int256 internal constant CHARGED_IN = -1e21;
    /// @notice Size of the bid probe that opens a block without a charge, in token0.
    int256 internal constant PROBE_IN = -1e15;
    /// @notice Index in `positions` of the thin ask position, the one that earns from ask entries.
    uint256 internal constant ASK_POSITION = 1;
    /// @notice Largest liquidity of the pro-rata fuzz's second ask position: the thin ask's depth plus its share stays
    ///         below the zero-rate depth, so the ask stays short.
    uint128 internal constant MAX_SECOND_LIQUIDITY = 1e24;
    /// @notice Liquidity of a direct-router position, in liquidity units: small enough that the thin ask stays short.
    uint128 internal constant DIRECT_LIQUIDITY = 1e24;
    /// @notice Salt of every direct-router position.
    bytes32 internal constant DIRECT_SALT = bytes32(uint256(7));
    /// @notice LP fee of the second pool on the same tokens, in pips.
    uint24 internal constant SECOND_POOL_FEE = 500;
    /// @notice A direct liquidity router: positions it adds have the router as their sender.
    PoolModifyLiquidityTest internal lpRouter;
    /// @notice Most entries a paging fuzz builds.
    uint256 internal constant MAX_PAGING_ENTRIES = 6;

    /// @notice Registers the default 2% pool on `thinAsk` and rolls past the setup's young window.
    function setUp() public override {
        super.setUp();
        _newRegisteredPool(DEFAULT_BAND_BPS, DEFAULT_TICK_SPACING, SQRT_PRICE_1_1);
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
        lpRouter = new PoolModifyLiquidityTest(manager);
        token0.approve(address(lpRouter), type(uint256).max);
        token1.approve(address(lpRouter), type(uint256).max);
    }

    // ------------------------------------------------------------------------------------------------ Appendix B.3

    /// @notice Property D-04, Appendix B.3: surcharge 20 over depth 60,000 pays contributions 40,000 and 20,000 13 and
    ///         6, leaving dust 1.
    function test_D04_appendixB3Distribution() public pure {
        uint256 w = EntryLog.entryRate(B3_SURCHARGE, B3_DEPTH);

        uint256 e1 = PositionLedger.earning(B3_C1, w);
        uint256 e2 = PositionLedger.earning(B3_C2, w);

        assertEq(w, B3_SURCHARGE * RATE_SCALE / B3_DEPTH, "w = floor(S * 2^96 / D)");
        assertEq(e1, 13, "B.3 first earning");
        assertEq(e2, 6, "B.3 second earning");
        assertEq(B3_SURCHARGE - e1 - e2, 1, "B.3 dust");
    }

    // ------------------------------------------------------------------------------------------------ D-05

    /// @notice Property D-05, SPEC 3 step 1: the next block's open closes a surcharged block into an entry with
    ///         `w = floor(S * 2^96 / D)` on the charged side, and the ask position's settled earnings are
    ///         `floor(c * w / 2^96)`.
    function test_D05_closeAppendsEntryAndSettles() public {
        (uint256 fee, OpenState memory charged) = _surchargedBlock();

        _closeWithProbe();

        assertEq(hook.entryCount(bookId), 1, "one entry");
        Entry memory e = hook.entryAt(bookId, 0);
        assertEq(e.blockNumber, charged.blockNumber, "entry block");
        assertEq(e.sqrtPriceX96, charged.sqrtPriceX96, "entry price");
        assertEq(e.wAsk, FullMath.mulDiv(fee, RATE_SCALE, charged.depthAsk), "w_ask");
        assertEq(e.wBid, 0, "w_bid");
        (uint256 earned0, uint256 earned1) = hook.settle(bookId, _key(ASK_POSITION), type(uint256).max);
        assertEq(earned0, 0, "no bid earnings");
        assertEq(earned1, _specEarning(ASK_POSITION, e), "ask earnings");
        assertGt(earned1, 0, "premise: the ask position earns");
        assertLe(earned1, fee, "earnings never exceed the surcharge");
    }

    // ------------------------------------------------------------------------------------------------ D-03

    /// @notice Property D-03: liquidity added, used and removed within the surcharged block earns nothing from it,
    ///         while the aged ask position does.
    function test_D03_jitEarnsNothing() public {
        vm.roll(vm.getBlockNumber() + 1);
        _addPosition(0, BOOK_HALF_WIDTH, DEPTH_UNIT);
        uint256 jit = positions.length - 1;
        bytes32 jitKey = _key(jit);
        _swap(bookKey, false, CHARGED_IN);
        _removePosition(jit);

        _closeWithProbe();

        (uint256 jit0, uint256 jit1) = hook.settle(bookId, jitKey, type(uint256).max);
        (, uint256 aged1) = hook.settle(bookId, _key(ASK_POSITION), type(uint256).max);
        assertEq(jit0 + jit1, 0, "same-block liquidity earns nothing");
        assertGt(aged1, 0, "aged liquidity earns");
    }

    // ------------------------------------------------------------------------------------------------ D-04

    /// @notice Property D-04: two positions present at an open, on the same range, earn in the ratio of their
    ///         liquidity: each earns exactly `floor(c_i * w / 2^96)`.
    /// @dev Domain: the second position's liquidity in [1e18, 1e24] on the ask range `[0, BOOK_HALF_WIDTH)`, which
    ///      keeps the ask short so the block is surcharged.
    function testFuzz_D04_proRata(uint128 liquidity) public {
        liquidity = uint128(bound(liquidity, 1e18, MAX_SECOND_LIQUIDITY));
        _addPosition(0, BOOK_HALF_WIDTH, liquidity);
        uint256 second = positions.length - 1;
        vm.roll(vm.getBlockNumber() + 1);
        (uint256 fee,) = _surchargedBlockNoRoll();

        _closeWithProbe();

        Entry memory e = hook.entryAt(bookId, 0);
        (, uint256 a) = hook.settle(bookId, _key(ASK_POSITION), type(uint256).max);
        (, uint256 b) = hook.settle(bookId, _key(second), type(uint256).max);
        assertEq(a, _specEarning(ASK_POSITION, e), "first earns floor(c * w / Q)");
        assertEq(b, _specEarning(second, e), "second earns floor(c * w / Q)");
        assertLe(a + b, fee, "sum within the surcharge");
    }

    // ------------------------------------------------------------------------------------------------ D-06

    /// @notice Property D-06: settling in any sequence of page sizes credits exactly what one full settlement does.
    /// @dev Domain: 1 to 6 surcharged blocks, each closed into an entry; page sizes from 1 to 3 drawn from the seed.
    function testFuzz_D06_pagingInvariant(uint256 seed) public {
        uint256 n = bound(seed, 1, MAX_PAGING_ENTRIES);
        for (uint256 i; i < n; i++) {
            _surchargedBlock();
        }
        _closeWithProbe();
        bytes32 key = _key(ASK_POSITION);
        uint256 snap = vm.snapshotState();
        (, uint256 whole) = hook.settle(bookId, key, type(uint256).max);
        vm.revertToState(snap);

        uint256 paged;
        for (uint256 i; i < n; i++) {
            uint256 page = (uint256(keccak256(abi.encode(seed, i))) % 3) + 1;
            (, uint256 got) = hook.settle(bookId, key, page);
            paged += got;
        }

        assertEq(hook.entryCount(bookId), n, "premise: one entry per surcharged block");
        assertEq(paged, whole, "paging changes nothing");
        (, uint256 cursor,) = hook.positionOf(bookId, key);
        assertEq(cursor, n, "cursor at the end");
    }

    // ------------------------------------------------------------------------------------------------ D-07

    /// @notice Property D-07: adds and removals succeed with entries left unsettled, and settlement afterwards still
    ///         credits every entry.
    function test_D07_changesNeverWaitForSettlement() public {
        for (uint256 i; i < MAX_PAGING_ENTRIES; i++) {
            _surchargedBlock();
        }
        _closeWithProbe();

        _addPosition(0, BOOK_HALF_WIDTH, DEPTH_UNIT);
        _removePosition(positions.length - 1);

        (, uint256 cursor,) = hook.positionOf(bookId, _key(ASK_POSITION));
        assertEq(cursor, 0, "nothing settled yet");
        (, uint256 earned1) = hook.settle(bookId, _key(ASK_POSITION), type(uint256).max);
        assertGt(earned1, 0, "every entry still credits");
    }

    // ------------------------------------------------------------------------------------------------ claims

    /// @notice Property S-03: only the PositionManager NFT owner claims a PositionManager position, wherever the NFT
    ///         has moved; anyone else reverts with `NotPositionOwner`; the owner receives exactly what it is owed and
    ///         the hook's claims fall by the same amount.
    /// @dev Domain: any stranger address other than the new owner and the PositionManager.
    function testFuzz_S03_onlyOwnerClaims(address stranger) public {
        address owner = makeAddr("owner");
        vm.assume(stranger != owner && stranger != address(posm) && stranger != address(0));
        (uint256 fee,) = _surchargedBlock();
        _closeWithProbe();
        bytes32 key = _key(ASK_POSITION);
        IERC721(address(posm)).transferFrom(address(this), owner, positions[ASK_POSITION].tokenId);
        uint256 claimsBefore = manager.balanceOf(address(hook), bookKey.currency1.toId());

        vm.prank(stranger);
        vm.expectRevert(ILowtide.NotPositionOwner.selector);
        hook.claim(bookId, key, stranger, type(uint256).max);
        vm.expectRevert(ILowtide.NotPositionOwner.selector);
        hook.claim(bookId, key, address(this), type(uint256).max);
        vm.prank(owner);
        (, uint256 paid1) = hook.claim(bookId, key, owner, type(uint256).max);

        assertGt(paid1, 0, "premise: something to claim");
        assertLe(paid1, fee, "never more than collected");
        assertEq(bookKey.currency1.balanceOf(owner), paid1, "owner receives what is owed");
        assertEq(
            claimsBefore - manager.balanceOf(address(hook), bookKey.currency1.toId()), paid1, "claims burned"
        );
        (,, Owed memory owed) = hook.positionOf(bookId, key);
        assertEq(owed.owed0 + owed.owed1, 0, "owed cleared");
    }

    /// @notice Property S-05: `unlockCallback` accepts only the PoolManager.
    function test_S05_unlockCallbackOnlyPoolManager() public {
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.unlockCallback("");
    }

    /// @notice Property S-03: a position added directly through a router belongs to that router, its sender; a
    ///         `hookData` naming someone else changes nothing, and that someone cannot claim.
    function test_S03_directSenderOwnsItsPosition() public {
        address named = makeAddr("named");
        vm.roll(vm.getBlockNumber() + 1);
        bytes32 key =
            _addDirect(bookKey, 0, BOOK_HALF_WIDTH, int256(uint256(DIRECT_LIQUIDITY)), abi.encode(named));
        _surchargedBlock();
        _closeWithProbe();

        vm.prank(named);
        vm.expectRevert(ILowtide.NotPositionOwner.selector);
        hook.claim(bookId, key, named, type(uint256).max);
        vm.prank(address(lpRouter));
        (, uint256 paid1) = hook.claim(bookId, key, address(lpRouter), type(uint256).max);

        assertGt(paid1, 0, "the sender claims its earnings");
    }

    /// @notice Property S-03 with SPEC 7.3: the same sender, ticks and salt in two pools are two positions; earnings in
    ///         one never appear in the other.
    function test_S03_sameKeyTwoPoolsAreTwoPositions() public {
        PoolKey memory first = bookKey;
        PoolKey memory second = _newSecondKey();
        vm.roll(vm.getBlockNumber() + 1);
        bytes32 key = _addDirect(first, 0, BOOK_HALF_WIDTH, int256(uint256(DIRECT_LIQUIDITY)), "");
        bytes32 sameKey = _addDirect(second, 0, BOOK_HALF_WIDTH, int256(uint256(DIRECT_LIQUIDITY)), "");
        _surchargedBlock();
        _closeWithProbe();

        (, uint256 inFirst) = hook.settle(first.toId(), key, type(uint256).max);
        (, uint256 inSecond) = hook.settle(second.toId(), sameKey, type(uint256).max);

        assertEq(key, sameKey, "premise: one v4 position key");
        assertGt(inFirst, 0, "earned in the surcharged pool");
        assertEq(inSecond, 0, "nothing in the other pool");
    }

    /// @notice Property S-03 with SPEC 7.4: an owner that is itself inside a PoolManager unlock (a router claiming
    ///         before it burns, in one flow) can claim; the hook pays in place instead of unlocking again.
    function test_S03_claimInsideUnlock() public {
        ClaimingRouter router = new ClaimingRouter(manager);
        _surchargedBlock();
        _closeWithProbe();
        IERC721(address(posm)).transferFrom(address(this), address(router), positions[ASK_POSITION].tokenId);

        (, uint256 paid1) = router.claimInsideUnlock(hook, bookId, _key(ASK_POSITION));

        assertGt(paid1, 0, "paid inside the caller's unlock");
        assertEq(bookKey.currency1.balanceOf(address(router)), paid1, "the router receives it");
    }

    /// @notice Property D-06 across segments: with liquidity rising, falling to zero and coming back between
    ///         surcharged blocks, settling one entry at a time credits exactly what one full settlement does, and
    ///         blocks where the position was absent at the open credit nothing.
    function test_D06_pagingAcrossSegments() public {
        // Half the direct size per add, so the position at its largest (two adds) still leaves the ask short.
        int256 l = int256(uint256(DIRECT_LIQUIDITY / 2));
        vm.roll(vm.getBlockNumber() + 1);
        bytes32 key = _addDirect(bookKey, 0, BOOK_HALF_WIDTH, l, "");
        _surchargedBlock();
        _addDirect(bookKey, 0, BOOK_HALF_WIDTH, l, "");
        _surchargedBlock();
        _addDirect(bookKey, 0, BOOK_HALF_WIDTH, -2 * l, "");
        _surchargedBlock();
        _surchargedBlock();
        _addDirect(bookKey, 0, BOOK_HALF_WIDTH, l, "");
        _surchargedBlock();
        _closeWithProbe();
        uint256 n = hook.entryCount(bookId);
        uint256 snap = vm.snapshotState();
        (, uint256 whole) = hook.settle(bookId, key, type(uint256).max);
        vm.revertToState(snap);

        uint256 paged;
        for (uint256 i; i < n; i++) {
            (, uint256 got) = hook.settle(bookId, key, 1);
            paged += got;
        }

        assertGe(n, 5, "premise: one entry per surcharged block");
        assertGt(whole, 0, "premise: the position earns");
        assertEq(paged, whole, "page size 1 across segments changes nothing");
    }

    /// @notice Property S-05: `claim` cannot be re-entered: a token that calls `claim` again from inside the payout
    ///         transfer is refused with `ReentrancyGuardReentrantCall`, and the outer claim pays once.
    function test_S05_claimNonReentrant() public {
        ReentrantToken token = _newReentrantPool();
        _surchargedBlock();
        _closeWithProbe();
        bytes32 key = _key(ASK_POSITION);
        token.arm(
            address(hook), abi.encodeCall(ILowtide.claim, (bookId, key, address(this), type(uint256).max))
        );

        (, uint256 paid1) = hook.claim(bookId, key, address(this), type(uint256).max);

        assertGt(paid1, 0, "premise: the outer claim pays");
        assertTrue(token.reentryAttempted(), "premise: the payout transfer re-entered");
        assertFalse(token.reentrySucceeded(), "the re-entry is refused");
        assertEq(
            bytes4(token.reentryError()),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
            "refused by the reentrancy guard"
        );
    }

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice Adds or removes liquidity directly through `lpRouter`, so the hook sees the router as the sender.
    /// @param poolKey The pool.
    /// @param lower Lower tick.
    /// @param upper Upper tick.
    /// @param delta Liquidity change.
    /// @param hookData Hook data, which must never change identity (S-03).
    /// @return key The v4 position key, with the router as owner and `DIRECT_SALT`.
    function _addDirect(PoolKey memory poolKey, int24 lower, int24 upper, int256 delta, bytes memory hookData)
        internal
        returns (bytes32 key)
    {
        lpRouter.modifyLiquidity(
            poolKey,
            ModifyLiquidityParams({
                tickLower: lower, tickUpper: upper, liquidityDelta: delta, salt: DIRECT_SALT
            }),
            hookData
        );
        key = V4Position.calculatePositionKey(address(lpRouter), lower, upper, DIRECT_SALT);
    }

    /// @notice Registers a second key on the same tokens (another LP fee) with the default config and a `thinAsk`
    ///         book, leaving the current book as it was.
    /// @return second The second key.
    function _newSecondKey() internal returns (PoolKey memory second) {
        second = bookKey;
        second.fee = SECOND_POOL_FEE;
        hook.createPool(second, SQRT_PRICE_1_1, _defaultConfig());
    }

    /// @notice Opens a new block with a surcharged ask swap.
    /// @return fee The fee collected, in token1.
    /// @return o The block's open.
    function _surchargedBlock() internal returns (uint256 fee, OpenState memory o) {
        vm.roll(vm.getBlockNumber() + 1);
        (fee, o) = _surchargedBlockNoRoll();
    }

    /// @notice A surcharged ask swap in the current block.
    /// @return fee The fee collected, in token1.
    /// @return o The block's open.
    function _surchargedBlockNoRoll() internal returns (uint256 fee, OpenState memory o) {
        uint256 before = manager.balanceOf(address(hook), bookKey.currency1.toId());
        _swap(bookKey, false, CHARGED_IN);
        fee = manager.balanceOf(address(hook), bookKey.currency1.toId()) - before;
        o = hook.openOf(bookId);
        assertGt(fee, 0, "premise: the ask swap is surcharged");
    }

    /// @notice Opens the next block with a tiny bid swap, which closes the previous block.
    function _closeWithProbe() internal {
        vm.roll(vm.getBlockNumber() + 1);
        _swap(bookKey, true, PROBE_IN);
    }

    /// @notice The v4 position key of a recorded PositionManager position.
    /// @param index Index into `positions`.
    /// @return The key.
    function _key(uint256 index) internal view returns (bytes32) {
        Position memory p = positions[index];
        return V4Position.calculatePositionKey(address(posm), p.lower, p.upper, bytes32(p.tokenId));
    }

    /// @notice SPEC 7.1 written out for a recorded position and an ask entry: `floor(c * w_ask / 2^96)`.
    /// @param index Index into `positions`.
    /// @param e The entry.
    /// @return Earnings, in token1.
    function _specEarning(uint256 index, Entry memory e) internal view returns (uint256) {
        Position memory p = positions[index];
        (, uint160 eAsk) = BandEdges._bandEdges(e.sqrtPriceX96, DEFAULT_BAND_BPS);
        uint256 c = BandMeter.contributionAt(
            p.liquidity,
            TickMath.getSqrtPriceAtTick(p.lower),
            TickMath.getSqrtPriceAtTick(p.upper),
            e.sqrtPriceX96,
            eAsk
        );
        return FullMath.mulDiv(c, e.wAsk, RATE_SCALE);
    }

    /// @notice Registers a pool whose currency1 is a `ReentrantToken`, with the `thinAsk` book, past the young window.
    /// @return token The reentrant currency1.
    function _newReentrantPool() internal returns (ReentrantToken token) {
        token = new ReentrantToken();
        while (address(token) < address(token0)) {
            token = new ReentrantToken();
        }
        _fundBookToken(token);
        bookKey = PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token)),
            fee: DEFAULT_LP_FEE,
            tickSpacing: DEFAULT_TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        hook.createPool(bookKey, SQRT_PRICE_1_1, _defaultConfig());
        bookId = bookKey.toId();
        delete positions;
        _thinAsk();
        vm.roll(vm.getBlockNumber() + DEFAULT_MIN_STAY_BLOCKS + 1);
    }
}
