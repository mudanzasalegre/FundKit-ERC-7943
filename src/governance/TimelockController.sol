// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

/// @notice TimelockController (estilo OZ, pero sin dependencias OZ).
/// @dev
/// - Permite programar operaciones (schedule) con un delay mínimo.
/// - Ejecutar operaciones cuando están listas (execute).
/// - Cancelar operaciones (cancel).
/// - Gestión de roles (PROPOSER/EXECUTOR/CANCELLER/ADMIN).
/// - Only EXECUTOR_ROLE may be open to address(0); scheduling and administration stay restricted.
/// - updateMinDelay SOLO vía self-call (o sea: pasando por el timelock).
contract TimelockController {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error Timelock_AlreadyInitialized();
    error Timelock_InvalidAddress();
    error Timelock_InvalidParam();
    error Timelock_NotAuthorized();
    error Timelock_OperationAlreadyScheduled(bytes32 id);
    error Timelock_OperationNotScheduled(bytes32 id);
    error Timelock_OperationNotReady(bytes32 id, uint64 readyAt, uint64 nowTs);
    error Timelock_OperationDone(bytes32 id);
    error Timelock_MissingDependency(bytes32 predecessor);
    error Timelock_InsufficientDelay(uint64 provided, uint64 required);
    error Timelock_CallFailed(uint256 index, address target, bytes returndata);

    // ─────────────────────────────────────────────────────────────────────────────
    // Roles (AccessControl-like)
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 public constant TIMELOCK_ADMIN_ROLE = keccak256("TIMELOCK_ADMIN_ROLE");
    bytes32 public constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 public constant CANCELLER_ROLE = keccak256("CANCELLER_ROLE");

    struct RoleData {
        mapping(address => bool) members;
        bytes32 adminRole;
    }

    mapping(bytes32 => RoleData) private _roles;

    event RoleAdminChanged(
        bytes32 indexed role, bytes32 indexed previousAdminRole, bytes32 indexed newAdminRole
    );
    event RoleGranted(bytes32 indexed role, address indexed account, address indexed sender);
    event RoleRevoked(bytes32 indexed role, address indexed account, address indexed sender);

    function hasRole(bytes32 role, address account) public view returns (bool) {
        // Open execution does not imply open scheduling, cancellation or administration.
        return _roles[role].members[account] || (role == EXECUTOR_ROLE && _roles[role].members[address(0)]);
    }

    function getRoleAdmin(bytes32 role) public view returns (bytes32) {
        return _roles[role].adminRole;
    }

    modifier onlyRole(bytes32 role) {
        if (!hasRole(role, msg.sender)) revert Timelock_NotAuthorized();
        _;
    }

    function grantRole(bytes32 role, address account) external onlyRole(getRoleAdmin(role)) {
        _grantRole(role, account);
    }

    function revokeRole(bytes32 role, address account) external onlyRole(getRoleAdmin(role)) {
        _revokeRole(role, account);
    }

    function renounceRole(bytes32 role, address account) external {
        if (account != msg.sender) revert Timelock_NotAuthorized();
        _revokeRole(role, account);
    }

    function _setRoleAdmin(bytes32 role, bytes32 adminRole) internal {
        bytes32 prev = _roles[role].adminRole;
        _roles[role].adminRole = adminRole;
        emit RoleAdminChanged(role, prev, adminRole);
    }

    function _grantRole(bytes32 role, address account) internal {
        if (account == address(0) && role != EXECUTOR_ROLE) revert Timelock_InvalidAddress();
        if (!_roles[role].members[account]) {
            _roles[role].members[account] = true;
            emit RoleGranted(role, account, msg.sender);
        }
    }

    function _revokeRole(bytes32 role, address account) internal {
        if (_roles[role].members[account]) {
            _roles[role].members[account] = false;
            emit RoleRevoked(role, account, msg.sender);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Timelock storage / states
    // ─────────────────────────────────────────────────────────────────────────────
    uint64 private _minDelay;

    // id -> timestamp when ready. 0 = not scheduled. type(uint64).max = done
    mapping(bytes32 => uint64) private _timestamps;

    uint64 private constant _DONE_TIMESTAMP = type(uint64).max;

    bool private _initialized;
    bool transient private _executing;

    event MinDelayChange(uint64 oldDuration, uint64 newDuration);

    event CallScheduled(
        bytes32 indexed id,
        uint256 indexed index,
        address target,
        uint256 value,
        bytes data,
        bytes32 predecessor,
        uint64 delay
    );

    event CallExecuted(bytes32 indexed id, uint256 indexed index, address target, uint256 value, bytes data);

    event Cancelled(bytes32 indexed id);

    modifier nonReentrantExecute() {
        if (_executing) revert FundKitErrors.FundKit_NotAuthorized();
        _executing = true;
        _;
        _executing = false;
    }

    modifier onlySelf() {
        if (msg.sender != address(this)) revert Timelock_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(uint64 minDelay_, address[] memory proposers_, address[] memory executors_, address admin_) {
        _init(minDelay_, proposers_, executors_, admin_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(
        uint64 minDelay_,
        address[] calldata proposers_,
        address[] calldata executors_,
        address admin_
    ) external {
        // copy calldata arrays to memory
        address[] memory p = proposers_;
        address[] memory e = executors_;
        _init(minDelay_, p, e, admin_);
    }

    function _init(uint64 minDelay_, address[] memory proposers_, address[] memory executors_, address admin_)
        internal
    {
        if (_initialized) revert Timelock_AlreadyInitialized();
        _initialized = true;

        // Role admin wiring (self-admin like OZ)
        _setRoleAdmin(TIMELOCK_ADMIN_ROLE, TIMELOCK_ADMIN_ROLE);
        _setRoleAdmin(PROPOSER_ROLE, TIMELOCK_ADMIN_ROLE);
        _setRoleAdmin(EXECUTOR_ROLE, TIMELOCK_ADMIN_ROLE);
        _setRoleAdmin(CANCELLER_ROLE, TIMELOCK_ADMIN_ROLE);

        // Default admin: provided admin or msg.sender
        address initialAdmin = admin_ == address(0) ? msg.sender : admin_;
        _grantRole(TIMELOCK_ADMIN_ROLE, initialAdmin);

        // Timelock itself is admin so it can self-govern via scheduled ops
        _grantRole(TIMELOCK_ADMIN_ROLE, address(this));

        // Proposers also get canceller by default (práctico y estándar)
        for (uint256 i = 0; i < proposers_.length; i++) {
            address p = proposers_[i];
            if (p == address(0)) revert Timelock_InvalidAddress();
            _grantRole(PROPOSER_ROLE, p);
            _grantRole(CANCELLER_ROLE, p);
        }

        // Executors (puede incluir address(0) para “open execution”)
        for (uint256 i = 0; i < executors_.length; i++) {
            address e = executors_[i];
            // address(0) permitido => rol abierto
            _grantRole(EXECUTOR_ROLE, e);
        }

        _minDelay = minDelay_;
        emit MinDelayChange(0, minDelay_);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Public views
    // ─────────────────────────────────────────────────────────────────────────────
    function getMinDelay() external view returns (uint64) {
        return _minDelay;
    }

    function getTimestamp(bytes32 id) external view returns (uint64) {
        return _timestamps[id];
    }

    function isOperation(bytes32 id) public view returns (bool) {
        return _timestamps[id] != 0;
    }

    function isOperationDone(bytes32 id) public view returns (bool) {
        return _timestamps[id] == _DONE_TIMESTAMP;
    }

    function isOperationPending(bytes32 id) public view returns (bool) {
        uint64 ts = _timestamps[id];
        return ts != 0 && ts != _DONE_TIMESTAMP && ts > uint64(block.timestamp);
    }

    function isOperationReady(bytes32 id) public view returns (bool) {
        uint64 ts = _timestamps[id];
        return ts != 0 && ts != _DONE_TIMESTAMP && ts <= uint64(block.timestamp);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Operation hashing (canonical)
    // ─────────────────────────────────────────────────────────────────────────────
    function hashOperation(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 predecessor,
        bytes32 salt
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(target, value, keccak256(data), predecessor, salt));
    }

    function hashOperationBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 predecessor,
        bytes32 salt
    ) public pure returns (bytes32) {
        // Avoid encoding dynamic arrays directly in a single abi.encode() call (can hit Yul stack limits).
        // We hash each dynamic array deterministically first, then hash the fixed-size tuple of hashes.
        bytes32 targetsHash = keccak256(abi.encode(targets));
        bytes32 valuesHash = keccak256(abi.encode(values));
        bytes32 datasHash = _hashDatas(datas);
        return keccak256(abi.encode(targetsHash, valuesHash, datasHash, predecessor, salt));
    }

    function _hashDatas(bytes[] calldata datas) internal pure returns (bytes32) {
        // hash of concatenated keccak256(each data) (deterministic)
        bytes32[] memory hashes = new bytes32[](datas.length);
        for (uint256 i = 0; i < datas.length; i++) {
            hashes[i] = keccak256(datas[i]);
        }
        return keccak256(abi.encode(hashes));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Schedule
    // ─────────────────────────────────────────────────────────────────────────────
    function schedule(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 predecessor,
        bytes32 salt,
        uint64 delay
    ) external onlyRole(PROPOSER_ROLE) {
        if (target == address(0)) revert Timelock_InvalidAddress();
        bytes32 id = hashOperation(target, value, data, predecessor, salt);
        _schedule(id, delay);

        emit CallScheduled(id, 0, target, value, data, predecessor, delay);
    }

    function scheduleBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 predecessor,
        bytes32 salt,
        uint64 delay
    ) external onlyRole(PROPOSER_ROLE) {
        if (targets.length == 0 || targets.length != values.length || targets.length != datas.length) revert Timelock_InvalidParam();
        bytes32 id = hashOperationBatch(targets, values, datas, predecessor, salt);
        _schedule(id, delay);

        for (uint256 i = 0; i < targets.length; i++) {
            emit CallScheduled(id, i, targets[i], values[i], datas[i], predecessor, delay);
        }
    }

    function _schedule(bytes32 id, uint64 delay) internal {
        if (isOperation(id)) revert Timelock_OperationAlreadyScheduled(id);
        uint64 minD = _minDelay;
        if (delay < minD) revert Timelock_InsufficientDelay(delay, minD);

        uint256 readyAt = block.timestamp + uint256(delay);
        if (readyAt == 0 || readyAt >= _DONE_TIMESTAMP) revert Timelock_InvalidParam();
        _timestamps[id] = uint64(readyAt);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Cancel
    // ─────────────────────────────────────────────────────────────────────────────
    function cancel(bytes32 id) external onlyRole(CANCELLER_ROLE) {
        uint64 ts = _timestamps[id];
        if (ts == 0) revert Timelock_OperationNotScheduled(id);
        if (ts == _DONE_TIMESTAMP) revert Timelock_OperationDone(id);

        delete _timestamps[id];
        emit Cancelled(id);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Execute
    // ─────────────────────────────────────────────────────────────────────────────
    function execute(address target, uint256 value, bytes calldata data, bytes32 predecessor, bytes32 salt)
        external
        payable
        onlyRole(EXECUTOR_ROLE)
        nonReentrantExecute
        returns (bytes memory result)
    {
        bytes32 id = hashOperation(target, value, data, predecessor, salt);
        _beforeExecute(id, predecessor);
        _afterExecute(id); // CEI: failure of any target rolls this state back.

        // interactions
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        if (!ok) revert Timelock_CallFailed(0, target, ret);

        emit CallExecuted(id, 0, target, value, data);
        return ret;
    }

    function executeBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 predecessor,
        bytes32 salt
    ) external payable onlyRole(EXECUTOR_ROLE) nonReentrantExecute {
        if (targets.length == 0 || targets.length != values.length || targets.length != datas.length) revert Timelock_InvalidParam();

        bytes32 id = hashOperationBatch(targets, values, datas, predecessor, salt);
        _beforeExecute(id, predecessor);
        _afterExecute(id); // Mark consumed before external calls; batch reverts atomically.

        for (uint256 i = 0; i < targets.length; i++) {
            (bool ok, bytes memory ret) = targets[i].call{value: values[i]}(datas[i]);
            if (!ok) revert Timelock_CallFailed(i, targets[i], ret);

            emit CallExecuted(id, i, targets[i], values[i], datas[i]);
        }
    }

    function _beforeExecute(bytes32 id, bytes32 predecessor) internal view {
        uint64 ts = _timestamps[id];
        if (ts == 0) revert Timelock_OperationNotScheduled(id);
        if (ts == _DONE_TIMESTAMP) revert Timelock_OperationDone(id);
        if (ts > uint64(block.timestamp)) revert Timelock_OperationNotReady(id, ts, uint64(block.timestamp));

        if (predecessor != bytes32(0)) {
            if (!isOperationDone(predecessor)) revert Timelock_MissingDependency(predecessor);
        }
    }

    function _afterExecute(bytes32 id) internal {
        _timestamps[id] = _DONE_TIMESTAMP;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin (ONLY via timelock itself)
    // ─────────────────────────────────────────────────────────────────────────────
    function updateMinDelay(uint64 newDelay) external onlySelf {
        uint64 old = _minDelay;
        _minDelay = newDelay;
        emit MinDelayChange(old, newDelay);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Receive ETH for execute{value:...}
    // ─────────────────────────────────────────────────────────────────────────────
    receive() external payable {}
    fallback() external payable {}
}
