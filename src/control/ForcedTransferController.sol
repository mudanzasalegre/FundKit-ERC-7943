// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";
import {IForcedTransferModule} from "../interfaces/fundkit/IForcedTransferModule.sol";
import {IGuardian} from "../interfaces/fundkit/IGuardian.sol";

/// @notice Canonical forced-transfer controller for ERC7943-FundKit.
/// @dev
/// - Implements IForcedTransferModule (ERC-7943 admin forcedTransfer hook).
/// - Restricted to `core` (the share token) so the canonical ERC-7943 entrypoint is the token.
/// - Optional dual-control: requires an approval (by opHash) from a Guardian (multisig/timelock adapter).
/// - Does NOT move balances; it only validates/authorizes and emits an audit event.
///   The token remains the single source of truth for balances and ERC-7943 events.
contract ForcedTransferController is IForcedTransferModule {
    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_FORCED_XFER;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Storage
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Canonical caller (the ERC-7943 share token).
    address public core;

    /// @notice Admin (ideally timelock/multisig).
    address public owner;

    /// @notice Two-step ownership transfer.
    address public pendingOwner;

    /// @notice Optional guardian for dual-control approvals.
    address public guardian;

    /// @notice If true, forcedTransfer requires guardian approval (consumeApproval).
    bool public requireGuardianApproval;

    /// @notice Monotonic nonce for transfers and changes of approval configuration.
    uint256 public nonce;

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────

    event CoreUpdated(address indexed oldCore, address indexed newCore);
    event GuardianUpdated(address indexed oldGuardian, address indexed newGuardian);
    event RequireGuardianApprovalUpdated(bool required);

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /// @notice Emitted when a forced transfer is validated by this controller.
    /// @dev `opHash` can be used by off-chain systems to correlate to multisig approvals / court orders.
    event ForcedTransferValidated(
        address indexed from,
        address indexed to,
        uint256 amount,
        uint256 indexed usedNonce,
        bytes32 opHash,
        address caller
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

    constructor(address core_, address owner_, address guardian_, bool requireGuardian_) {
        _init(core_, owner_, guardian_, requireGuardian_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address core_, address owner_, address guardian_, bool requireGuardian_) external {
        _init(core_, owner_, guardian_, requireGuardian_);
    }

    function _init(address core_, address owner_, address guardian_, bool requireGuardian_) internal {
        if (_initialized) revert FundKitErrors.FundKit_InvalidMode(); // reuse as "already initialized"
        _initialized = true;

        if (owner_ == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        if (core_ == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        core = core_;
        emit CoreUpdated(address(0), core_);

        guardian = guardian_;
        emit GuardianUpdated(address(0), guardian_);

        requireGuardianApproval = requireGuardian_;
        emit RequireGuardianApprovalUpdated(requireGuardian_);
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
    // Admin configuration
    // ─────────────────────────────────────────────────────────────────────────────

    function setCore(address newCore) external onlyOwner {
        if (newCore != core) revert FundKitErrors.FundKit_InvalidModule();
        address old = core;
        core = newCore;
        emit CoreUpdated(old, newCore);
    }

    function setGuardian(address newGuardian) external onlyOwner {
        address old = guardian;
        // Rotation back to a former guardian must not resurrect old approvals.
        if (newGuardian != old) ++nonce;
        guardian = newGuardian;
        emit GuardianUpdated(old, newGuardian);
    }

    function setRequireGuardianApproval(bool required) external onlyOwner {
        if (required != requireGuardianApproval) ++nonce;
        requireGuardianApproval = required;
        emit RequireGuardianApprovalUpdated(required);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IForcedTransferModule (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice ERC-7943 forcedTransfer hook (admin action).
    /// @dev Only callable by the token core. This function does NOT move balances.
    ///      It validates/authorizes and emits an audit event, optionally consuming a guardian approval.
    function forcedTransfer(address from, address to, uint256 amount) external override onlyCore {
        // Basic sanity: core already checks most things, but we keep cheap invariants here.
        if (from == address(0) || to == address(0)) revert FundKitErrors.FundKit_InvalidModule();

        // Unique operation hash (anti-replay) built from nonce and chain/core binding.
        uint256 n = nonce;
        bytes32 opHash = _opHash(from, to, amount, n);

        // Advance before interacting; a revert restores the nonce atomically.
        nonce = n + 1;
        // Optional dual-control: guardian must have approved this opHash.
        if (requireGuardianApproval) {
            address g = guardian;
            if (g == address(0)) revert FundKitErrors.FundKit_InvalidModule();

            // Fail-closed.
            if (!IGuardian(g).isApproved(opHash)) revert FundKitErrors.FundKit_NotAuthorized();

            // Consume approval (prevents reuse). Guardian may revert if not approved / already used.
            IGuardian(g).consumeApproval(opHash);
        }

        emit ForcedTransferValidated(from, to, amount, n, opHash, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Hashing
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev Deterministic opHash for off-chain signing/approval systems.
    ///      Includes chainid + core to prevent cross-chain/cross-token replay.
    function operationHash(address from, address to, uint256 amount) external view returns (bytes32) {
        return _opHash(from, to, amount, nonce);
    }

    function _opHash(address from, address to, uint256 amount, uint256 n) internal view returns (bytes32) {
        // Domain-separated, stable encoding (no abi.encodePacked collisions with fixed types).
        return keccak256(
            abi.encode(
                // prefix
                keccak256("ERC7943-FundKit:FORCED_TRANSFER"),
                block.chainid,
                address(this),
                core,
                from,
                to,
                amount,
                n
            )
        );
    }
}
