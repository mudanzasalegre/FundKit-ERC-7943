// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";
import {IFreezeModule} from "../interfaces/fundkit/IFreezeModule.sol";

interface ICanonicalFreezeCore {
    function setFrozenTokensFromModule(address account, uint256 amount) external returns (bool);
}

/// @notice Canonical Freeze module for ERC7943-FundKit.
/// @dev
/// - Implements IFreezeModule (ERC-7943 frozen tokens store).
/// - `getFrozenTokens` is view and never reverts (returns 0 for zero address).
/// - `setFrozenTokens` is restricted to `core` (the share token), so the canonical ERC-7943
///   entrypoint remains the token (CompliantFundShare), avoiding event/indexing inconsistencies.
/// - Admin can still emergency-edit via explicit admin functions (clearly named).
contract FreezeManager is IFreezeModule {
    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_FREEZE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Storage
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Canonical caller (the ERC-7943 share token).
    address public core;

    /// @notice Admin (ideally a timelock/multisig).
    address public owner;

    /// @notice Two-step ownership transfer.
    address public pendingOwner;

    /// @dev Frozen amount per account. May exceed balance (ERC-7943 explicitly allows this).
    mapping(address => uint256) private _frozen;

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────

    event FreezeReasonRecorded(address indexed account, uint256 amount, bytes32 indexed reasonHash);
    event CoreUpdated(address indexed oldCore, address indexed newCore);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /// @notice Emitted on any frozen amount update in this module (token will also emit ERC-7943 Frozen).
    event FrozenTokensSet(
        address indexed account, uint256 amount, bytes32 indexed reasonHash, address indexed caller
    );

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyCore() {
        if (msg.sender != core) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────

    constructor(address core_, address owner_) {
        _init(core_, owner_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address core_, address owner_) external {
        _init(core_, owner_);
    }

    function _init(address core_, address owner_) internal {
        if (_initialized) revert FundKitErrors.FundKit_InvalidMode(); // reuse as "already initialized"
        _initialized = true;

        if (owner_ == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        owner = owner_;

        if (core_ == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        core = core_;

        emit CoreUpdated(address(0), core_);
        emit OwnershipTransferred(address(0), owner_);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert FundKitErrors.FundKit_InvalidModule();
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

    // ─────────────────────────────────────────────────────────────────────────────
    // Core configuration
    // ─────────────────────────────────────────────────────────────────────────────

    function setCore(address newCore) external onlyOwner {
        if (newCore != core) revert FundKitErrors.FundKit_InvalidModule();
        address old = core;
        core = newCore;
        emit CoreUpdated(old, newCore);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFreezeModule (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice ERC-7943: view, MUST NOT revert, MAY exceed balance.
    function getFrozenTokens(address account) external view override returns (uint256) {
        if (account == address(0)) return 0;
        return _frozen[account];
    }

    /// @notice ERC-7943: set frozen tokens (admin action).
    /// @dev Restricted to `core` to ensure the canonical ERC-7943 events are emitted by the token.
    function setFrozenTokens(address account, uint256 amount) external override onlyCore {
        _setFrozenTokens(account, amount, bytes32(0), msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Extras (do not change the frozen API; safe additions)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Same as setFrozenTokens but emits a reason hash for off-chain case tracking.
    /// @dev Only core. The token may still emit ERC-7943 Frozen with the new amount.
    function setFrozenTokensWithReason(address account, uint256 amount, bytes32 reasonHash)
        external
        onlyCore
    {
        _setFrozenTokens(account, amount, reasonHash, msg.sender);
    }

    /// @notice Batch update (gas-opt). Only core.
    function batchSetFrozenTokens(address[] calldata accounts, uint256[] calldata amounts) external onlyCore {
        uint256 len = accounts.length;
        if (len != amounts.length) revert FundKitErrors.FundKit_InvalidModule();

        for (uint256 i; i < len;) {
            _setFrozenTokens(accounts[i], amounts[i], bytes32(0), msg.sender);
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Batch update with reason hash per batch. Only core.
    function batchSetFrozenTokensWithReason(
        address[] calldata accounts,
        uint256[] calldata amounts,
        bytes32 reasonHash
    ) external onlyCore {
        uint256 len = accounts.length;
        if (len != amounts.length) revert FundKitErrors.FundKit_InvalidModule();

        for (uint256 i; i < len;) {
            _setFrozenTokens(accounts[i], amounts[i], reasonHash, msg.sender);
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Emergency admin override (not called by the token; explicit name to avoid confusion).
    /// @dev Routes through the token so escrow protection and canonical Frozen events cannot be bypassed.
    function adminSetFrozenTokens(address account, uint256 amount, bytes32 reasonHash) external onlyOwner {
        if (!ICanonicalFreezeCore(core).setFrozenTokensFromModule(account, amount)) {
            revert FundKitErrors.FundKit_InvalidModule();
        }
        emit FreezeReasonRecorded(account, amount, reasonHash);
    }

    /// @notice Emergency admin batch override.
    function adminBatchSetFrozenTokens(
        address[] calldata accounts,
        uint256[] calldata amounts,
        bytes32 reasonHash
    ) external onlyOwner {
        uint256 len = accounts.length;
        if (len != amounts.length) revert FundKitErrors.FundKit_InvalidModule();

        for (uint256 i; i < len;) {
            if (!ICanonicalFreezeCore(core).setFrozenTokensFromModule(accounts[i], amounts[i])) {
                revert FundKitErrors.FundKit_InvalidModule();
            }
            emit FreezeReasonRecorded(accounts[i], amounts[i], reasonHash);
            unchecked {
                ++i;
            }
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internals
    // ─────────────────────────────────────────────────────────────────────────────

    function _setFrozenTokens(address account, uint256 amount, bytes32 reasonHash, address caller) internal {
        if (account == address(0)) revert FundKitErrors.FundKit_InvalidModule();

        uint256 prev = _frozen[account];
        if (prev == amount) {
            // Skip redundant SSTORE (gas saving). Still emit? Usually no.
            return;
        }

        _frozen[account] = amount;
        emit FrozenTokensSet(account, amount, reasonHash, caller);
    }
}
