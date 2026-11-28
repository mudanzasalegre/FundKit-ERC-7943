// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";
import {IComplianceModule} from "../interfaces/fundkit/IComplianceModule.sol";
import {IIdentityAttestation} from "../interfaces/fundkit/IIdentityAttestation.sol";

/// @notice Minimal ERC20 balance reader.
interface IERC20Balance {
    function balanceOf(address account) external view returns (uint256);
}

/// @notice Canonical Compliance policy engine for ERC7943-FundKit.
/// @dev
/// - Implements IComplianceModule (frozen API).
/// - Stores identity packed OR reads from an IdentityAttestation module (optional).
/// - View functions are designed to NOT revert; they return false if misconfigured.
/// - Mutable hooks update daily caps and can enforce additional constraints.
contract ComplianceModule is IComplianceModule {
    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function moduleId() external pure override(IFundKitModule) returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override(IFundKitModule) returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Identity flags (uint32 in FundKitTypes.PackedIdentity)
    // ─────────────────────────────────────────────────────────────────────────────
    uint32 internal constant FLAG_ALLOWLISTED = 1 << 0; // eligible
    uint32 internal constant FLAG_BLOCKLISTED = 1 << 1; // denied
    uint32 internal constant FLAG_SANCTIONED = 1 << 2; // denied
    uint32 internal constant FLAG_ACCREDITED = 1 << 3; // optional
    // Remaining bits free for integrators.

    // ─────────────────────────────────────────────────────────────────────────────
    // Policy packing (single slot)
    // ─────────────────────────────────────────────────────────────────────────────
    // _policy layout:
    // bits 0..7   : booleans
    // bits 8..71  : lockupFromOnboardSeconds (uint64)
    // bits 72..135: lockupFromMintSeconds (uint64)
    //
    // Booleans:
    // 0 enforceAllowlist
    // 1 enforceExpiry
    // 2 enforceJurisdictionBlocklist
    // 3 enforceHoldingCaps
    // 4 enforceDailyOutCaps
    // 5 enforceLockupOnboard
    // 6 enforceLockupMint
    // 7 countForcedInDailyCap
    uint256 private _policy;

    /// @notice Bit 136 requires a nonzero identity expiry when expiry checks are enabled.
    function policy() external view returns (uint256) {
        return _policy;
    }

    function _flag(uint256 bit) internal view returns (bool) {
        return ((_policy >> bit) & 1) != 0;
    }

    function lockupFromOnboardSeconds() public view returns (uint64) {
        return uint64(_policy >> 8);
    }

    function lockupFromMintSeconds() public view returns (uint64) {
        return uint64(_policy >> 72);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Auth (owner + operators)
    // ─────────────────────────────────────────────────────────────────────────────

    address public owner;
    address public pendingOwner;

    mapping(address => bool) public operator;

    // ─────────────────────────────────────────────────────────────────────────────
    // External wiring
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Share token address (to read balances for holding cap checks).
    address public shareToken;

    /// @notice Optional identity attestation module; if set, identity is sourced from it.
    address public identityAttestation;

    // ─────────────────────────────────────────────────────────────────────────────
    // Policy data
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev Packed identity per account (used only if identityAttestation == 0).
    mapping(address => uint256) private _identityPacked;

    /// @dev Jurisdiction blocked list.
    mapping(uint16 => bool) public jurisdictionBlocked;

    /// @dev Tier-based holding cap (0 => no cap / not enforced for that tier).
    mapping(uint8 => uint256) public tierHoldingCap;

    /// @dev Tier-based daily out cap (0 => no cap / not enforced for that tier).
    mapping(uint8 => uint256) public tierDailyOutCap;

    /// @dev Per-account overrides (0 => none).
    mapping(address => uint256) public accountHoldingCap;
    mapping(address => uint256) public accountDailyOutCap;

    /// @dev Lockup timestamp per account (unix seconds). 0 => no lock.
    mapping(address => uint64) public lockupUntil;

    /// @dev Daily spent packed: top 32 bits day, low 224 bits spent.
    mapping(address => uint256) private _dailyOutPacked;

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────

    error Compliance_AlreadyInitialized();
    error Compliance_InvalidAddress();
    error Compliance_InvalidParam();
    error Compliance_NotAuthorized();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    event OperatorSet(address indexed operator, bool allowed);

    event ShareTokenUpdated(address indexed oldToken, address indexed newToken);
    event IdentityAttestationUpdated(address indexed oldModule, address indexed newModule);

    event PolicyUpdated(uint256 policy);
    event JurisdictionBlocked(uint16 indexed jurisdiction, bool blocked);

    event TierHoldingCapSet(uint8 indexed tier, uint256 cap);
    event TierDailyOutCapSet(uint8 indexed tier, uint256 cap);
    event AccountHoldingCapSet(address indexed account, uint256 cap);
    event AccountDailyOutCapSet(address indexed account, uint256 cap);

    event IdentitySet(address indexed account, uint256 packedIdentity, address indexed caller);

    event LockupUpdated(address indexed account, uint64 untilTs, address indexed caller);

    // ─────────────────────────────────────────────────────────────────────────────
    // Modifiers
    // ─────────────────────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert Compliance_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert Compliance_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────

    bool private _initialized;

    constructor(address owner_, address shareToken_) {
        _init(owner_, shareToken_);
    }

    function initialize(address owner_, address shareToken_) external {
        _init(owner_, shareToken_);
    }

    function _init(address owner_, address shareToken_) internal {
        if (_initialized) revert Compliance_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert Compliance_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        shareToken = shareToken_;
        emit ShareTokenUpdated(address(0), shareToken_);

        // Default policy: enforce allowlist + blocklist/sanctions; expiry off by default.
        // Caps and lockups disabled by default.
        _policy = (uint256(1) << 0) // enforceAllowlist
            | (uint256(1) << 2); // enforceJurisdictionBlocklist (often desired in RWA)
        emit PolicyUpdated(_policy);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert Compliance_InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        address po = pendingOwner;
        if (msg.sender != po) revert Compliance_NotAuthorized();
        address prev = owner;
        owner = po;
        pendingOwner = address(0);
        emit OwnershipTransferred(prev, po);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin config
    // ─────────────────────────────────────────────────────────────────────────────

    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert Compliance_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setShareToken(address newShareToken) external onlyOwner {
        address old = shareToken;
        shareToken = newShareToken;
        emit ShareTokenUpdated(old, newShareToken);
    }

    function setIdentityAttestation(address newModule) external onlyOwner {
        address old = identityAttestation;
        identityAttestation = newModule;
        emit IdentityAttestationUpdated(old, newModule);
    }

    /// @notice Set full packed policy word (advanced).
    function setPolicy(uint256 newPolicy) external onlyOwnerOrOperator {
        _policy = newPolicy;
        emit PolicyUpdated(newPolicy);
    }

    /// @notice Convenience: set booleans + lockups in one call.
    function configurePolicy(
        bool enforceAllowlist,
        bool enforceExpiry,
        bool enforceJurisdictionBlocklist,
        bool enforceHoldingCaps,
        bool enforceDailyOutCaps,
        bool enforceLockupOnboard,
        bool enforceLockupMint,
        bool countForcedInDailyCap,
        uint64 lockupOnboardSeconds_,
        uint64 lockupMintSeconds_
    ) external onlyOwnerOrOperator {
        uint256 p = 0;
        if (enforceAllowlist) p |= (1 << 0);
        if (enforceExpiry) p |= (1 << 1);
        if (enforceJurisdictionBlocklist) p |= (1 << 2);
        if (enforceHoldingCaps) p |= (1 << 3);
        if (enforceDailyOutCaps) p |= (1 << 4);
        if (enforceLockupOnboard) p |= (1 << 5);
        if (enforceLockupMint) p |= (1 << 6);
        if (countForcedInDailyCap) p |= (1 << 7);

        p |= (uint256(lockupOnboardSeconds_) << 8);
        p |= (uint256(lockupMintSeconds_) << 72);

        _policy = p;
        emit PolicyUpdated(p);
    }

    function setJurisdictionBlocked(uint16 jurisdiction, bool blocked) external onlyOwnerOrOperator {
        jurisdictionBlocked[jurisdiction] = blocked;
        emit JurisdictionBlocked(jurisdiction, blocked);
    }

    function setTierHoldingCap(uint8 tier, uint256 cap) external onlyOwnerOrOperator {
        tierHoldingCap[tier] = cap;
        emit TierHoldingCapSet(tier, cap);
    }

    function setTierDailyOutCap(uint8 tier, uint256 cap) external onlyOwnerOrOperator {
        tierDailyOutCap[tier] = cap;
        emit TierDailyOutCapSet(tier, cap);
    }

    function setAccountHoldingCap(address account, uint256 cap) external onlyOwnerOrOperator {
        if (account == address(0)) revert Compliance_InvalidAddress();
        accountHoldingCap[account] = cap;
        emit AccountHoldingCapSet(account, cap);
    }

    function setAccountDailyOutCap(address account, uint256 cap) external onlyOwnerOrOperator {
        if (account == address(0)) revert Compliance_InvalidAddress();
        accountDailyOutCap[account] = cap;
        emit AccountDailyOutCapSet(account, cap);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Identity management (optional; if identityAttestation == 0, this is your source of truth)
    // ─────────────────────────────────────────────────────────────────────────────

    function setIdentityPacked(address account, uint256 packed) external onlyOwnerOrOperator {
        if (account == address(0)) revert Compliance_InvalidAddress();
        _identityPacked[account] = packed;
        emit IdentitySet(account, packed, msg.sender);

        // Optional onboarding lockup
        if (_flag(5)) {
            uint64 secs = lockupFromOnboardSeconds();
            if (secs != 0) _extendLockup(account, uint64(block.timestamp) + secs);
        }
    }

    /// @notice Explicit onboarding signal for setups where IdentityAttestation is separate.
    function notifyOnboard(address account) external onlyOwnerOrOperator {
        if (account == address(0)) revert Compliance_InvalidAddress();
        if (_flag(5)) {
            uint64 secs = lockupFromOnboardSeconds();
            if (secs != 0) _extendLockup(account, uint64(block.timestamp) + secs);
        }
    }

    function _extendLockup(address account, uint64 untilTs) internal {
        uint64 cur = lockupUntil[account];
        if (untilTs > cur) {
            lockupUntil[account] = untilTs;
            emit LockupUpdated(account, untilTs, msg.sender);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // View helpers (NO revert policy)
    // ─────────────────────────────────────────────────────────────────────────────

    function _loadIdentity(address account) internal view returns (bool ok, uint256 packed) {
        address ia = identityAttestation;
        if (ia != address(0)) {
            // fail-closed: if call fails, ok=false
            try IIdentityAttestation(ia).identityOf(account) returns (FundKitTypes.PackedIdentity memory p) {
                return (true, p.data);
            } catch {
                return (false, 0);
            }
        }
        // internal storage
        return (true, _identityPacked[account]);
    }

    function _decode(uint256 packed)
        internal
        pure
        returns (uint16 jurisdiction, uint8 tier, uint32 flags, uint40 expiry)
    {
        jurisdiction = uint16(packed);
        tier = uint8(packed >> 16);
        flags = uint32(packed >> 24);
        expiry = uint40(packed >> 56);
    }

    function _isExpired(uint40 expiry) internal view returns (bool) {
        if (expiry == 0) return _flag(136);
        return uint256(expiry) <= block.timestamp;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IComplianceModule views (SHOULD NOT revert; return false if misconfigured)
    // ─────────────────────────────────────────────────────────────────────────────

    function canTransact(address account) public view override returns (bool) {
        if (account == address(0)) return false;

        (bool ok, uint256 packed) = _loadIdentity(account);
        if (!ok) return false;

        (uint16 juris,, uint32 flags, uint40 expiry) = _decode(packed);

        if ((flags & FLAG_BLOCKLISTED) != 0) return false;
        if ((flags & FLAG_SANCTIONED) != 0) return false;

        if (_flag(0)) {
            if ((flags & FLAG_ALLOWLISTED) == 0) return false;
        }

        if (_flag(1)) {
            if (_isExpired(expiry)) return false;
        }

        if (_flag(2)) {
            if (jurisdictionBlocked[juris]) return false;
        }

        return true;
    }

    function _safeBalanceOf(address token, address account) internal view returns (bool ok, uint256 bal) {
        // fail-closed & no-revert: EOA / non-standard tokens return (false,0)
        (bool success, bytes memory data) =
            token.staticcall(abi.encodeWithSelector(IERC20Balance.balanceOf.selector, account));
        if (!success || data.length < 32) return (false, 0);
        bal = abi.decode(data, (uint256));
        return (true, bal);
    }

    function _holdingCapOK(address to, uint256 amount) internal view returns (bool) {
        uint256 cap = accountHoldingCap[to];
        if (cap == 0) {
            (bool okT, uint256 packT) = _loadIdentity(to);
            if (!okT) return false;
            (, uint8 tierT,,) = _decode(packT);
            cap = tierHoldingCap[tierT];
        }
        if (cap == 0) return true;

        address st = shareToken;
        if (st == address(0)) return false; // fail-closed

        (bool okBal, uint256 balTo) = _safeBalanceOf(st, to);
        if (!okBal) return false;

        if (balTo > type(uint256).max - amount) return false;
        return (balTo + amount) <= cap;
    }

    function _dailyOutCapOK(address from, uint256 amount) internal view returns (bool) {
        uint256 cap = accountDailyOutCap[from];
        if (cap == 0) {
            (bool okF, uint256 packF) = _loadIdentity(from);
            if (!okF) return false;
            (, uint8 tierF,,) = _decode(packF);
            cap = tierDailyOutCap[tierF];
        }
        if (cap == 0) return true;

        (, uint224 spent) = _dailySpent(from);
        if (spent > cap) return false;
        uint256 remaining = cap - uint256(spent);
        return amount <= remaining && amount <= type(uint224).max - uint256(spent);
    }

    function _canTransactReason(address account, bool isFrom)
        internal
        view
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        (bool okI, uint256 packed) = _loadIdentity(account);
        if (!okI) return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);

        (uint16 juris,, uint32 flags, uint40 expiry) = _decode(packed);

        FundKitTypes.BlockReason who = isFrom
            ? FundKitTypes.BlockReason.FROM_CANNOT_TRANSACT
            : FundKitTypes.BlockReason.TO_CANNOT_TRANSACT;

        if ((flags & (FLAG_BLOCKLISTED | FLAG_SANCTIONED)) != 0) return (false, who);
        if (_flag(0) && (flags & FLAG_ALLOWLISTED) == 0) return (false, who);
        if (_flag(1) && _isExpired(expiry)) return (false, who);
        if (_flag(2) && jurisdictionBlocked[juris]) return (false, who);

        return (true, FundKitTypes.BlockReason.OK);
    }

    function _holdingCapReason(address to, uint256 amount)
        internal
        view
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        if (_holdingCapOK(to, amount)) return (true, FundKitTypes.BlockReason.OK);
        return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);
    }

    function _dailyOutCapReason(address from, uint256 amount)
        internal
        view
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        if (_dailyOutCapOK(from, amount)) return (true, FundKitTypes.BlockReason.OK);
        return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);
    }

    function canTransfer(address from, address to, uint256 amount) external view override returns (bool) {
        // amount == 0: allow unless addresses invalid; token still checks from/to.
        if (from == address(0) || to == address(0)) return false;

        // Defensive: include canTransact checks here as well.
        if (!canTransact(from)) return false;
        if (!canTransact(to)) return false;

        // Lockups
        if ((_flag(5) || _flag(6)) && lockupUntil[from] > uint64(block.timestamp)) return false;

        bool holdingCaps = _flag(3);
        bool dailyCaps = _flag(4);
        if (!holdingCaps && !dailyCaps) return true;

        if (holdingCaps && from != to && !_holdingCapOK(to, amount)) return false;
        if (dailyCaps && !_dailyOutCapOK(from, amount)) return false;

        return true;
    }

    function transferStatus(address from, address to, uint256 amount)
        external
        view
        override
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        if (from == address(0) || to == address(0)) {
            return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);
        }

        (bool okF, FundKitTypes.BlockReason rF) = _canTransactReason(from, true);
        if (!okF) return (false, rF);

        (bool okT, FundKitTypes.BlockReason rT) = _canTransactReason(to, false);
        if (!okT) return (false, rT);

        // Lockup
        if ((_flag(5) || _flag(6)) && lockupUntil[from] > uint64(block.timestamp)) {
            return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);
        }

        if (_flag(3) && from != to) {
            (bool okH, FundKitTypes.BlockReason rH) = _holdingCapReason(to, amount);
            if (!okH) return (false, rH);
        }

        if (_flag(4)) {
            (bool okD, FundKitTypes.BlockReason rD) = _dailyOutCapReason(from, amount);
            if (!okD) return (false, rD);
        }

        return (true, FundKitTypes.BlockReason.OK);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Hooks (mutable)
    // ─────────────────────────────────────────────────────────────────────────────

    function onTransfer(address from, address to, uint256 amount) external override {
        // Only the share token can mutate counters for actual token movements.
        if (msg.sender != shareToken) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        // Update daily out counters (sender).
        if (_flag(4)) {
            _consumeDailyOut(from, amount);
        }

        // Optional: you can set recipient lockup on inbound transfers if desired (not default).
        // Keeping minimal: no lockup on plain transfers by default.
        to;
    }

    function onMint(
        address to,
        uint256 /*amount*/
    )
        external
        override
    {
        if (msg.sender != shareToken) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        // Optional holding cap enforcement on mint (recommended in funds).
        if (_flag(3)) {
            // If shareToken unset, fail hard: mint path should revert (safer).
            address st = shareToken;
            if (st == address(0)) revert FundKitErrors.FundKit_InvalidModule();

            (bool okT, uint256 packT) = _loadIdentity(to);
            if (!okT) revert FundKitErrors.FundKit_InvalidModule();
            (, uint8 tierT,,) = _decode(packT);

            uint256 cap = accountHoldingCap[to];
            if (cap == 0) cap = tierHoldingCap[tierT];
            if (cap != 0) {
                uint256 balTo = IERC20Balance(st).balanceOf(to);

                // NOTE: CompliantFundShare calls this hook *after* updating balances.
                // Therefore `balanceOf(to)` already includes this mint amount.
                if (balTo > cap) revert FundKitErrors.FundKit_NotAuthorized();
            }
        }

        // Lockup from mint (if configured)
        if (_flag(6)) {
            uint64 secs = lockupFromMintSeconds();
            if (secs != 0) _extendLockup(to, uint64(block.timestamp) + secs);
        }
    }

    function onBurn(address from, uint256 amount) external view override {
        if (msg.sender != shareToken) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        // Typically no counters required; daily spent stays as-is (conservative).
        from;
        amount;
    }

    function onForcedTransfer(address from, address to, uint256 amount) external override {
        if (msg.sender != shareToken) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        // Only count forced transfers into daily caps if policy says so.
        if (_flag(7) && _flag(4)) {
            _consumeDailyOut(from, amount);
        }

        to;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Daily cap accounting (packed day+spent)
    // ─────────────────────────────────────────────────────────────────────────────

    function _today() internal view returns (uint32) {
        return uint32(block.timestamp / 1 days);
    }

    function _dailySpent(address account) internal view returns (uint32 day, uint224 spent) {
        uint256 packed = _dailyOutPacked[account];
        day = uint32(packed >> 224);
        spent = uint224(packed);
        uint32 today = _today();
        if (day != today) {
            // reset semantics in view
            day = today;
            spent = 0;
        }
    }

    function _consumeDailyOut(address from, uint256 amount) internal {
        if (from == address(0) || amount == 0) return;

        // Determine cap (if 0 => no cap enforced for this sender)
        uint256 cap = accountDailyOutCap[from];
        if (cap == 0) {
            (bool okF, uint256 packF) = _loadIdentity(from);
            if (!okF) revert FundKitErrors.FundKit_InvalidModule();
            (, uint8 tierF,,) = _decode(packF);
            cap = tierDailyOutCap[tierF];
        }
        if (cap == 0) return;

        uint32 today = _today();
        uint256 packed = _dailyOutPacked[from];
        uint32 day = uint32(packed >> 224);
        uint256 spent = uint224(packed);

        if (day != today) {
            day = today;
            spent = 0;
        }

        // Enforce
        uint256 newSpent = spent + amount;
        if (newSpent > cap || newSpent > type(uint224).max) revert FundKitErrors.FundKit_NotAuthorized();

        // Pack back
        // top 32 bits = day, low 224 bits = spent
        _dailyOutPacked[from] = (uint256(day) << 224) | uint224(newSpent);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Debug/ops helpers (optional)
    // ─────────────────────────────────────────────────────────────────────────────

    function identityPackedOf(address account) external view returns (uint256) {
        (bool ok, uint256 packed) = _loadIdentity(account);
        return ok ? packed : 0;
    }

    function dailyOutState(address account) external view returns (uint32 day, uint224 spent) {
        return _dailySpent(account);
    }
}
