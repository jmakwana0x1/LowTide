// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IDepthReceipt} from "../interfaces/IDepthReceipt.sol";
import {Receipt} from "../types/LowtideTypes.sol";

/// @title ReceiptGatedIncentives
/// @notice Pays a position's owner for the depth it supplied to one LOWTIDE pool over a window, from a sponsor's budget,
///         and pays nothing for a window in which the position refunded, forfeited, withdrew during a shortfall, or
///         exited young (SPEC 10, property E-04).
/// @dev Touches LOWTIDE only through `IDepthReceipt`: it settles a position (permissionless), then reads its receipt,
///      owner and age. Every receipt field only grows (E-01), so the deltas between two settled snapshots are exactly
///      what happened in the window. A claim is refused while the position holds young liquidity, so depth that could
///      still exit young is never paid. `register` and `claimIncentive` are non-reentrant: each settles through the
///      receipt provider before it writes the window (SPEC 10). The contract holds the budget token and nothing else.
contract ReceiptGatedIncentives is ReentrancyGuardTransient {
    /// @notice Fixed-point scale of the payout rates: budget-token units per `RATE_UNIT` units of supplied depth.
    uint256 public constant RATE_UNIT = 1e18;
    /// @notice Largest window, in blocks (SPEC 10).
    uint256 public constant MAX_WINDOW_BLOCKS = 1 << 32;
    /// @notice Largest rate, in budget-token units per `RATE_UNIT`: with supplied depth deltas below `2^128`, every
    ///         payout product fits 256 bits (SPEC 10).
    uint256 public constant MAX_RATE = 1 << 128;

    /// @notice The LOWTIDE hook, as its receipt interface.
    IDepthReceipt public immutable receipts;
    /// @notice The pool whose depth this program pays for.
    PoolId public immutable poolId;
    /// @notice The budget token.
    address public immutable token;
    /// @notice Budget-token units paid per `RATE_UNIT` of supplied bid depth (token0).
    uint256 public immutable ratePerBidDepth;
    /// @notice Budget-token units paid per `RATE_UNIT` of supplied ask depth (token1).
    uint256 public immutable ratePerAskDepth;
    /// @notice Blocks a window must last before it can be claimed.
    uint256 public immutable windowBlocks;

    /// @notice A registered position's current window.
    /// @param startBlock Block the window started, in blocks; zero when none.
    /// @param snapshot The position's settled receipt at the window's start.
    struct Registration {
        uint64 startBlock;
        Receipt snapshot;
    }

    /// @notice Budget left to pay, in budget-token units.
    uint256 public budget;
    /// @notice Each registered position's current window, by v4 position key.
    mapping(bytes32 positionKey => Registration registration) internal _registrations;

    /// @notice Emitted when the budget is funded.
    /// @param funder Who funded it.
    /// @param amount The amount credited, in budget-token units: what the contract received.
    event Funded(address indexed funder, uint256 amount);

    /// @notice Emitted when a position starts a window.
    /// @param positionKey The v4 position key.
    /// @param owner The position's owner.
    /// @param startBlock The window's first block.
    event Registered(bytes32 indexed positionKey, address indexed owner, uint256 startBlock);

    /// @notice Emitted when a window is claimed and the next one starts.
    /// @param positionKey The v4 position key.
    /// @param owner The position's owner, who was paid.
    /// @param amount The amount paid, in budget-token units; zero when voided or the budget is spent.
    /// @param voided True when the window showed a refund, a forfeit, a shortfall withdrawal or a young exit.
    event IncentivePaid(bytes32 indexed positionKey, address indexed owner, uint256 amount, bool voided);

    /// @notice The caller is not the position's owner, as `IDepthReceipt.ownerOf` reports it.
    error NotPositionOwner();
    /// @notice The position still has unsettled entries after settling up to the caller's `maxEntries`.
    error PositionNotSettled();
    /// @notice The position holds liquidity younger than `k`, which could still exit young.
    error PositionYoung();
    /// @notice The position has no window registered.
    error NoWindow();
    /// @notice The window has not lasted `windowBlocks` yet.
    /// @param endBlock The first block the window can be claimed in.
    error WindowOpen(uint256 endBlock);
    /// @notice `windowBlocks` exceeds `MAX_WINDOW_BLOCKS`.
    error WindowTooLong();
    /// @notice A rate exceeds `MAX_RATE`.
    error RateTooHigh();

    /// @notice Deploys an incentive program for one pool and one budget token.
    /// @param receipts_ The LOWTIDE hook, as its receipt interface.
    /// @param poolId_ The pool.
    /// @param token_ The budget token.
    /// @param ratePerBidDepth_ Budget-token units per `RATE_UNIT` of supplied bid depth, at most `MAX_RATE`.
    /// @param ratePerAskDepth_ Budget-token units per `RATE_UNIT` of supplied ask depth, at most `MAX_RATE`.
    /// @param windowBlocks_ Blocks a window must last, at most `MAX_WINDOW_BLOCKS`.
    constructor(
        IDepthReceipt receipts_,
        PoolId poolId_,
        address token_,
        uint256 ratePerBidDepth_,
        uint256 ratePerAskDepth_,
        uint256 windowBlocks_
    ) {
        if (windowBlocks_ > MAX_WINDOW_BLOCKS) revert WindowTooLong();
        if (ratePerBidDepth_ > MAX_RATE || ratePerAskDepth_ > MAX_RATE) revert RateTooHigh();
        receipts = receipts_;
        poolId = poolId_;
        token = token_;
        ratePerBidDepth = ratePerBidDepth_;
        ratePerAskDepth = ratePerAskDepth_;
        windowBlocks = windowBlocks_;
    }

    /// @notice Adds to the budget from the caller, crediting what the contract actually received.
    /// @dev SPEC 10. The balance difference is credited, so a token that takes a fee on transfer never leaves the budget
    ///      above the balance that backs it.
    /// @param amount The amount to pull, in budget-token units.
    function fund(uint256 amount) external {
        uint256 before = SafeTransferLib.balanceOf(token, address(this));
        // External call: pulls the sponsor's tokens; the budget is credited from the balance after it.
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), amount);
        uint256 received = SafeTransferLib.balanceOf(token, address(this)) - before;
        budget += received;
        emit Funded(msg.sender, received);
    }

    /// @notice Starts a window for a position, by its owner, from a snapshot of its settled receipt.
    /// @dev SPEC 10: settles the position first (up to `maxEntries`), so the snapshot is complete (SPEC 9).
    /// @param positionKey The v4 position key.
    /// @param maxEntries Most entries to settle, in entries.
    function register(bytes32 positionKey, uint256 maxEntries) external nonReentrant {
        Receipt memory r = _settledReceiptOf(positionKey, maxEntries);
        Registration storage reg = _registrations[positionKey];
        // block.number < 2^64 on every chain this program targets.
        // forge-lint: disable-next-line(unsafe-typecast)
        (reg.startBlock, reg.snapshot) = (uint64(block.number), r);
        emit Registered(positionKey, msg.sender, block.number);
    }

    /// @notice Pays a window's incentive to a position's owner and starts the next window.
    /// @dev SPEC 10: settles the position itself, refuses while it holds young liquidity, and pays
    ///      `floor(ratePerBidDepth * dSuppliedBid / 1e18) + floor(ratePerAskDepth * dSuppliedAsk / 1e18)`, each side
    ///      rounding down (SPEC 13, "Incentive payout") and saturating at the budget, the sum capped by it; zero when the
    ///      window shows any refund, any forfeit, any shortfall withdrawal or any young exit. State is written before the
    ///      transfer.
    /// @param positionKey The v4 position key.
    /// @param maxEntries Most entries to settle, in entries.
    /// @return amount The amount paid, in budget-token units.
    // The only path left is the view `registrationOf`, read-only; both writers are nonReentrant (docs/STATIC_ANALYSIS.md).
    // slither-disable-next-line reentrancy-no-eth
    function claimIncentive(bytes32 positionKey, uint256 maxEntries)
        external
        nonReentrant
        returns (uint256 amount)
    {
        Registration storage reg = _registrations[positionKey];
        uint256 start = reg.startBlock;
        if (start == 0) revert NoWindow();
        // start < 2^64 and windowBlocks <= 2^32, so the sum cannot overflow.
        if (block.number < start + windowBlocks) revert WindowOpen(start + windowBlocks);
        Receipt memory r = _settledReceiptOf(positionKey, maxEntries);
        if (receipts.hasYoungLots(poolId, positionKey)) revert PositionYoung();
        Receipt memory s = reg.snapshot;
        bool voided = _voided(s, r);
        if (!voided) {
            uint256 left = budget;
            amount = _side(ratePerBidDepth, r.suppliedBid - s.suppliedBid, left)
                + _side(ratePerAskDepth, r.suppliedAsk - s.suppliedAsk, left);
            if (amount > left) amount = left;
            budget = left - amount;
        }
        // block.number < 2^64 on every chain this program targets.
        // forge-lint: disable-next-line(unsafe-typecast)
        (reg.startBlock, reg.snapshot) = (uint64(block.number), r);
        // External call last: the budget and the next window are already written.
        if (amount != 0) SafeTransferLib.safeTransfer(token, msg.sender, amount);
        emit IncentivePaid(positionKey, msg.sender, amount, voided);
    }

    /// @notice A position's current window.
    /// @param positionKey The v4 position key.
    /// @return The registration; a zero `startBlock` means none.
    function registrationOf(bytes32 positionKey) external view returns (Registration memory) {
        return _registrations[positionKey];
    }

    /// @notice Settles a position the caller owns and returns its settled receipt.
    /// @dev Reverts unless the caller is the owner `IDepthReceipt.ownerOf` reports and, after settling up to
    ///      `maxEntries`, the position is settled, so every snapshot is a complete reading (SPEC 9). Settling here
    ///      means no swap between an owner's separate `settle` and this call can make it revert.
    /// @param positionKey The v4 position key.
    /// @param maxEntries Most entries to settle, in entries.
    /// @return r The receipt.
    // slither-disable-next-line unused-return
    function _settledReceiptOf(bytes32 positionKey, uint256 maxEntries) internal returns (Receipt memory r) {
        if (receipts.ownerOf(poolId, positionKey) != msg.sender) revert NotPositionOwner();
        // External call: the hook's permissionless settle, which credits the position and calls back nothing here.
        receipts.settle(poolId, positionKey, maxEntries);
        if (!receipts.isSettled(poolId, positionKey)) revert PositionNotSettled();
        r = receipts.receiptOf(poolId, positionKey);
    }

    /// @notice Whether a window disqualifies its incentive: any refund, forfeit, shortfall withdrawal or young exit in it.
    /// @dev A young exit voids the window even when its forfeit and refund floor to zero (SPEC 10).
    /// @param s The snapshot at the window's start.
    /// @param r The receipt at its end.
    /// @return True when the window pays nothing.
    function _voided(Receipt memory s, Receipt memory r) internal pure returns (bool) {
        return r.refunded0 != s.refunded0 || r.refunded1 != s.refunded1 || r.forfeited0 != s.forfeited0
            || r.forfeited1 != s.forfeited1 || r.withdrawnInShortfallBid != s.withdrawnInShortfallBid
            || r.withdrawnInShortfallAsk != s.withdrawnInShortfallAsk || r.youngExits != s.youngExits;
    }

    /// @notice One side's incentive: `floor(rate * depth / RATE_UNIT)`, saturating at `cap`.
    /// @dev Rounds down (SPEC 13, "Incentive payout"). `rate <= MAX_RATE = 2^128` and the depth delta of a `uint128`
    ///      receipt field is below `2^128`, so the product fits 256 bits and `mulDiv` never reverts.
    /// @param rate Budget-token units per `RATE_UNIT` of depth.
    /// @param depth Supplied depth in the window, in the side's currency.
    /// @param cap The remaining budget.
    /// @return The side's amount, in budget-token units.
    function _side(uint256 rate, uint256 depth, uint256 cap) internal pure returns (uint256) {
        // Rounds down (SPEC 13, "Incentive payout").
        uint256 v = FixedPointMathLib.mulDiv(rate, depth, RATE_UNIT);
        return v < cap ? v : cap;
    }
}
