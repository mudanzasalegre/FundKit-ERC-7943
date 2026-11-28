// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {ISettlementQueue} from "../interfaces/fundkit/ISettlementQueue.sol";

/// @notice SettlementQueue for ERC7943-FundKit.
/// @dev
/// - Stores Deposit/Redeem requests created by FundManager (manager).
/// - Supports partial fills via batchProcess (remaining amount is decremented).
/// - `processSingle()` is a gas-optimized helper you added to the interface.
/// - Expiry is enforced at processing time (cannot process past deadline).
/// - Cancellation:
///   * before deadline: only request owner (account) or admin/operator/manager
///   * after deadline: anyone can call cancel() (request becomes EXPIRED)
contract SettlementQueue is ISettlementQueue {
    // ─────────────────────────────────────────────────────────────────────────────
    // Packed storage
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev We pack account+deadline+status+kind into one slot to reduce SSTORE cost.
    struct PackedRequest {
        address account; // 20
        uint64 deadline; // 8  => 28
        uint8 status; // 1     => 29 (FundKitTypes.RequestStatus)
        uint8 kind; // 1       => 30 (FundKitTypes.RequestKind)
        // 2 bytes padding free in this slot
        uint256 amount; // remaining amount to process (assets for deposit / shares for redeem)
        uint256 limit; // minSharesOut / minAssetsOut
    }

    mapping(uint256 => PackedRequest) private _req; // id => packed

    uint256 public nextId;

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin / access
    // ─────────────────────────────────────────────────────────────────────────────

    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    /// @notice FundManager address (the only entity allowed to create and process requests).
    address public manager;

    bool public paused;
    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────

    error SettlementQueue_AlreadyInitialized();
    error SettlementQueue_InvalidAddress();
    error SettlementQueue_InvalidParam();
    error SettlementQueue_InvalidArrayLength();
    error SettlementQueue_NotFound(uint256 id);
    error SettlementQueue_NotCancelable(uint256 id);
    error SettlementQueue_NotProcessable(uint256 id);
    error SettlementQueue_Expired(uint256 id);

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        _;
    }

    modifier onlyManager() {
        if (msg.sender != manager) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier notPaused() {
        if (paused) revert FundKitErrors.FundKit_Paused();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_QUEUE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────

    constructor(address owner_, address manager_) {
        _init(owner_, manager_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address owner_, address manager_) external {
        _init(owner_, manager_);
    }

    function _init(address owner_, address manager_) internal {
        if (_initialized) revert SettlementQueue_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert SettlementQueue_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        manager = manager_; // can be zero if you want to set later via setManager()
        nextId = 1;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);
    event ManagerUpdated(address indexed oldManager, address indexed newManager);
    event Paused(bool paused_);

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert SettlementQueue_InvalidAddress();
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
        if (op == address(0)) revert SettlementQueue_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setManager(address newManager) external onlyOwner {
        if (newManager == address(0) || (manager != address(0) && manager != newManager)) {
            revert SettlementQueue_InvalidParam();
        }
        address old = manager;
        manager = newManager;
        emit ManagerUpdated(old, newManager);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        paused = p;
        emit Paused(p);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ISettlementQueue: create requests (FundManager only)
    // ─────────────────────────────────────────────────────────────────────────────

    function requestDeposit(address receiver, uint256 assets, uint256 minSharesOut, uint64 deadline)
        external
        override
        onlyManager
        notPaused
        returns (uint256 id)
    {
        if (receiver == address(0)) revert SettlementQueue_InvalidAddress();
        if (assets == 0) revert SettlementQueue_InvalidParam();
        if (deadline != 0 && uint64(block.timestamp) > deadline) {
            revert SettlementQueue_InvalidParam();
        }

        id = nextId++;
        PackedRequest storage p = _req[id];

        p.account = receiver;
        p.deadline = deadline;
        p.status = uint8(FundKitTypes.RequestStatus.PENDING);
        p.kind = uint8(FundKitTypes.RequestKind.DEPOSIT);
        p.amount = assets; // remaining
        p.limit = minSharesOut;

        emit RequestCreated(id, FundKitTypes.RequestKind.DEPOSIT, receiver, assets, minSharesOut, deadline);
    }

    function requestRedeem(address owner_, uint256 shares, uint256 minAssetsOut, uint64 deadline)
        external
        override
        onlyManager
        notPaused
        returns (uint256 id)
    {
        if (owner_ == address(0)) revert SettlementQueue_InvalidAddress();
        if (shares == 0) revert SettlementQueue_InvalidParam();
        if (deadline != 0 && uint64(block.timestamp) > deadline) {
            revert SettlementQueue_InvalidParam();
        }

        id = nextId++;
        PackedRequest storage p = _req[id];

        p.account = owner_;
        p.deadline = deadline;
        p.status = uint8(FundKitTypes.RequestStatus.PENDING);
        p.kind = uint8(FundKitTypes.RequestKind.REDEEM);
        p.amount = shares; // remaining
        p.limit = minAssetsOut;

        emit RequestCreated(id, FundKitTypes.RequestKind.REDEEM, owner_, shares, minAssetsOut, deadline);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ISettlementQueue: cancel
    // ─────────────────────────────────────────────────────────────────────────────

    function cancel(uint256 id) external override {
        PackedRequest storage p = _req[id];
        if (p.status == 0) revert SettlementQueue_NotFound(id);

        FundKitTypes.RequestStatus st = FundKitTypes.RequestStatus(p.status);
        if (
            st == FundKitTypes.RequestStatus.PROCESSED || st == FundKitTypes.RequestStatus.CANCELED
                || st == FundKitTypes.RequestStatus.EXPIRED
        ) revert SettlementQueue_NotCancelable(id);

        bool expired = (p.deadline != 0 && uint64(block.timestamp) > p.deadline);

        if (!expired) {
            // before expiry: only request owner, manager, or admin/operator can cancel
            if (
                msg.sender != p.account && msg.sender != manager && msg.sender != owner
                    && !operator[msg.sender]
            ) revert FundKitErrors.FundKit_NotAuthorized();

            p.status = uint8(FundKitTypes.RequestStatus.CANCELED);
        } else {
            // after expiry: anyone can mark it expired
            p.status = uint8(FundKitTypes.RequestStatus.EXPIRED);
        }

        emit RequestCanceled(id);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ISettlementQueue: views
    // ─────────────────────────────────────────────────────────────────────────────

    function getRequest(uint256 id)
        external
        view
        override
        returns (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind)
    {
        PackedRequest storage p = _req[id];
        if (p.status == 0) revert SettlementQueue_NotFound(id);

        kind = FundKitTypes.RequestKind(p.kind);

        FundKitTypes.RequestStatus st = FundKitTypes.RequestStatus(p.status);
        // Expose "effective" expiry in view (even if not yet explicitly canceled).
        if (
            (st == FundKitTypes.RequestStatus.PENDING || st == FundKitTypes.RequestStatus.PARTIAL)
                && p.deadline != 0 && uint64(block.timestamp) > p.deadline
        ) {
            st = FundKitTypes.RequestStatus.EXPIRED;
        }

        r = FundKitTypes.Request({
            id: id, account: p.account, amount: p.amount, limit: p.limit, deadline: p.deadline, status: st
        });
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ISettlementQueue: processing (FundManager only)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Gas-optimized helper (you added it to the interface).
    function processSingle(uint256 id, uint256 fillAmount, bool finalize)
        external
        override
        onlyManager
        notPaused
    {
        _processOne(id, fillAmount, finalize);
    }

    function batchProcess(uint256[] calldata ids, uint256[] calldata fillAmounts, bool[] calldata finalize)
        external
        override
        onlyManager
        notPaused
    {
        uint256 n = ids.length;
        if (n != fillAmounts.length || n != finalize.length) {
            revert SettlementQueue_InvalidArrayLength();
        }

        for (uint256 i = 0; i < n;) {
            _processOne(ids[i], fillAmounts[i], finalize[i]);
            unchecked {
                ++i;
            }
        }
    }

    function _processOne(uint256 id, uint256 fillAmount, bool finalize_) internal {
        PackedRequest storage p = _req[id];
        if (p.status == 0) revert SettlementQueue_NotFound(id);

        FundKitTypes.RequestStatus st = FundKitTypes.RequestStatus(p.status);
        if (
            st == FundKitTypes.RequestStatus.CANCELED || st == FundKitTypes.RequestStatus.EXPIRED
                || st == FundKitTypes.RequestStatus.PROCESSED
        ) revert SettlementQueue_NotProcessable(id);

        // Hard stop: cannot process past deadline (prevents backoffice from finalizing an expired request).
        if (p.deadline != 0 && uint64(block.timestamp) > p.deadline) {
            revert SettlementQueue_Expired(id);
        }

        uint256 remaining = p.amount;
        if (fillAmount == 0 || fillAmount > remaining || (finalize_ && fillAmount != remaining)) {
            revert SettlementQueue_InvalidParam();
        }

        unchecked {
            remaining = remaining - fillAmount;
        }

        // Finalization must consume the entire remainder; claims cannot be silently discarded.
        if (finalize_ || remaining == 0) {
            p.amount = 0;
            p.status = uint8(FundKitTypes.RequestStatus.PROCESSED);
            emit RequestProcessed(id, fillAmount, true);
        } else {
            p.amount = remaining;
            p.status = uint8(FundKitTypes.RequestStatus.PARTIAL);
            emit RequestProcessed(id, fillAmount, false);
        }
    }
}
