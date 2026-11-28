// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

/// @notice Lightweight RBAC for ERC7943-FundKit.
/// @dev
/// - Compatible with CompliantFundShare via `hasRole(bytes32,address)`.
/// - Admin-per-role model (like OZ AccessControl, but leaner).
/// - Optional two-step role grants for critical roles: grant -> pending -> accept.
/// - Two-step ownership transfer for DEFAULT_ADMIN bootstrap rotation.
contract RoleManager {
    // ─────────────────────────────────────────────────────────────────────────────
    // Role constants (must match token usage)
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 public constant DEFAULT_ADMIN_ROLE = bytes32(0);
    bytes32 public constant FUND_MANAGER_ROLE = keccak256("FUND_MANAGER");
    bytes32 public constant COMPLIANCE_OFFICER_ROLE = keccak256("COMPLIANCE_OFFICER");
    bytes32 public constant REGULATOR_ENFORCER_ROLE = keccak256("REGULATOR_ENFORCER");
    bytes32 public constant NAV_UPDATER_ROLE = keccak256("NAV_UPDATER");
    bytes32 public constant CUSTODY_ATTESTER_ROLE = keccak256("CUSTODY_ATTESTER");
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN");
    bytes32 public constant UPGRADER_ROLE = keccak256("UPGRADER");
    bytes32 public constant BRIDGE_OPERATOR_ROLE = keccak256("BRIDGE_OPERATOR");

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error RoleManager_AlreadyInitialized();
    error RoleManager_InvalidAccount();
    error RoleManager_NotRoleAdmin(bytes32 role, bytes32 adminRole);
    error RoleManager_NotPending(bytes32 role, address account);

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    event RoleAdminChanged(
        bytes32 indexed role, bytes32 indexed previousAdminRole, bytes32 indexed newAdminRole
    );
    event RoleAcceptanceRequired(bytes32 indexed role, bool required);

    event RoleGrantProposed(bytes32 indexed role, address indexed account, address indexed proposer);
    event RoleGranted(bytes32 indexed role, address indexed account, address indexed sender);
    event RoleRevoked(bytes32 indexed role, address indexed account, address indexed sender);

    // ─────────────────────────────────────────────────────────────────────────────
    // Storage
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;

    mapping(bytes32 role => mapping(address account => bool)) private _hasRole;
    mapping(bytes32 role => bytes32 adminRole) private _roleAdmin;

    // If true: grantRole(role, account) sets pending and account must accept.
    mapping(bytes32 role => bool) private _requiresAcceptance;
    mapping(bytes32 role => mapping(address account => bool)) private _pendingGrant;

    bool private _initialized;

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
        if (_initialized) revert RoleManager_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert RoleManager_InvalidAccount();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        // Bootstrap: owner has DEFAULT_ADMIN_ROLE.
        _hasRole[DEFAULT_ADMIN_ROLE][owner_] = true;
        emit RoleGranted(DEFAULT_ADMIN_ROLE, owner_, owner_);

        // DEFAULT_ADMIN manages itself.
        _roleAdmin[DEFAULT_ADMIN_ROLE] = DEFAULT_ADMIN_ROLE;

        // Default: all roles administered by DEFAULT_ADMIN_ROLE unless set otherwise.
        // (We don't prefill; `getRoleAdmin` falls back to DEFAULT_ADMIN_ROLE if unset.)
        // Recommended: require acceptance for critical roles by default:
        _requiresAcceptance[COMPLIANCE_OFFICER_ROLE] = true;
        _requiresAcceptance[REGULATOR_ENFORCER_ROLE] = true;
        _requiresAcceptance[GUARDIAN_ROLE] = true;
        _requiresAcceptance[UPGRADER_ROLE] = true;

        emit RoleAcceptanceRequired(COMPLIANCE_OFFICER_ROLE, true);
        emit RoleAcceptanceRequired(REGULATOR_ENFORCER_ROLE, true);
        emit RoleAcceptanceRequired(GUARDIAN_ROLE, true);
        emit RoleAcceptanceRequired(UPGRADER_ROLE, true);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        if (newOwner == address(0)) revert RoleManager_InvalidAccount();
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

        // Ownership rotation also removes the old bootstrap administrator.
        if (prev != po) {
            _pendingGrant[DEFAULT_ADMIN_ROLE][prev] = false;
            if (_hasRole[DEFAULT_ADMIN_ROLE][prev]) {
                _hasRole[DEFAULT_ADMIN_ROLE][prev] = false;
                emit RoleRevoked(DEFAULT_ADMIN_ROLE, prev, msg.sender);
            }
        }
        // New owner receives the default admin role without a separate accept.
        if (!_hasRole[DEFAULT_ADMIN_ROLE][po]) {
            _hasRole[DEFAULT_ADMIN_ROLE][po] = true;
            emit RoleGranted(DEFAULT_ADMIN_ROLE, po, msg.sender);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Views (compat + tooling)
    // ─────────────────────────────────────────────────────────────────────────────
    function hasRole(bytes32 role, address account) external view returns (bool) {
        return _hasRole[role][account];
    }

    function isPendingGrant(bytes32 role, address account) external view returns (bool) {
        return _pendingGrant[role][account];
    }

    function roleAcceptanceRequired(bytes32 role) external view returns (bool) {
        return _requiresAcceptance[role];
    }

    function getRoleAdmin(bytes32 role) public view returns (bytes32) {
        bytes32 admin = _roleAdmin[role];
        return admin == bytes32(0) ? DEFAULT_ADMIN_ROLE : admin;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin configuration
    // ─────────────────────────────────────────────────────────────────────────────
    function setRoleAdmin(bytes32 role, bytes32 newAdminRole) external {
        _checkRoleAdmin(role);
        bytes32 prev = getRoleAdmin(role);
        _roleAdmin[role] = newAdminRole == bytes32(0) ? DEFAULT_ADMIN_ROLE : newAdminRole;
        emit RoleAdminChanged(role, prev, _roleAdmin[role]);
    }

    function setRoleAcceptanceRequired(bytes32 role, bool required) external {
        _checkRoleAdmin(role);
        _requiresAcceptance[role] = required;
        emit RoleAcceptanceRequired(role, required);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Grant / accept / revoke
    // ─────────────────────────────────────────────────────────────────────────────
    function grantRole(bytes32 role, address account) external {
        if (account == address(0)) revert RoleManager_InvalidAccount();
        _checkRoleAdmin(role);

        // Already granted? no-op.
        if (_hasRole[role][account]) return;

        if (_requiresAcceptance[role]) {
            // Propose (pending) – account must accept.
            _pendingGrant[role][account] = true;
            emit RoleGrantProposed(role, account, msg.sender);
        } else {
            _grant(role, account, msg.sender);
        }
    }

    function acceptRole(bytes32 role) external {
        if (!_pendingGrant[role][msg.sender]) revert RoleManager_NotPending(role, msg.sender);
        _pendingGrant[role][msg.sender] = false;
        _grant(role, msg.sender, msg.sender);
    }

    function cancelPendingGrant(bytes32 role, address account) external {
        _checkRoleAdmin(role);
        _pendingGrant[role][account] = false;
        // No dedicated event; RoleGrantProposed remains trace.
    }

    function revokeRole(bytes32 role, address account) external {
        if (account == address(0)) revert RoleManager_InvalidAccount();
        _checkRoleAdmin(role);

        // Clear pending and granted.
        _pendingGrant[role][account] = false;

        if (_hasRole[role][account]) {
            _hasRole[role][account] = false;
            emit RoleRevoked(role, account, msg.sender);
        }
    }

    function renounceRole(bytes32 role) external {
        // Users can drop their own role without admin.
        _pendingGrant[role][msg.sender] = false;
        if (_hasRole[role][msg.sender]) {
            _hasRole[role][msg.sender] = false;
            emit RoleRevoked(role, msg.sender, msg.sender);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Batch ops (gas-opt)
    // ─────────────────────────────────────────────────────────────────────────────
    function batchGrantRole(bytes32 role, address[] calldata accounts) external {
        _checkRoleAdmin(role);
        uint256 len = accounts.length;

        if (_requiresAcceptance[role]) {
            for (uint256 i; i < len;) {
                address a = accounts[i];
                if (a == address(0)) revert RoleManager_InvalidAccount();
                if (!_hasRole[role][a]) {
                    _pendingGrant[role][a] = true;
                    emit RoleGrantProposed(role, a, msg.sender);
                }
                unchecked {
                    ++i;
                }
            }
        } else {
            for (uint256 i; i < len;) {
                address a = accounts[i];
                if (a == address(0)) revert RoleManager_InvalidAccount();
                if (!_hasRole[role][a]) _grant(role, a, msg.sender);
                unchecked {
                    ++i;
                }
            }
        }
    }

    function batchRevokeRole(bytes32 role, address[] calldata accounts) external {
        _checkRoleAdmin(role);
        uint256 len = accounts.length;

        for (uint256 i; i < len;) {
            address a = accounts[i];
            if (a == address(0)) revert RoleManager_InvalidAccount();

            _pendingGrant[role][a] = false;
            if (_hasRole[role][a]) {
                _hasRole[role][a] = false;
                emit RoleRevoked(role, a, msg.sender);
            }
            unchecked {
                ++i;
            }
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internals
    // ─────────────────────────────────────────────────────────────────────────────
    function _grant(bytes32 role, address account, address sender) internal {
        _pendingGrant[role][account] = false;
        _hasRole[role][account] = true;
        emit RoleGranted(role, account, sender);
    }

    function _checkRoleAdmin(bytes32 role) internal view {
        // Owner is always allowed (bootstrap/emergency), but recommended to keep owner as timelock/multisig.
        if (msg.sender == owner) return;

        bytes32 adminRole = getRoleAdmin(role);
        if (!_hasRole[adminRole][msg.sender]) revert RoleManager_NotRoleAdmin(role, adminRole);
    }
}
