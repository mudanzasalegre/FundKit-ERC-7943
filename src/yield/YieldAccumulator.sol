// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math512} from "../libraries/Math512.sol";

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IYieldModule} from "../interfaces/fundkit/IYieldModule.sol";

/// @notice Minimal ERC20-like interface used by YieldAccumulator (reward token + share token reads).
interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address owner, address to, uint256 amount) external returns (bool);
    function totalSupply() external view returns (uint256);
    function canSend(address account) external view returns (bool);
    function canReceive(address account) external view returns (bool);
}

/// @notice YieldAccumulator (gas-friendly) for ERC7943-FundKit.
/// @dev
/// - Rewards distributed pro-rata to ShareToken holders using accRewardPerShare.
/// - Hook order assumption: hooks are called AFTER balances/supply are updated.
/// - Supports:
///   - notifyReward(): pull rewardToken via transferFrom
///   - syncRewards(): account any newly arrived rewardToken (direct transfers)
///
/// Reward token:
/// - ERC20-like, configurable at init (can be settlementAsset).
///
/// IMPORTANT: Conforms to frozen interface IYieldModule:
/// - claim(address receiver)
/// - pending(address account)
contract YieldAccumulator is IYieldModule {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error YieldAccumulator_AlreadyInitialized();
    error YieldAccumulator_InvalidAddress();
    error YieldAccumulator_InvalidParam();
    error YieldAccumulator_Paused();
    error YieldAccumulator_InsufficientRewards(uint256 needed, uint256 available);

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);

    event Paused(bool paused);
    event RewardTokenSet(address indexed oldToken, address indexed newToken);

    event RewardsNotified(
        address indexed caller,
        uint256 added,
        uint256 undistributedCarried,
        uint256 newAccRewardPerShare,
        uint256 totalSupply,
        bytes32 ref
    );

    event RewardsSynced(
        address indexed caller, uint256 added, uint256 newAccRewardPerShare, uint256 totalSupply, bytes32 ref
    );

    event Claimed(address indexed account, address indexed to, uint256 amount);

    // ─────────────────────────────────────────────────────────────────────────────
    // Reentrancy guard shared by token interactions and accounting hooks
    // ─────────────────────────────────────────────────────────────────────────────
    uint256 private _locked = 1;
    modifier nonReentrant() {
        if (_locked != 1) revert FundKitErrors.FundKit_NotAuthorized();
        _locked = 2;
        _;
        _locked = 1;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership / operators
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Wiring / config
    // ─────────────────────────────────────────────────────────────────────────────
    address public immutable shareToken; // CompliantFundShare address
    address public rewardToken; // ERC20 reward token (can be settlementAsset)
    bool public paused;

    // ─────────────────────────────────────────────────────────────────────────────
    // Accounting
    // ─────────────────────────────────────────────────────────────────────────────
    uint256 public constant ACC_SCALE = 1e36;

    /// @notice Accumulated rewards per share (scaled by ACC_SCALE).
    uint256 public accRewardPerShare;

    /// @notice If rewards arrive while totalSupply == 0, keep them here until supply > 0.
    uint256 public undistributed;
    /// @notice Unallocated numerator dust, in reward units multiplied by ACC_SCALE.
    uint256 public globalRewardRemainder;

    /// @notice Track last observed reward token balance to allow syncRewards() (account positive deltas).
    uint256 public lastRewardBalance;

    /// @notice Per-account realized but unclaimed rewards.
    mapping(address => uint256) public accrued;

    /// @notice Reward index last settled for each account (scaled by ACC_SCALE).
    mapping(address => uint256) public accountIndex;
    /// @notice Fractional earned rewards retained between transfers and claims.
    mapping(address => uint256) public rewardRemainder;
    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────
    modifier onlyShareToken() {
        if (msg.sender != shareToken) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev shareToken is immutable (set in constructor). rewardToken set in _init.
    constructor(address shareToken_, address owner_, address rewardToken_) {
        if (shareToken_ == address(0)) revert YieldAccumulator_InvalidAddress();
        shareToken = shareToken_;
        _init(owner_, rewardToken_);
    }

    /// @notice Initializer (kept for symmetry; if you use immutables you typically won't proxy this module).
    function initialize(address owner_, address rewardToken_) external {
        _init(owner_, rewardToken_);
    }

    function _init(address owner_, address rewardToken_) internal {
        if (_initialized) revert YieldAccumulator_AlreadyInitialized();
        _initialized = true;
        _locked = 1;
        if (IERC20Like(shareToken).totalSupply() != 0) revert YieldAccumulator_InvalidParam();

        if (owner_ == address(0)) revert YieldAccumulator_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        if (rewardToken_.code.length == 0 || rewardToken_ == shareToken) {
            revert YieldAccumulator_InvalidAddress();
        }
        rewardToken = rewardToken_;
        emit RewardTokenSet(address(0), rewardToken_);

        paused = false;
        emit Paused(false);

        // Prefunded tokens remain unaccounted until an explicit synchronization.
        lastRewardBalance = 0;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_YIELD;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert YieldAccumulator_InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        address po = pendingOwner;
        if (msg.sender != po) revert FundKitErrors.FundKit_NotAuthorized();
        address prev = owner;
        owner = po;
        pendingOwner = address(0);
        emit OwnershipTransferred(prev, po);
    }

    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert YieldAccumulator_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        if (!p && msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        paused = p;
        emit Paused(p);
    }

    /// @notice Set reward token ONLY if no rewards have ever been accounted (safety).
    function setRewardToken(address newToken) external nonReentrant onlyOwner {
        if (newToken.code.length == 0 || newToken == shareToken) revert YieldAccumulator_InvalidAddress();
        if (
            accRewardPerShare != 0 || undistributed != 0 || globalRewardRemainder != 0
                || IERC20Like(rewardToken).balanceOf(address(this)) != 0
        ) revert YieldAccumulator_InvalidParam();

        address old = rewardToken;
        rewardToken = newToken;
        emit RewardTokenSet(old, newToken);

        lastRewardBalance = 0;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Rewards ingestion
    // ─────────────────────────────────────────────────────────────────────────────

    function notifyReward(uint256 amount, bytes32 ref)
        external
        nonReentrant
        onlyOwnerOrOperator
        returns (uint256 added)
    {
        if (paused) revert YieldAccumulator_Paused();
        if (amount == 0) revert YieldAccumulator_InvalidParam();

        address rt = rewardToken;

        // Recognize earlier direct transfers before accounting the new payment.
        _syncRewards(ref);
        uint256 beforeBal = IERC20Like(rt).balanceOf(address(this));
        _safeTransferFrom(rt, msg.sender, address(this), amount);
        uint256 afterBal = IERC20Like(rt).balanceOf(address(this));
        if (afterBal < beforeBal || afterBal - beforeBal != amount) revert YieldAccumulator_InvalidParam();
        added = amount;
        lastRewardBalance += added;
        _accountNewRewards(added, ref, true);
    }

    function syncRewards(bytes32 ref) external nonReentrant onlyOwnerOrOperator returns (uint256 added) {
        if (paused) revert YieldAccumulator_Paused();
        return _syncRewards(ref);
    }

    function _syncRewards(bytes32 ref) internal returns (uint256 added) {
        uint256 bal = IERC20Like(rewardToken).balanceOf(address(this));
        uint256 last = lastRewardBalance;
        if (bal < last) revert YieldAccumulator_InsufficientRewards(last, bal);
        added = bal - last;
        if (added == 0) return 0;
        lastRewardBalance = bal;
        _accountNewRewards(added, ref, false);
    }

    function _accountNewRewards(uint256 added, bytes32 ref, bool isNotify) internal {
        if (added == 0) return;

        uint256 supply = IERC20Like(shareToken).totalSupply();
        uint256 carry = undistributed;

        if (supply == 0) {
            undistributed = carry + added;
            if (isNotify) {
                emit RewardsNotified(msg.sender, added, carry, accRewardPerShare, supply, ref);
            } else {
                emit RewardsSynced(msg.sender, added, accRewardPerShare, supply, ref);
            }
            return;
        }

        uint256 total = added + carry;
        undistributed = 0;

        _distribute(total, supply);

        if (isNotify) {
            emit RewardsNotified(msg.sender, added, carry, accRewardPerShare, supply, ref);
        } else {
            emit RewardsSynced(msg.sender, added, accRewardPerShare, supply, ref);
        }
    }

    function _dripUndistributedIfPossible() internal {
        uint256 carry = undistributed;
        if (carry == 0 && globalRewardRemainder == 0) return;
        uint256 supply = IERC20Like(shareToken).totalSupply();
        if (supply == 0) return;
        undistributed = 0;
        _distribute(carry, supply);
    }

    function _distribute(uint256 amount, uint256 supply) internal {
        (uint256 increment, uint256 remainder) = _distributionIncrement(amount, supply, globalRewardRemainder);
        globalRewardRemainder = remainder;
        accRewardPerShare += increment;
    }

    // Carry only the unallocated scaled numerator. Carrying whole-token truncation would double-credit
    // the fractions already earned by accounts. Addition avoids overflowing when supply approaches uint256.max.
    function _distributionIncrement(uint256 amount, uint256 supply, uint256 previousRemainder)
        internal
        pure
        returns (uint256 increment, uint256 remainder)
    {
        increment = Math512.mulDiv(amount, ACC_SCALE, supply) + previousRemainder / supply;
        uint256 freshRemainder = mulmod(amount, ACC_SCALE, supply);
        uint256 carriedRemainder = previousRemainder % supply;
        if (freshRemainder >= supply - carriedRemainder) {
            ++increment;
            remainder = freshRemainder - (supply - carriedRemainder);
        } else {
            remainder = freshRemainder + carriedRemainder;
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IYieldModule hooks (called by share token)
    // ─────────────────────────────────────────────────────────────────────────────

    function onMint(address to, uint256 amount) external override onlyShareToken nonReentrant {
        if (to == address(0) || amount == 0) return;

        uint256 newBal = IERC20Like(shareToken).balanceOf(to);
        if (newBal < amount) revert YieldAccumulator_InvalidParam();
        _syncAccount(to, newBal - amount);
        // Zero-supply rewards are explicitly assigned to the first new supply, never silently lost.
        _dripUndistributedIfPossible();
        _syncAccount(to, newBal);
    }

    function onBurn(address from, uint256 amount) external override onlyShareToken nonReentrant {
        if (from == address(0) || amount == 0) return;

        uint256 newBal = IERC20Like(shareToken).balanceOf(from);
        uint256 oldBal = newBal + amount;

        _syncAccount(from, oldBal);
    }

    function onTransfer(address from, address to, uint256 amount)
        external
        override
        onlyShareToken
        nonReentrant
    {
        if (amount == 0) return;
        if (from == address(0) || to == address(0)) return;
        if (from == to) return;

        uint256 newFrom = IERC20Like(shareToken).balanceOf(from);
        uint256 oldFrom = newFrom + amount;

        uint256 newTo = IERC20Like(shareToken).balanceOf(to);
        uint256 oldTo = newTo - amount;

        _syncAccount(from, oldFrom);
        _syncAccount(to, oldTo);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // User-facing (IYieldModule)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Claim caller rewards to `receiver`.
    function claim(address receiver) external override nonReentrant returns (uint256 amountClaimed) {
        if (receiver == address(0)) revert YieldAccumulator_InvalidAddress();
        amountClaimed = _claimTo(msg.sender, receiver);
    }

    /// @notice Pending rewards for `account` (view).
    function pending(address account) external view override returns (uint256 amount) {
        uint256 bal = IERC20Like(shareToken).balanceOf(account);

        uint256 acc = accRewardPerShare;

        uint256 carry = undistributed;
        if (carry != 0 || globalRewardRemainder != 0) {
            uint256 supply = IERC20Like(shareToken).totalSupply();
            if (supply != 0) {
                (uint256 increment,) = _distributionIncrement(carry, supply, globalRewardRemainder);
                acc += increment;
            }
        }

        uint256 delta = acc - accountIndex[account];
        uint256 whole = Math512.mulDiv(bal, delta, ACC_SCALE);
        uint256 fraction = mulmod(bal, delta, ACC_SCALE) + rewardRemainder[account];
        return accrued[account] + whole + fraction / ACC_SCALE;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Optional convenience wrappers (NOT part of frozen interface)
    // ─────────────────────────────────────────────────────────────────────────────

    function claimSelf() external nonReentrant returns (uint256 amountClaimed) {
        amountClaimed = _claimTo(msg.sender, msg.sender);
    }

    function claimTo(address to) external nonReentrant returns (uint256 amountClaimed) {
        if (to == address(0)) revert YieldAccumulator_InvalidAddress();
        amountClaimed = _claimTo(msg.sender, to);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: claim
    // ─────────────────────────────────────────────────────────────────────────────

    function _claimTo(address account, address to) internal returns (uint256 amount) {
        if (paused) revert YieldAccumulator_Paused();
        if (
            to == address(this) || !IERC20Like(shareToken).canSend(account)
                || !IERC20Like(shareToken).canReceive(to)
        ) revert FundKitErrors.FundKit_NotAuthorized();

        _dripUndistributedIfPossible();

        // Realize pending for current balance
        uint256 bal = IERC20Like(shareToken).balanceOf(account);
        _syncAccount(account, bal);

        amount = accrued[account];
        if (amount == 0) return 0;

        // Effects
        accrued[account] = 0;

        // Interactions
        address rt = rewardToken;
        uint256 avail = IERC20Like(rt).balanceOf(address(this));
        if (avail < lastRewardBalance) revert YieldAccumulator_InsufficientRewards(lastRewardBalance, avail);

        lastRewardBalance -= amount; // Do not erase unaccounted direct donations.
        _safeTransfer(rt, to, amount);

        emit Claimed(account, to, amount);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: account sync
    // ─────────────────────────────────────────────────────────────────────────────

    function _syncAccount(address account, uint256 oldBal) internal {
        uint256 acc = accRewardPerShare;
        uint256 delta = acc - accountIndex[account];
        uint256 whole = Math512.mulDiv(oldBal, delta, ACC_SCALE);
        uint256 fraction = mulmod(oldBal, delta, ACC_SCALE) + rewardRemainder[account];
        if (whole != 0 || fraction >= ACC_SCALE) accrued[account] += whole + fraction / ACC_SCALE;
        rewardRemainder[account] = fraction % ACC_SCALE;
        accountIndex[account] = acc;
        // Balance changes are reflected by the next index delta, never rounded absolute debt.
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC20 safe transfers (supports no-return tokens)
    // ─────────────────────────────────────────────────────────────────────────────
    function _safeTransfer(address token, address to, uint256 amount) internal {
        _transferExact(token, address(this), to, amount, false);
    }

    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        _transferExact(token, from, to, amount, true);
    }

    function _transferExact(address token, address from, address to, uint256 amount, bool pull) internal {
        if (from == to || to == address(0) || token.code.length == 0) {
            revert YieldAccumulator_InvalidAddress();
        }
        uint256 beforeFrom = IERC20Like(token).balanceOf(from);
        uint256 beforeTo = IERC20Like(token).balanceOf(to);
        bytes memory callData = pull
            ? abi.encodeWithSelector(IERC20Like.transferFrom.selector, from, to, amount)
            : abi.encodeWithSelector(IERC20Like.transfer.selector, to, amount);
        (bool ok, bytes memory data) = token.call(callData);
        if (!ok || (data.length != 0 && (data.length != 32 || !abi.decode(data, (bool))))) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        uint256 afterFrom = IERC20Like(token).balanceOf(from);
        uint256 afterTo = IERC20Like(token).balanceOf(to);
        if (
            afterFrom > beforeFrom || beforeFrom - afterFrom != amount || afterTo < beforeTo
                || afterTo - beforeTo != amount
        ) {
            revert YieldAccumulator_InvalidParam();
        }
    }

    function sweepERC20(address token, address to, uint256 amount) external onlyOwner nonReentrant {
        if (token == rewardToken || token == shareToken) revert YieldAccumulator_InvalidParam();
        _safeTransfer(token, to, amount);
    }
}
