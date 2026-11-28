// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {IFundKitCore} from "../interfaces/fundkit/IFundKitCore.sol";
import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";

import {IComplianceModule} from "../interfaces/fundkit/IComplianceModule.sol";
import {IFreezeModule} from "../interfaces/fundkit/IFreezeModule.sol";
import {IForcedTransferModule} from "../interfaces/fundkit/IForcedTransferModule.sol";
import {INavOracle} from "../interfaces/fundkit/INavOracle.sol";
import {ICustodyOracle} from "../interfaces/fundkit/ICustodyOracle.sol";
import {IYieldModule} from "../interfaces/fundkit/IYieldModule.sol";
import {ISettlementQueue} from "../interfaces/fundkit/ISettlementQueue.sol";
import {IProofRegistry} from "../interfaces/fundkit/IProofRegistry.sol";
import {IDocumentRegistry} from "../interfaces/fundkit/IDocumentRegistry.sol";
import {IGuardian} from "../interfaces/fundkit/IGuardian.sol";
import {IMintBurnShare} from "../interfaces/fundkit/IMintBurnShare.sol";

/// @notice ERC-165 minimal.
interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @notice ERC-7943 fungible interface (as per EIP-7943).
interface IERC7943Fungible is IERC165 {
    event ForcedTransfer(address indexed from, address indexed to, uint256 amount);
    event Frozen(address indexed account, uint256 amount);

    error ERC7943CannotSend(address account);
    error ERC7943CannotReceive(address account);
    error ERC7943CannotTransfer(address from, address to, uint256 amount);
    error ERC7943InsufficientUnfrozenBalance(address account, uint256 amount, uint256 unfrozen);

    function forcedTransfer(address from, address to, uint256 amount) external returns (bool result);
    function setFrozenTokens(address account, uint256 amount) external returns (bool result);
    function canSend(address account) external view returns (bool allowed);
    function canReceive(address account) external view returns (bool allowed);
    function getFrozenTokens(address account) external view returns (uint256 amount);
    function canTransfer(address from, address to, uint256 amount) external view returns (bool allowed);
}

/// @notice Minimal RoleManager interface expected by this token (implemented later by RoleManager.sol).
interface IRoleManagerLike {
    function hasRole(bytes32 role, address account) external view returns (bool);
}

/// @notice ERC-20 + ERC-7943 (fungible) core share token for ERC7943-FundKit.
///         - ERC-7943 views NEVER revert (fail-closed on module failures).
///         - Transfers enforce: pause -> unfrozen -> canTransact(from/to) -> compliance canTransfer.
///         - setFrozenTokens/forcedTransfer emit ERC-7943 events from THIS token address.
///         - Module addresses + view gas limits are managed via IFundKitCore.
contract CompliantFundShare is IERC7943Fungible, IFundKitCore, IMintBurnShare {
    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-20
    // ─────────────────────────────────────────────────────────────────────────────

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    error ERC20InvalidSender(address sender);
    error ERC20InvalidReceiver(address receiver);
    error ERC20InsufficientBalance(address from, uint256 amount, uint256 balance);
    error ERC20InsufficientAllowance(address spender, uint256 amount, uint256 allowance);

    string public name;
    string public symbol;

    uint256 public totalSupply;
    uint256 public supplyNonce;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    // ─────────────────────────────────────────────────────────────────────────────
    // Roles (frozen constants; RoleManager should reuse the same values)
    // ─────────────────────────────────────────────────────────────────────────────

    bytes32 internal constant DEFAULT_ADMIN_ROLE = bytes32(0);
    bytes32 internal constant FUND_MANAGER_ROLE = keccak256("FUND_MANAGER");
    bytes32 internal constant COMPLIANCE_OFFICER_ROLE = keccak256("COMPLIANCE_OFFICER");
    bytes32 internal constant REGULATOR_ENFORCER_ROLE = keccak256("REGULATOR_ENFORCER");
    bytes32 internal constant GUARDIAN_ROLE = keccak256("GUARDIAN");

    // ─────────────────────────────────────────────────────────────────────────────
    // Config (packed)
    // ─────────────────────────────────────────────────────────────────────────────

    struct Config {
        uint32 viewGasCompliance; // stipend for compliance staticcalls in ERC-7943 views
        uint32 viewGasCustody; // stipend for custody staticcalls in views (not used yet here)
        uint8 decimals; // ERC-20 decimals
        bool enforceCanTransactOnMint; // mint checks canTransact(to)
        bool burnCanBypassFrozen; // permissioned burn may burn frozen (updates frozen + emits Frozen)
        bool forcedBypassCanTransfer; // forcedTransfer bypasses compliance canTransfer (still checks canTransact(to))
    }

    Config private _cfg;
    uint64 public lastSupplyChangeTimestamp;
    bool private _initialized;
    bool transient private _entered;
    error Share_Reentrancy();
    error Share_InvalidPermit();
    mapping(address => uint256) public nonces;
    bytes32 private constant _PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 private constant _DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    uint256 private constant _HALF_ORDER = 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    modifier nonReentrant() {
        if (_entered) revert Share_Reentrancy();
        _entered = true;
        _;
        _entered = false;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (fallback when roleManager == 0); two-step key rotation
    // ─────────────────────────────────────────────────────────────────────────────

    address public owner;
    address public pendingOwner;

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    // ─────────────────────────────────────────────────────────────────────────────
    // FundKit module wiring (IFundKitCore)
    // ─────────────────────────────────────────────────────────────────────────────

    address public override complianceModule;
    address public override freezeModule;
    address public override forcedTransferModule;
    address public override navOracle;
    address public override custodyOracle;
    address public override yieldModule;
    address public override settlementQueue;
    address public override proofRegistry;
    address public override documentRegistry;
    address public override guardian;

    event ModuleUpdated(bytes32 indexed moduleId, address indexed oldModule, address indexed newModule);
    event ViewGasLimitsUpdated(uint32 gasCompliance, uint32 gasCustody);

    // Additional wiring (not part of IFundKitCore but needed operationally)
    address public roleManager; // optional
    address public fundManager; // optional (if you prefer address-based auth)

    event RoleManagerUpdated(address indexed oldRoleManager, address indexed newRoleManager);
    event FundManagerUpdated(address indexed oldFundManager, address indexed newFundManager);

    // ─────────────────────────────────────────────────────────────────────────────
    // Pause (kept in core for simplicity; guardian/multisig will call these)
    // ─────────────────────────────────────────────────────────────────────────────

    bool public transfersPaused;
    bool public fundOpsPaused;
    bool public oraclePaused;

    event PauseTransfers(bool paused);
    event PauseFundOps(bool paused);
    event PauseOracle(bool paused);

    // ─────────────────────────────────────────────────────────────────────────────
    // Constructor / initializer
    // ─────────────────────────────────────────────────────────────────────────────

    struct InitParams {
        string name;
        string symbol;
        uint8 decimals;
        address owner;
        address roleManager;
        address fundManager;
        address compliance;
        address freeze;
        address forced;
        address navOracle;
        address custodyOracle;
        address yieldModule;
        address settlementQueue;
        address proofRegistry;
        address documentRegistry;
        address guardian;
    }

    // Constructor / initializer
    // - Single struct arg to avoid legacy codegen stack-too-deep when passing many params.
    constructor(InitParams memory p) {
        _initialize(p);
    }

    /// @notice One-time initializer for atomically deployed EIP-1167 clones. No upgrade mechanism.
    function initialize(InitParams calldata p) external {
        InitParams memory pm = p;
        _initialize(pm);
    }

    function _initialize(InitParams memory p) internal {
        if (_initialized) revert FundKitErrors.FundKit_InvalidMode(); // reuse: "already initialized"
        _initialized = true;

        name = p.name;
        symbol = p.symbol;

        if (p.owner == address(0)) revert ERC20InvalidSender(address(0));
        if (p.decimals > 18) revert FundKitErrors.FundKit_InvalidMode();
        owner = p.owner;

        roleManager = p.roleManager;
        fundManager = p.fundManager;

        _cfg = Config({
            viewGasCompliance: FundKitTypes.DEFAULT_GAS_COMPLIANCE_VIEW,
            viewGasCustody: FundKitTypes.DEFAULT_GAS_CUSTODY_VIEW,
            decimals: p.decimals,
            enforceCanTransactOnMint: true,
            burnCanBypassFrozen: false,
            forcedBypassCanTransfer: true
        });

        // Set modules (allow zero for optional ones; compliance is expected non-zero in production)
        _setModuleInternal(FundKitTypes.MODULE_COMPLIANCE, p.compliance, true);
        _setModuleInternal(FundKitTypes.MODULE_FREEZE, p.freeze, false);
        _setModuleInternal(FundKitTypes.MODULE_FORCED_XFER, p.forced, false);
        _setModuleInternal(FundKitTypes.MODULE_NAV_ORACLE, p.navOracle, false);
        _setModuleInternal(FundKitTypes.MODULE_CUSTODY, p.custodyOracle, false);
        _setModuleInternal(FundKitTypes.MODULE_YIELD, p.yieldModule, false);
        _setModuleInternal(FundKitTypes.MODULE_QUEUE, p.settlementQueue, false);
        _setModuleInternal(FundKitTypes.MODULE_PROOFS, p.proofRegistry, false);
        _setModuleInternal(FundKitTypes.MODULE_DOCS, p.documentRegistry, false);
        _setModuleInternal(FundKitTypes.MODULE_GUARDIAN, p.guardian, false);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-20 metadata
    // ─────────────────────────────────────────────────────────────────────────────

    function decimals() public view returns (uint8) {
        return _cfg.decimals;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin / auth helpers
    // ─────────────────────────────────────────────────────────────────────────────

    modifier onlyOwnerOrRole(bytes32 role) {
        if (!_isOwnerOrRole(role, msg.sender)) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyAdmin() {
        if (!_isOwnerOrRole(DEFAULT_ADMIN_ROLE, msg.sender)) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyFundManager() {
        // Either explicit fundManager address OR role-based
        if (msg.sender == fundManager) {
            _;
            return;
        }
        // Once a manager is configured, roles cannot bypass its asset accounting.
        if (fundManager != address(0)) revert FundKitErrors.FundKit_NotAuthorized();
        if (roleManager != address(0)) {
            if (IRoleManagerLike(roleManager).hasRole(FUND_MANAGER_ROLE, msg.sender)) {
                _;
                return;
            }
        }
        revert FundKitErrors.FundKit_NotAuthorized();
    }

    function _isOwnerOrRole(bytes32 role, address caller) internal view returns (bool) {
        if (caller == owner) return true;
        address rm = roleManager;
        if (rm == address(0)) return false;
        return IRoleManagerLike(rm).hasRole(role, caller);
    }

    // Ownership two-step
    function transferOwnership(address newOwner) external {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        if (newOwner == address(0)) revert ERC20InvalidReceiver(address(0));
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

    // Optional wiring setters
    function setRoleManager(address newRoleManager) external {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        address old = roleManager;
        roleManager = newRoleManager;
        emit RoleManagerUpdated(old, newRoleManager);
    }

    function setFundManager(address newFundManager) external onlyAdmin {
        address old = fundManager;
        if (old != newFundManager) {
            if (supplyNonce != 0) revert FundKitErrors.FundKit_InvalidMode();
            if (old.code.length != 0) {
                // A failed/underfunded probe is NOT evidence that the manager is unbound.
                // Start with address(0) for two-phase deployment, or initialize atomically.
                (bool ok, uint256 managedShare) =
                    _staticUint(old, abi.encodeWithSignature("shareToken()"), 100_000);
                if (!ok || managedShare > type(uint160).max || managedShare == uint256(uint160(address(this)))) {
                    revert FundKitErrors.FundKit_InvalidMode();
                }
            }
        }
        fundManager = newFundManager;
        emit FundManagerUpdated(old, newFundManager);
    }

    // Pause controls (called by guardian/multisig)
    function pauseTransfers(bool paused) external {
        if (!_isOwnerOrRole(paused ? GUARDIAN_ROLE : DEFAULT_ADMIN_ROLE, msg.sender)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        transfersPaused = paused;
        emit PauseTransfers(paused);
    }

    function pauseFundOps(bool paused) external {
        if (!_isOwnerOrRole(paused ? GUARDIAN_ROLE : DEFAULT_ADMIN_ROLE, msg.sender)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        fundOpsPaused = paused;
        emit PauseFundOps(paused);
    }

    function pauseOracle(bool paused) external {
        if (!_isOwnerOrRole(paused ? GUARDIAN_ROLE : DEFAULT_ADMIN_ROLE, msg.sender)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        oraclePaused = paused;
        emit PauseOracle(paused);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitCore: view gas limits
    // ─────────────────────────────────────────────────────────────────────────────

    function viewGasCompliance() external view override returns (uint32) {
        return _cfg.viewGasCompliance;
    }

    function viewGasCustody() external view override returns (uint32) {
        return _cfg.viewGasCustody;
    }

    function setViewGasLimits(uint32 gasCompliance, uint32 gasCustody) external override onlyAdmin {
        // Zero explicitly disables the corresponding bounded probe (fail closed).
        _cfg.viewGasCompliance = gasCompliance;
        _cfg.viewGasCustody = gasCustody;
        emit ViewGasLimitsUpdated(gasCompliance, gasCustody);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitCore: module setters (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function setComplianceModule(address module) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_COMPLIANCE, module, true);
    }

    function setFreezeModule(address module) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_FREEZE, module, false);
    }

    function setForcedTransferModule(address module) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_FORCED_XFER, module, false);
    }

    function setNavOracle(address oracle) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_NAV_ORACLE, oracle, false);
    }

    function setCustodyOracle(address oracle) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_CUSTODY, oracle, false);
    }

    function setYieldModule(address module) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_YIELD, module, false);
    }

    function setSettlementQueue(address queue) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_QUEUE, queue, false);
    }

    function setProofRegistry(address registry) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_PROOFS, registry, false);
    }

    function setDocumentRegistry(address registry) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_DOCS, registry, false);
    }

    function setGuardian(address newGuardian) external override onlyAdmin {
        _setModuleInternal(FundKitTypes.MODULE_GUARDIAN, newGuardian, false);
    }

    function _setModuleInternal(bytes32 moduleId, address newModule, bool required) internal {
        if (required && newModule == address(0)) revert FundKitErrors.FundKit_InvalidModule();

        // Allow disabling optional modules.
        if (newModule != address(0)) {
            // Validate module ID + api version.
            // If the target is not a contract or doesn't implement IFundKitModule, this will revert/fail.
            bytes32 mid = bytes32(0);
            uint64 ver = 0;
            try IFundKitModule(newModule).moduleId() returns (bytes32 x) {
                mid = x;
            } catch {
                revert FundKitErrors.FundKit_InvalidModule();
            }
            if (mid != moduleId) revert FundKitErrors.FundKit_InvalidModule();

            try IFundKitModule(newModule).apiVersion() returns (uint64 v) {
                ver = v;
            } catch {
                revert FundKitErrors.FundKit_InvalidApiVersion();
            }
            if (ver != FundKitTypes.API_VERSION) revert FundKitErrors.FundKit_InvalidApiVersion();
        }

        // Assign to the correct storage slot
        if (moduleId == FundKitTypes.MODULE_COMPLIANCE) {
            address old = complianceModule;
            complianceModule = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_FREEZE) {
            address old = freezeModule;
            freezeModule = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_FORCED_XFER) {
            address old = forcedTransferModule;
            forcedTransferModule = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_NAV_ORACLE) {
            address old = navOracle;
            navOracle = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_CUSTODY) {
            address old = custodyOracle;
            custodyOracle = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_YIELD) {
            address old = yieldModule;
            if (old != newModule && (old != address(0) || supplyNonce != 0)) {
                revert FundKitErrors.FundKit_InvalidMode();
            }
            if (newModule != address(0) && fundManager.code.length != 0) {
                (bool ok, uint256 managerMode) =
                    _staticUint(fundManager, abi.encodeWithSignature("mode()"), 100_000);
                if (!ok || managerMode != 0) revert FundKitErrors.FundKit_InvalidMode();
            }
            yieldModule = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_QUEUE) {
            address old = settlementQueue;
            settlementQueue = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_PROOFS) {
            address old = proofRegistry;
            proofRegistry = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_DOCS) {
            address old = documentRegistry;
            documentRegistry = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }
        if (moduleId == FundKitTypes.MODULE_GUARDIAN) {
            address old = guardian;
            guardian = newModule;
            emit ModuleUpdated(moduleId, old, newModule);
            return;
        }

        revert FundKitErrors.FundKit_InvalidModule();
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-165
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev Current ERC-7943 plus the legacy canTransact interface for existing integrations.
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC-165
            || interfaceId == 0x3edbb4c4 // IERC7943Fungible
            || interfaceId == 0x29388973; // Legacy interface
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-7943 views (NEVER revert; fail-closed)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Legacy account view retains pause semantics for compatibility.
    function canTransact(address account) external view returns (bool allowed) {
        return !transfersPaused && _eligible(account);
    }

    function canSend(address account) public view override returns (bool) {
        return _eligible(account);
    }

    function canReceive(address account) public view override returns (bool) {
        return _eligible(account);
    }

    function _eligible(address account) internal view returns (bool) {
        address cm = complianceModule;
        if (cm == address(0) || account == address(0)) return false;
        return _staticBoolOk(
            cm,
            abi.encodeWithSelector(IComplianceModule.canTransact.selector, account),
            _cfg.viewGasCompliance
        );
    }

    function getFrozenTokens(address account) public view override returns (uint256 amount) {
        address fm = freezeModule;
        if (fm == address(0) || account == address(0)) return 0;
        (bool ok, uint256 ret) = _staticUint(
            fm,
            abi.encodeWithSelector(IFreezeModule.getFrozenTokens.selector, account),
            _cfg.viewGasCompliance
        );
        return ok ? ret : balanceOf[account];
    }

    function canTransfer(address from, address to, uint256 amount)
        external
        view
        override
        returns (bool allowed)
    {
        if (transfersPaused) return false;
        if (from == address(0) || to == address(0)) return false;

        if (to == fundManager && msg.sender != fundManager) return false;
        // A frozen quantity is a permissioned restriction. An ordinary balance
        // shortage with no freeze is left to ERC-20 (ERC-7943 section 3.1).
        address fm = freezeModule;
        if (fm != address(0)) {
            (bool ok, uint256 frozen) = _staticUint(
                fm,
                abi.encodeWithSelector(IFreezeModule.getFrozenTokens.selector, from),
                _cfg.viewGasCompliance
            );
            if (!ok) return false;
            if (frozen != 0) {
                uint256 bal = balanceOf[from];
                uint256 unfrozen = bal > frozen ? bal - frozen : 0;
                if (amount > unfrozen) return false;
            }
        }

        address cm = complianceModule;
        if (cm == address(0)) return false;

        uint32 gl = _cfg.viewGasCompliance;

        // MUST check canTransact(from/to) and policy canTransfer. Views fail-closed if module call fails.
        if (!_staticBoolOk(cm, abi.encodeWithSelector(IComplianceModule.canTransact.selector, from), gl)) {
            return false;
        }
        if (!_staticBoolOk(cm, abi.encodeWithSelector(IComplianceModule.canTransact.selector, to), gl)) {
            return false;
        }
        if (!_staticBoolOk(
                cm, abi.encodeWithSelector(IComplianceModule.canTransfer.selector, from, to, amount), gl
            )) return false;

        return true;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-7943 admin functions (emit events from token address)
    // ─────────────────────────────────────────────────────────────────────────────

    function setFrozenTokens(address account, uint256 amount)
        external
        override
        nonReentrant
        returns (bool result)
    {
        if (
            !_isOwnerOrRole(COMPLIANCE_OFFICER_ROLE, msg.sender)
                && !_isOwnerOrRole(REGULATOR_ENFORCER_ROLE, msg.sender)
        ) revert FundKitErrors.FundKit_NotAuthorized();
        return _setFrozenValidated(account, amount);
    }

    /// @notice Canonical event path for the freeze module's authenticated administrative helpers.
    function setFrozenTokensFromModule(address account, uint256 amount) external nonReentrant returns (bool) {
        if (msg.sender != freezeModule) revert FundKitErrors.FundKit_NotAuthorized();
        return _setFrozenValidated(account, amount);
    }

    function _setFrozenValidated(address account, uint256 amount) internal returns (bool) {
        if (account == fundManager) revert FundKitErrors.FundKit_NotAuthorized();
        address fm = freezeModule;
        if (fm == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        IFreezeModule(fm).setFrozenTokens(account, amount);
        emit Frozen(account, amount);
        return true;
    }

    function forcedTransfer(address from, address to, uint256 amount)
        external
        override
        nonReentrant
        returns (bool result)
    {
        if (from == to || from == fundManager || to == fundManager) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        if (!_isOwnerOrRole(REGULATOR_ENFORCER_ROLE, msg.sender)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        if (from == address(0)) revert ERC20InvalidSender(address(0));
        if (to == address(0)) revert ERC20InvalidReceiver(address(0));
        if (transfersPaused) revert FundKitErrors.FundKit_Paused();

        uint256 bal = balanceOf[from];
        if (bal < amount) revert ERC20InsufficientBalance(from, amount, bal);

        // SHOULD at least check canTransact(to).
        address cm = complianceModule;
        if (cm != address(0)) {
            bool ok = _eligible(to);
            if (!ok) revert ERC7943CannotReceive(to);
        } else {
            // fail-closed if compliance missing
            revert FundKitErrors.FundKit_InvalidModule();
        }

        // If bypassing canTransfer and we are consuming frozen tokens, MUST unfreeze first and emit Frozen
        // before the ERC-20 Transfer event.
        if (_cfg.forcedBypassCanTransfer) {
            address fm = freezeModule;
            if (fm != address(0)) {
                uint256 frozen = _frozenStrict(from); // can be > balance
                uint256 unfrozen = bal > frozen ? (bal - frozen) : 0;
                if (amount > unfrozen) {
                    uint256 requiredUnfreeze = amount - unfrozen;
                    uint256 newFrozen = frozen > requiredUnfreeze ? (frozen - requiredUnfreeze) : 0;
                    IFreezeModule(fm).setFrozenTokens(from, newFrozen);
                    emit Frozen(from, newFrozen);
                }
            }
        } else {
            // Multi-party style: respect full canTransfer (including frozen + policy)
            if (!this.canTransfer(from, to, amount)) revert ERC7943CannotTransfer(from, to, amount);
        }

        // Optional external forced-transfer controller (for audit trail / extra auth / proofs).
        // If configured, we call it first (it may revert if it wants to enforce extra requirements),
        // but token itself always performs the canonical balance move and emits canonical events.
        address ftm = forcedTransferModule;
        if (ftm != address(0)) {
            IForcedTransferModule(ftm).forcedTransfer(from, to, amount);
        }

        _move(from, to, amount);
        emit ForcedTransfer(from, to, amount);

        // Post-hooks for accounting (can revert to block forced transfer if desired by module)
        IComplianceModule(cm).onForcedTransfer(from, to, amount);
        _yieldOnTransfer(from, to, amount);

        return true;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-20 core
    // ─────────────────────────────────────────────────────────────────────────────

    function approve(address spender, uint256 amount) external returns (bool) {
        if (spender == address(0)) revert ERC20InvalidReceiver(address(0));
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(
            abi.encode(_DOMAIN_TYPEHASH, keccak256(bytes(name)), keccak256("1"), block.chainid, address(this))
        );
    }

    /// @notice EIP-2612 approves spending only; it does not authorize a redemption beneficiary.
    function permit(
        address holder,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        if (
            holder == address(0) || spender == address(0) || block.timestamp > deadline
                || (v != 27 && v != 28) || uint256(s) == 0 || uint256(s) > _HALF_ORDER
        ) revert Share_InvalidPermit();
        uint256 nonce = nonces[holder];
        bytes32 structHash = keccak256(abi.encode(_PERMIT_TYPEHASH, holder, spender, value, nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        if (ecrecover(digest, v, r, s) != holder) revert Share_InvalidPermit();
        nonces[holder] = nonce + 1;
        allowance[holder][spender] = value;
        emit Approval(holder, spender, value);
    }

    function transfer(address to, uint256 amount) external nonReentrant returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external nonReentrant returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert ERC20InsufficientAllowance(msg.sender, amount, allowed);
            unchecked {
                allowance[from][msg.sender] = allowed - amount;
            }
            emit Approval(from, msg.sender, allowance[from][msg.sender]);
        }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        if (to == fundManager && msg.sender != fundManager) revert FundKitErrors.FundKit_NotAuthorized();
        if (transfersPaused) revert FundKitErrors.FundKit_Paused();
        if (from == address(0)) revert ERC20InvalidSender(address(0));
        if (to == address(0)) revert ERC20InvalidReceiver(address(0));

        uint256 bal = balanceOf[from];
        if (bal < amount) revert ERC20InsufficientBalance(from, amount, bal);

        // Frozen enforcement (MUST for canTransfer semantics)
        uint256 frozen = _frozenStrict(from);
        uint256 unfrozen = bal > frozen ? (bal - frozen) : 0;
        if (amount > unfrozen) {
            // amount <= bal already holds, so this is the canonical ERC-7943 case
            revert ERC7943InsufficientUnfrozenBalance(from, amount, unfrozen);
        }

        // Compliance checks
        address cm = complianceModule;
        if (cm == address(0)) revert FundKitErrors.FundKit_InvalidModule();

        if (!_eligible(from)) revert ERC7943CannotSend(from);
        if (!_eligible(to)) revert ERC7943CannotReceive(to);

        if (!_staticBoolOk(
                cm,
                abi.encodeWithSelector(IComplianceModule.canTransfer.selector, from, to, amount),
                _cfg.viewGasCompliance
            )) revert ERC7943CannotTransfer(from, to, amount);

        _move(from, to, amount);

        // Post hooks (can revert)
        IComplianceModule(cm).onTransfer(from, to, amount);
        _yieldOnTransfer(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) internal {
        // CEI: write balances first, then emit.
        unchecked {
            balanceOf[from] = balanceOf[from] - amount;
            balanceOf[to] = balanceOf[to] + amount;
        }
        emit Transfer(from, to, amount);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Mint/Burn (FundManager-facing) — IMintBurnShare
    // ─────────────────────────────────────────────────────────────────────────────

    function mint(address to, uint256 amount) external override onlyFundManager nonReentrant {
        if (fundOpsPaused) revert FundKitErrors.FundKit_Paused();
        if (to == address(0)) revert ERC20InvalidReceiver(address(0));
        if (amount == 0) return;

        if (_cfg.enforceCanTransactOnMint) {
            address cm = complianceModule;
            if (cm == address(0)) revert FundKitErrors.FundKit_InvalidModule();
            if (!_eligible(to)) revert ERC7943CannotReceive(to);
        }

        supplyNonce += 1;
        lastSupplyChangeTimestamp = uint64(block.timestamp);
        totalSupply += amount;
        unchecked {
            balanceOf[to] += amount;
        }
        emit Transfer(address(0), to, amount);

        address cm2 = complianceModule;
        if (cm2 != address(0)) IComplianceModule(cm2).onMint(to, amount);
        _yieldOnMint(to, amount);
    }

    function burn(address from, uint256 amount) external override onlyFundManager nonReentrant {
        if (fundOpsPaused) revert FundKitErrors.FundKit_Paused();
        if (from == address(0)) revert ERC20InvalidSender(address(0));
        if (amount == 0) return;

        uint256 bal = balanceOf[from];
        if (bal < amount) revert ERC20InsufficientBalance(from, amount, bal);

        address cm = complianceModule;
        if (cm == address(0)) revert FundKitErrors.FundKit_InvalidModule();

        // Permissioned burn: by default respect frozen; optionally bypass with proper Frozen update (EIP-7943).
        uint256 frozen = _frozenStrict(from);
        uint256 unfrozen = bal > frozen ? (bal - frozen) : 0;

        if (!_cfg.burnCanBypassFrozen) {
            if (amount > unfrozen) revert ERC7943InsufficientUnfrozenBalance(from, amount, unfrozen);
        } else {
            if (amount > unfrozen) {
                // MUST update frozen status accordingly and emit Frozen before base Transfer (burn) event.
                uint256 requiredUnfreeze = amount - unfrozen;
                uint256 newFrozen = frozen > requiredUnfreeze ? (frozen - requiredUnfreeze) : 0;
                address fm = freezeModule;
                if (fm == address(0)) revert FundKitErrors.FundKit_InvalidModule();
                IFreezeModule(fm).setFrozenTokens(from, newFrozen);
                emit Frozen(from, newFrozen);
            }
        }

        // Burn may bypass canTransact(from) in permissioned contexts; we keep it configurable via compliance module.
        // Here we still do the check (safer default).
        if (!_eligible(from)) revert ERC7943CannotSend(from);

        unchecked {
            balanceOf[from] = bal - amount;
            totalSupply -= amount;
            supplyNonce += 1;
        }
        lastSupplyChangeTimestamp = uint64(block.timestamp);
        emit Transfer(from, address(0), amount);

        IComplianceModule(cm).onBurn(from, amount);
        _yieldOnBurn(from, amount);
    }

    // Optional config toggles (admin)
    function setMintEnforcesCanTransact(bool on) external onlyAdmin {
        _cfg.enforceCanTransactOnMint = on;
    }

    function setBurnCanBypassFrozen(bool on) external onlyAdmin {
        _cfg.burnCanBypassFrozen = on;
    }

    function setForcedBypassCanTransfer(bool on) external onlyAdmin {
        _cfg.forcedBypassCanTransfer = on;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Yield hooks (optional)
    // ─────────────────────────────────────────────────────────────────────────────

    function _yieldOnTransfer(address from, address to, uint256 amount) internal {
        address ym = yieldModule;
        if (ym != address(0)) {
            IYieldModule(ym).onTransfer(from, to, amount);
        }
    }

    function _yieldOnMint(address to, uint256 amount) internal {
        address ym = yieldModule;
        if (ym != address(0)) {
            IYieldModule(ym).onMint(to, amount);
        }
    }

    function _yieldOnBurn(address from, uint256 amount) internal {
        address ym = yieldModule;
        if (ym != address(0)) {
            IYieldModule(ym).onBurn(from, amount);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Freeze helper (strict vs view-safe)
    // ─────────────────────────────────────────────────────────────────────────────

    function _frozenStrict(address account) internal view returns (uint256) {
        address fm = freezeModule;
        if (fm == address(0)) return 0; // if unset, behave as no-freeze
        (bool ok, uint256 frozen) = _staticUint(
            fm,
            abi.encodeWithSelector(IFreezeModule.getFrozenTokens.selector, account),
            _cfg.viewGasCompliance
        );
        if (!ok) revert FundKitErrors.FundKit_InvalidModule();
        return frozen;
    }

    function unfrozenBalanceOf(address account) external view returns (uint256) {
        uint256 bal = balanceOf[account];
        uint256 frozen = getFrozenTokens(account);
        return bal > frozen ? (bal - frozen) : 0;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Safe staticcalls (memory-safe) for ERC-7943 views: NEVER revert, fail-closed.
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev Read-only probes cannot spend state-creation gas. Account for EIP-150 forwarding
    /// and reserve execution gas for access, decoding and the fail-closed return. This is a
    /// conservative availability guard, never a proof that a callee executed enough work.
    function _hasProbeGas(uint32 gasLimit) internal view returns (bool) {
        if (gasLimit == 0) return false;
        uint256 budget = uint256(gasLimit);
        return gasleft() >= budget + (budget + 62) / 63 + 30_000;
    }

    function _staticBoolOk(address target, bytes memory data, uint32 gasLimit) internal view returns (bool) {
        (bool ok, bool ret) = _staticBool(target, data, gasLimit);
        return ok && ret;
    }

    function _staticBool(address target, bytes memory data, uint32 gasLimit)
        internal
        view
        returns (bool ok, bool ret)
    {
        if (!_hasProbeGas(gasLimit)) return (false, false);
        uint256 r;
        assembly ("memory-safe") {
            let ptr := add(data, 0x20)
            let len := mload(data)
            let out := mload(0x40)

            ok := staticcall(gasLimit, target, ptr, len, out, 0x20)

            // require at least 32 bytes returned
            if ok {
                if iszero(eq(returndatasize(), 0x20)) {
                    ok := 0
                }
            }

            r := mload(out)
            mstore(0x40, add(out, 0x20))
        }
        if (r > 1) return (false, false);
        ret = (r == 1);
    }

    function _staticUint(address target, bytes memory data, uint32 gasLimit)
        internal
        view
        returns (bool ok, uint256 ret)
    {
        if (!_hasProbeGas(gasLimit)) return (false, 0);
        assembly ("memory-safe") {
            let ptr := add(data, 0x20)
            let len := mload(data)
            let out := mload(0x40)

            ok := staticcall(gasLimit, target, ptr, len, out, 0x20)

            if ok {
                if iszero(eq(returndatasize(), 0x20)) {
                    ok := 0
                }
            }

            ret := mload(out)
            mstore(0x40, add(out, 0x20))
        }
    }
}
