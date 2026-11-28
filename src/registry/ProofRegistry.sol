// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IProofRegistry} from "../interfaces/fundkit/IProofRegistry.sol";

/// @notice Minimal RoleManager surface (optional).
interface IRoleManagerLike {
    function hasRole(bytes32 role, address account) external view returns (bool);
}

/// @notice ProofRegistry for ERC7943-FundKit.
/// @dev
/// - Stores the latest proof per "kind" (bytes32).
/// - Emits ProofRecorded for auditability (history lives in logs).
/// - Optional RBAC via RoleManager:
///   - DEFAULT_ADMIN_ROLE (0x00) OR PROOF_PUBLISHER_ROLE can record proofs.
/// - Also supports owner/operators (two-step ownership).
contract ProofRegistry is IProofRegistry {
    // ─────────────────────────────────────────────────────────────────────────────
    // Roles (align with RoleManager pattern)
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 internal constant DEFAULT_ADMIN_ROLE = bytes32(0);
    bytes32 internal constant PROOF_PUBLISHER_ROLE = keccak256("PROOF_PUBLISHER");

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error ProofRegistry_AlreadyInitialized();
    error ProofRegistry_InvalidAddress();
    error ProofRegistry_InvalidParam();
    error ProofRegistry_Paused();
    error ProofRegistry_EffectiveDateNotMonotonic();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);
    event RoleManagerUpdated(address indexed oldRoleManager, address indexed newRoleManager);
    event Paused(bool paused);

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership / operators
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    address public roleManager; // optional RBAC authority

    bool public paused;
    bool private _initialized;

    struct ProofData {
        bytes32 proofHash;
        bytes32 metaHash;
        uint64 effectiveDate;
        uint64 recordedAt;
    }

    mapping(bytes32 => ProofData) private _latest;

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────
    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyPublisher() {
        if (msg.sender == owner || operator[msg.sender]) {
            _;
            return;
        }

        address rm = roleManager;
        if (rm != address(0)) {
            // Accept either DEFAULT_ADMIN or PROOF_PUBLISHER
            if (
                IRoleManagerLike(rm).hasRole(DEFAULT_ADMIN_ROLE, msg.sender)
                    || IRoleManagerLike(rm).hasRole(PROOF_PUBLISHER_ROLE, msg.sender)
            ) {
                _;
                return;
            }
        }

        revert FundKitErrors.FundKit_NotAuthorized();
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address owner_, address roleManager_) {
        _init(owner_, roleManager_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address owner_, address roleManager_) external {
        _init(owner_, roleManager_);
    }

    function _init(address owner_, address roleManager_) internal {
        if (_initialized) revert ProofRegistry_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert ProofRegistry_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        roleManager = roleManager_;
        emit RoleManagerUpdated(address(0), roleManager_);

        paused = false;
        emit Paused(false);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_PROOFS;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ProofRegistry_InvalidAddress();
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
        if (op == address(0)) revert ProofRegistry_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setRoleManager(address newRoleManager) external onlyOwner {
        address old = roleManager;
        roleManager = newRoleManager;
        emit RoleManagerUpdated(old, newRoleManager);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        paused = p;
        emit Paused(p);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IProofRegistry
    // ─────────────────────────────────────────────────────────────────────────────
    function recordProof(bytes32 kind, bytes32 proofHash, uint64 effectiveDate, bytes32 metaHash)
        external
        override
        onlyPublisher
    {
        if (paused) revert ProofRegistry_Paused();
        if (kind == bytes32(0)) revert ProofRegistry_InvalidParam();
        if (proofHash == bytes32(0)) revert ProofRegistry_InvalidParam();
        if (effectiveDate == 0) revert ProofRegistry_InvalidParam();

        ProofData memory prev = _latest[kind];

        // Monotonic effectiveDate (non-decreasing):
        // - allows replacing/correcting a proof for the same effectiveDate (history remains in logs).
        if (prev.effectiveDate != 0 && effectiveDate < prev.effectiveDate) {
            revert ProofRegistry_EffectiveDateNotMonotonic();
        }

        _latest[kind] = ProofData({
            proofHash: proofHash,
            metaHash: metaHash,
            effectiveDate: effectiveDate,
            recordedAt: uint64(block.timestamp)
        });

        emit ProofRecorded(kind, proofHash, effectiveDate, metaHash);
    }

    function latestProof(bytes32 kind)
        external
        view
        override
        returns (bytes32 proofHash, uint64 effectiveDate, bytes32 metaHash)
    {
        ProofData memory p = _latest[kind];
        return (p.proofHash, p.effectiveDate, p.metaHash);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Optional helper (not part of frozen interface)
    // ─────────────────────────────────────────────────────────────────────────────
    function latestRecordedAt(bytes32 kind) external view returns (uint64 recordedAt) {
        return _latest[kind].recordedAt;
    }
}
