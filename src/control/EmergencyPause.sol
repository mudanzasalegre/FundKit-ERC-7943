// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";
import {IEmergencyPause} from "../interfaces/fundkit/IEmergencyPause.sol";
import {IGuardian} from "../interfaces/fundkit/IGuardian.sol";

interface IEmergencyCore {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
    function transfersPaused() external view returns (bool);
    function fundOpsPaused() external view returns (bool);
    function oraclePaused() external view returns (bool);
    function pauseTransfers(bool paused) external;
    function pauseFundOps(bool paused) external;
    function pauseOracle(bool paused) external;
}

/// @notice Optional pause-only forwarder and one-time approval registry for FundKit.
/// @dev
/// - Bind a core once and explicitly grant this contract its GUARDIAN_ROLE.
/// - Operators can pause the bound core; resumption is performed directly by core governance.
/// - Getters read the core, so a governance resumption cannot leave stale local flags.
/// - The independent approval registry remains usable without a core binding.
/// - The factory uses MultisigGuardian directly and does not install this optional adapter.
contract EmergencyPause is IEmergencyPause, IGuardian {
    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function moduleId() external pure override(IFundKitModule) returns (bytes32) {
        return FundKitTypes.MODULE_GUARDIAN;
    }

    function apiVersion() external pure override(IFundKitModule) returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Immutable-after-binding core
    // ─────────────────────────────────────────────────────────────────────────────

    address public core;

    // Ownership (two-step)
    address public owner;
    address public pendingOwner;

    // Optional operator(s) for pause actions / approvals (owner can manage)
    mapping(address => bool) public operator;

    // Guardian approvals: 0 none, 1 approved, 2 consumed
    mapping(bytes32 => uint8) private _approvalState;

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────

    error EmergencyPause_AlreadyInitialized();
    error EmergencyPause_InvalidAddress();
    error EmergencyPause_AlreadyBound();
    error EmergencyPause_NotBound();
    error EmergencyPause_NotAuthorized();
    error EmergencyPause_NotApproved(bytes32 opHash);

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    event OperatorSet(address indexed operator, bool allowed);
    event CoreBound(address indexed core);

    event PauseTransfersSet(bool paused, address indexed caller);
    event PauseFundOpsSet(bool paused, address indexed caller);
    event PauseOracleSet(bool paused, address indexed caller);

    event ApprovalSet(bytes32 indexed opHash, bool approved, address indexed caller);
    event ApprovalConsumed(bytes32 indexed opHash, address indexed caller);

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert EmergencyPause_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) {
            revert EmergencyPause_NotAuthorized();
        }
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────

    constructor(address owner_) {
        _init(owner_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address owner_) external {
        _init(owner_);
    }

    function _init(address owner_) internal {
        if (_initialized) revert EmergencyPause_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert EmergencyPause_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert EmergencyPause_InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        address po = pendingOwner;
        if (msg.sender != po) revert EmergencyPause_NotAuthorized();
        address prev = owner;
        owner = po;
        pendingOwner = address(0);
        emit OwnershipTransferred(prev, po);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Operators
    // ─────────────────────────────────────────────────────────────────────────────

    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert EmergencyPause_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IEmergencyPause (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice One-time binding. Role authorization is granted separately by the core's governor.
    function bindCore(address core_) external onlyOwner {
        if (core != address(0)) revert EmergencyPause_AlreadyBound();
        if (core_.code.length == 0) revert EmergencyPause_InvalidAddress();
        try IEmergencyCore(core_).supportsInterface(0x3edbb4c4) returns (bool supported) {
            if (!supported) revert EmergencyPause_InvalidAddress();
        } catch {
            revert EmergencyPause_InvalidAddress();
        }
        core = core_;
        emit CoreBound(core_);
    }

    function _boundCore() private view returns (IEmergencyCore target) {
        address bound = core;
        if (bound == address(0)) revert EmergencyPause_NotBound();
        return IEmergencyCore(bound);
    }

    function transfersPaused() external view override returns (bool) {
        return _boundCore().transfersPaused();
    }

    function fundOpsPaused() external view override returns (bool) {
        return _boundCore().fundOpsPaused();
    }

    function oraclePaused() external view override returns (bool) {
        return _boundCore().oraclePaused();
    }

    function pauseTransfers(bool paused) external override onlyOwnerOrOperator {
        if (!paused) revert EmergencyPause_NotAuthorized();
        _boundCore().pauseTransfers(true);
        emit PauseTransfersSet(true, msg.sender);
    }

    function pauseFundOps(bool paused) external override onlyOwnerOrOperator {
        if (!paused) revert EmergencyPause_NotAuthorized();
        _boundCore().pauseFundOps(true);
        emit PauseFundOpsSet(true, msg.sender);
    }

    function pauseOracle(bool paused) external override onlyOwnerOrOperator {
        if (!paused) revert EmergencyPause_NotAuthorized();
        _boundCore().pauseOracle(true);
        emit PauseOracleSet(true, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IGuardian (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function isApproved(bytes32 opHash) external view override returns (bool) {
        return _approvalState[opHash] == 1;
    }

    function consumeApproval(bytes32 opHash) external override {
        // Consume can be performed by owner/operator, or by a downstream controller that knows this guardian.
        // Keeping it strict avoids griefing "consuming" approvals.
        if (msg.sender != owner && !operator[msg.sender]) {
            revert EmergencyPause_NotAuthorized();
        }

        if (_approvalState[opHash] != 1) {
            revert EmergencyPause_NotApproved(opHash);
        }
        _approvalState[opHash] = 2;
        emit ApprovalConsumed(opHash, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Extras (not part of frozen API; safe additions)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Approve/revoke an opHash (one-time approval model).
    /// @dev Intended for small setups; in production use MultisigGuardian with EIP-712.
    function setApproval(bytes32 opHash, bool approved) external onlyOwnerOrOperator {
        // If already consumed, do not allow re-approval (prevents replay).
        if (_approvalState[opHash] == 2) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        _approvalState[opHash] = approved ? 1 : 0;
        emit ApprovalSet(opHash, approved, msg.sender);
    }

    /// @notice Clear a pending approval. Consumed approvals remain permanently consumed.
    function adminClearApproval(bytes32 opHash) external onlyOwner {
        if (_approvalState[opHash] == 2) revert FundKitErrors.FundKit_NotAuthorized();
        _approvalState[opHash] = 0;
        emit ApprovalSet(opHash, false, msg.sender);
    }
}
