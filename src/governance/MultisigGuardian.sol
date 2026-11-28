// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IGuardian} from "../interfaces/fundkit/IGuardian.sol";

/// @notice MultisigGuardian (M-of-N) para FundKit.
/// @dev Implementa IGuardian:
///  - isApproved(opHash): true si hay umbral alcanzado
///  - consumeApproval(opHash): consume (one-shot) para que otros módulos lo usen como "gate"
///
/// Además incluye:
///  - approve/revoke on-chain por firmante
///  - approveBySigs (EIP-712) para aprobar en 1 tx con firmas off-chain
///  - execute: ejecución genérica (call) condicionada a aprobación, útil para pausar / swap módulos / etc.
///  - gestión de firmantes/umbral vía self-call (tiene que pasar por execute => gobernanza real)
contract MultisigGuardian is IGuardian {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error MultisigGuardian_AlreadyInitialized();
    error MultisigGuardian_InvalidAddress();
    error MultisigGuardian_InvalidParam();
    error MultisigGuardian_NotSigner();
    error MultisigGuardian_SignerExists();
    error MultisigGuardian_SignerMissing();
    error MultisigGuardian_TooManySigners();
    error MultisigGuardian_InvalidThreshold();
    error MultisigGuardian_AlreadyApproved();
    error MultisigGuardian_NotApproved();
    error MultisigGuardian_Consumed();
    error MultisigGuardian_Expired();
    error MultisigGuardian_BadSignature();
    error MultisigGuardian_DuplicateSignerInBundle();
    error MultisigGuardian_CallFailed(bytes returndata);

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event SignerAdded(address indexed signer);
    event SignerRemoved(address indexed signer);
    event ThresholdUpdated(uint16 oldThreshold, uint16 newThreshold);
    event ConfigEpochBumped(uint64 newEpoch);

    event Approved(address indexed signer, bytes32 indexed opHash, uint16 approvals, uint16 threshold);
    event Revoked(address indexed signer, bytes32 indexed opHash, uint16 approvals, uint16 threshold);
    event Ready(bytes32 indexed opHash, uint16 approvals, uint16 threshold);
    event Consumed(bytes32 indexed opHash);

    event Executed(bytes32 indexed opHash, address indexed target, uint256 value, bytes32 salt);

    // ─────────────────────────────────────────────────────────────────────────────
    // Signers (N <= 256) -> bitmap approvals
    // ─────────────────────────────────────────────────────────────────────────────
    uint16 public signerCount;
    uint16 public threshold;

    address[] private _signers; // 0..signerCount-1
    mapping(address => uint16) public signerIndex1; // 1-based index; 0 => not signer

    // When config changes, we bump epoch => invalidates all pending approvals automatically
    uint64 public configEpoch;

    // approvals are stored under key = keccak256(opHash, configEpoch)
    mapping(bytes32 => uint256) private _bitmap;
    mapping(bytes32 => uint16) private _count;
    // A revoked vote cannot be restored by a relayed signature in the same epoch.
    mapping(bytes32 => uint256) private _signatureRevoked;
    // 0 = none/in-progress, 1 = approved, 2 = consumed
    mapping(bytes32 => uint8) private _status;

    bool private _initialized;
    bool transient private _executing;
    mapping(address => bool) public authorizedConsumer;
    event ConsumerSet(address indexed consumer, bool allowed);

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712 (Approve)
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 private constant _EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant _NAME_HASH = keccak256("ERC7943-FundKit MultisigGuardian");
    bytes32 private constant _VERSION_HASH = keccak256("1");

    // Approve(opHash, sigDeadline, configEpoch)
    bytes32 private constant _APPROVE_TYPEHASH =
        keccak256("Approve(bytes32 opHash,uint64 sigDeadline,uint64 configEpoch)");

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address[] memory signers_, uint16 threshold_) {
        _init(signers_, threshold_);
    }

    /// @notice Proxy-friendly initializer.
    function initialize(address[] calldata signers_, uint16 threshold_) external {
        _init(signers_, threshold_);
    }

    /// @notice Atomic clone bootstrap; only the first initializer call can configure consumers.
    function initializeWithConsumers(
        address[] calldata signers_,
        uint16 threshold_,
        address[] calldata consumers
    ) external {
        _init(signers_, threshold_);
        for (uint256 i; i < consumers.length; ++i) {
            if (consumers[i] == address(0)) revert MultisigGuardian_InvalidAddress();
            authorizedConsumer[consumers[i]] = true;
            emit ConsumerSet(consumers[i], true);
        }
    }

    function setConsumer(address consumer, bool allowed) external onlySelf {
        if (consumer == address(0)) revert MultisigGuardian_InvalidAddress();
        authorizedConsumer[consumer] = allowed;
        emit ConsumerSet(consumer, allowed);
        _bumpEpoch();
    }

    function _init(address[] memory signers_, uint16 threshold_) internal {
        if (_initialized) revert MultisigGuardian_AlreadyInitialized();
        _initialized = true;

        _setSignersInternal(signers_, threshold_);
        configEpoch = 1;
        emit ConfigEpochBumped(configEpoch);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule / IGuardian
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_GUARDIAN;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function isApproved(bytes32 opHash) external view override returns (bool) {
        bytes32 k = _key(opHash);
        return _status[k] == 1;
    }

    function consumeApproval(bytes32 opHash) external override {
        if (!authorizedConsumer[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _consumeInternal(opHash);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Views
    // ─────────────────────────────────────────────────────────────────────────────
    function getSigners() external view returns (address[] memory) {
        return _signers;
    }

    function approvalsOf(bytes32 opHash) external view returns (uint16 approvals, uint8 status) {
        bytes32 k = _key(opHash);
        return (_count[k], _status[k]);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // On-chain approvals
    // ─────────────────────────────────────────────────────────────────────────────
    function approve(bytes32 opHash) external returns (bool) {
        _approveFrom(opHash, msg.sender);
        return true;
    }

    /// @notice Remove an active vote or preemptively invalidate an unsubmitted signature.
    /// @dev Veto lasts for this operation and config epoch; direct reapproval is allowed.
    function revoke(bytes32 opHash) external returns (bool) {
        _revokeFrom(opHash, msg.sender);
        return true;
    }

    function _approveFrom(bytes32 opHash, address signer) internal {
        uint16 idx1 = signerIndex1[signer];
        if (idx1 == 0) revert MultisigGuardian_NotSigner();

        bytes32 k = _key(opHash);
        uint8 st = _status[k];
        if (st == 2) revert MultisigGuardian_Consumed();

        uint256 bit = 1 << (idx1 - 1);
        uint256 bm = _bitmap[k];
        if (bm & bit != 0) revert MultisigGuardian_AlreadyApproved();

        bm |= bit;
        _bitmap[k] = bm;

        uint16 c = _count[k] + 1;
        _count[k] = c;

        emit Approved(signer, opHash, c, threshold);

        if (st != 1 && c >= threshold) {
            _status[k] = 1;
            emit Ready(opHash, c, threshold);
        }
    }

    function _revokeFrom(bytes32 opHash, address signer) internal {
        uint16 idx1 = signerIndex1[signer];
        if (idx1 == 0) revert MultisigGuardian_NotSigner();

        bytes32 k = _key(opHash);
        uint8 st = _status[k];
        if (st == 2) revert MultisigGuardian_Consumed();

        uint256 bit = 1 << (idx1 - 1);
        uint256 bm = _bitmap[k];
        if (bm & bit == 0) {
            // Invalidate even an unsubmitted signature.
            if (_signatureRevoked[k] & bit != 0) revert MultisigGuardian_InvalidParam();
            _signatureRevoked[k] |= bit;
            emit Revoked(signer, opHash, _count[k], threshold);
            return;
        }
        _signatureRevoked[k] |= bit;

        bm &= ~bit;
        _bitmap[k] = bm;

        uint16 c = _count[k];
        c = c > 0 ? (c - 1) : 0;
        _count[k] = c;

        // if it was approved and we dropped below threshold, revert to in-progress
        if (_status[k] == 1 && c < threshold) {
            _status[k] = 0;
        }

        emit Revoked(signer, opHash, c, threshold);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712 signature approvals (1 tx)
    // ─────────────────────────────────────────────────────────────────────────────
    function approveBySigs(bytes32 opHash, uint64 sigDeadline, bytes[] calldata sigs)
        external
        returns (uint16 newlyApproved)
    {
        if (sigDeadline != 0 && uint64(block.timestamp) > sigDeadline) {
            revert MultisigGuardian_Expired();
        }
        if (sigs.length == 0) revert MultisigGuardian_InvalidParam();

        bytes32 k = _key(opHash);
        if (_status[k] == 2) revert MultisigGuardian_Consumed();

        bytes32 digest =
            _hashTypedDataV4(keccak256(abi.encode(_APPROVE_TYPEHASH, opHash, sigDeadline, configEpoch)));

        // Track duplicates inside this bundle (bitmap local)
        uint256 seen = 0;

        for (uint256 i = 0; i < sigs.length; i++) {
            (uint8 v, bytes32 r, bytes32 s) = _splitSig(sigs[i]);
            address rec = _recover(digest, v, r, s);

            uint16 idx1 = signerIndex1[rec];
            if (idx1 == 0) revert MultisigGuardian_BadSignature();

            uint256 bit = 1 << (idx1 - 1);
            if (seen & bit != 0) {
                revert MultisigGuardian_DuplicateSignerInBundle();
            }
            seen |= bit;
            if (_signatureRevoked[k] & bit != 0) revert MultisigGuardian_BadSignature();

            // if already approved on-chain, skip (don’t revert)
            uint256 bm = _bitmap[k];
            if (bm & bit != 0) continue;

            _bitmap[k] = bm | bit;
            _count[k] = _count[k] + 1;
            newlyApproved++;

            emit Approved(rec, opHash, _count[k], threshold);
        }

        if (_status[k] != 1 && _count[k] >= threshold) {
            _status[k] = 1;
            emit Ready(opHash, _count[k], threshold);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Execution helper (optional but muy práctico)
    // ─────────────────────────────────────────────────────────────────────────────
    /// @notice Hash canónico para operaciones de ejecución genérica.
    /// @dev Los firmantes aprueban ESTE opHash y luego cualquiera puede llamar execute().
    function hashCall(address target, uint256 value, bytes calldata data, uint64 validUntil, bytes32 salt)
        public
        view
        returns (bytes32)
    {
        // Domain-separated op hash (independiente del módulo que lo consuma)
        return keccak256(
            abi.encode(
                bytes32("FUNDKIT_EXEC_V1"),
                block.chainid,
                address(this),
                configEpoch,
                target,
                value,
                keccak256(data),
                validUntil,
                salt
            )
        );
    }

    /// @notice Ejecuta un CALL si el opHash correspondiente está aprobado.
    /// @dev consumeApproval(opHash) está embebido (one-shot).
    modifier nonReentrantExecute() {
        if (_executing) revert FundKitErrors.FundKit_NotAuthorized();
        _executing = true;
        _;
        _executing = false;
    }

    function execute(address target, uint256 value, bytes calldata data, uint64 validUntil, bytes32 salt)
        external
        payable
        nonReentrantExecute
        returns (bytes memory result)
    {
        if (target == address(0)) revert MultisigGuardian_InvalidAddress();
        if (validUntil != 0 && uint64(block.timestamp) > validUntil) {
            revert MultisigGuardian_Expired();
        }

        bytes32 opHash = hashCall(target, value, data, validUntil, salt);

        // consume approval (revert if not approved)
        _consumeInternal(opHash);

        (bool ok, bytes memory ret) = target.call{value: value}(data);
        if (!ok) revert MultisigGuardian_CallFailed(ret);

        emit Executed(opHash, target, value, salt);
        return ret;
    }

    function _consumeInternal(bytes32 opHash) internal {
        bytes32 k = _key(opHash);
        if (_status[k] != 1) revert MultisigGuardian_NotApproved();

        _status[k] = 2;
        delete _bitmap[k];
        delete _count[k];
        delete _signatureRevoked[k]; // consumed status blocks reuse in this epoch

        emit Consumed(opHash);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Governance: signer/threshold changes (ONLY via self-call)
    // ─────────────────────────────────────────────────────────────────────────────
    modifier onlySelf() {
        if (msg.sender != address(this)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        _;
    }

    /// @notice Reemplaza set completo de signers y threshold.
    /// @dev Solo vía execute(address(this),0, abi.encodeWithSelector(...)).
    function setSigners(address[] calldata signers_, uint16 threshold_) external onlySelf {
        _setSignersInternal(signers_, threshold_);
        _bumpEpoch();
    }

    function addSigner(address signer) external onlySelf {
        if (signer == address(0)) revert MultisigGuardian_InvalidAddress();
        if (signerIndex1[signer] != 0) revert MultisigGuardian_SignerExists();
        if (signerCount >= 256) revert MultisigGuardian_TooManySigners();

        signerCount += 1;
        signerIndex1[signer] = signerCount;
        _signers.push(signer);

        emit SignerAdded(signer);
        _bumpEpoch();
    }

    function removeSigner(address signer) external onlySelf {
        uint16 idx1 = signerIndex1[signer];
        if (idx1 == 0) revert MultisigGuardian_SignerMissing();

        // swap-remove from array (keeps compact)
        uint256 idx0 = uint256(idx1 - 1);
        uint256 lastIdx0 = _signers.length - 1;
        address last = _signers[lastIdx0];

        if (idx0 != lastIdx0) {
            _signers[idx0] = last;
            signerIndex1[last] = idx1;
        }

        _signers.pop();
        delete signerIndex1[signer];
        signerCount -= 1;

        emit SignerRemoved(signer);

        // Ensure threshold still valid
        if (threshold == 0 || threshold > signerCount) {
            revert MultisigGuardian_InvalidThreshold();
        }

        _bumpEpoch();
    }

    function setThreshold(uint16 newThreshold) external onlySelf {
        if (newThreshold == 0 || newThreshold > signerCount) {
            revert MultisigGuardian_InvalidThreshold();
        }
        uint16 old = threshold;
        threshold = newThreshold;
        emit ThresholdUpdated(old, newThreshold);
        _bumpEpoch();
    }

    function _setSignersInternal(address[] memory signers_, uint16 threshold_) internal {
        if (signers_.length == 0) revert MultisigGuardian_InvalidParam();
        if (signers_.length > 256) revert MultisigGuardian_TooManySigners();
        if (threshold_ == 0 || threshold_ > signers_.length) {
            revert MultisigGuardian_InvalidThreshold();
        }

        // clear previous
        for (uint256 i = 0; i < _signers.length; i++) {
            delete signerIndex1[_signers[i]];
        }
        delete _signers;

        // set new
        for (uint256 i = 0; i < signers_.length; i++) {
            address s = signers_[i];
            if (s == address(0)) revert MultisigGuardian_InvalidAddress();
            if (signerIndex1[s] != 0) revert MultisigGuardian_SignerExists(); // duplicate in list
            _signers.push(s);
            signerIndex1[s] = uint16(i + 1);
        }

        signerCount = uint16(signers_.length);
        threshold = threshold_;
    }

    function _bumpEpoch() internal {
        configEpoch += 1;
        emit ConfigEpochBumped(configEpoch);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal helpers
    // ─────────────────────────────────────────────────────────────────────────────
    function _key(bytes32 opHash) internal view returns (bytes32) {
        // approvals are invalidated on config changes
        return keccak256(abi.encodePacked(opHash, configEpoch));
    }

    function _domainSeparatorV4() internal view returns (bytes32) {
        return keccak256(
            abi.encode(_EIP712_DOMAIN_TYPEHASH, _NAME_HASH, _VERSION_HASH, block.chainid, address(this))
        );
    }

    function _hashTypedDataV4(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparatorV4(), structHash));
    }

    function _splitSig(bytes calldata sig) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        if (sig.length != 65) revert MultisigGuardian_InvalidParam();
        // solhint-disable-next-line no-inline-assembly
        assembly ("memory-safe") {
            r := calldataload(sig.offset)
            s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64)))
        }
    }

    function _recover(bytes32 digest, uint8 v, bytes32 r, bytes32 s) internal pure returns (address) {
        // Accept v in {27,28} or {0,1}
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return address(0);
        if (
            uint256(s) == 0 || uint256(s) > 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0
        ) return address(0);
        return ecrecover(digest, v, r, s);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Receive ETH (for execute with value)
    // ─────────────────────────────────────────────────────────────────────────────
    receive() external payable {}
    fallback() external payable {}
}
