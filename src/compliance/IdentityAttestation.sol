// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {IFundKitModule} from "../interfaces/fundkit/IFundKitModule.sol";
import {IIdentityAttestation} from "../interfaces/fundkit/IIdentityAttestation.sol";

/// @notice Identity Attestation module (EIP-712) for ERC7943-FundKit.
/// @dev
/// - register(account, payload, deadline, sig): verifies provider signature and stores packed identity.
/// - Anti-replay: nonce(account, providerId) increments on successful register.
/// - Signature binds chainId + verifyingContract (EIP-712 domain) to prevent cross-chain replay.
contract IdentityAttestation is IIdentityAttestation {
    // ─────────────────────────────────────────────────────────────────────────────
    // Module identity (note: FundKitTypes does not define a constant for this module)
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 internal constant _MODULE_ID = keccak256("ERC7943-FundKit:IdentityAttestation:v1");

    function moduleId() external pure override(IFundKitModule) returns (bytes32) {
        return _MODULE_ID;
    }

    function apiVersion() external pure override(IFundKitModule) returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 private constant _EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant _NAME_HASH = keccak256(bytes("ERC7943-FundKit IdentityAttestation"));
    bytes32 private constant _VERSION_HASH = keccak256(bytes("1"));

    bytes32 private constant _REGISTER_TYPEHASH = keccak256(
        "Register(address account,uint256 payload,uint32 providerId,uint256 nonce,uint256 deadline)"
    );

    // secp256k1n/2 (for s malleability check)
    uint256 private constant _SECP256K1N_HALF =
        0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    uint256 private _cachedChainId;
    bytes32 private _cachedDomainSeparator;

    // ─────────────────────────────────────────────────────────────────────────────
    // Auth
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;

    mapping(address => bool) public operator;

    // ─────────────────────────────────────────────────────────────────────────────
    // Storage
    // ─────────────────────────────────────────────────────────────────────────────

    /// @dev Packed identity per account (source of truth for readers).
    mapping(address => uint256) private _identity;

    /// @dev nonce[account][providerId] -> anti-replay.
    mapping(address => mapping(uint32 => uint256)) private _nonce;

    /// @dev provider signer key (KYC provider / attester) by providerId (from payload bits [96..127]).
    mapping(uint32 => address) public providerSigner;
    mapping(uint32 => uint64) public providerGeneration;
    mapping(address => uint64) public accountGeneration;
    mapping(address => uint64) private _identityGeneration;
    mapping(address => bool) public registrationBlocked;
    mapping(address => bool) public administrativeIdentity;
    event RegistrationBlocked(address indexed account, bool blocked);
    event AdminIdentityCleared(address indexed account);

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error Identity_AlreadyInitialized();
    error Identity_InvalidAddress();
    error Identity_UnknownProvider(uint32 providerId);
    error Identity_Expired();
    error Identity_BadSignature();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    event OperatorSet(address indexed operator, bool allowed);

    event ProviderSignerSet(uint32 indexed providerId, address indexed oldSigner, address indexed newSigner);

    event IdentityRegistered(
        address indexed account,
        uint32 indexed providerId,
        uint256 packedIdentity,
        uint256 nonceUsed,
        address indexed signer
    );

    event IdentitySetByAdmin(address indexed account, uint256 packedIdentity, address indexed caller);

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
        if (_initialized) revert Identity_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert Identity_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        _cacheDomainSeparator();
    }

    function _cacheDomainSeparator() internal {
        _cachedChainId = block.chainid;
        _cachedDomainSeparator = _buildDomainSeparator(block.chainid);
    }

    function domainSeparator() public view returns (bytes32) {
        uint256 cid = block.chainid;
        if (cid == _cachedChainId) return _cachedDomainSeparator;
        return _buildDomainSeparator(cid);
    }

    function _buildDomainSeparator(uint256 chainId_) internal view returns (bytes32) {
        return
            keccak256(abi.encode(_EIP712_DOMAIN_TYPEHASH, _NAME_HASH, _VERSION_HASH, chainId_, address(this)));
    }

    function _hashTypedData(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership (two-step)
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert Identity_InvalidAddress();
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
    // Admin config
    // ─────────────────────────────────────────────────────────────────────────────
    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert Identity_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setProviderSigner(uint32 providerId, address signer) external onlyOwnerOrOperator {
        address old = providerSigner[providerId];
        if (old != signer) providerGeneration[providerId] += 1;
        providerSigner[providerId] = signer;
        emit ProviderSignerSet(providerId, old, signer);
    }

    /// @notice Pin an administrative identity, invalidating all preissued account attestations.
    /// @dev Provider registration remains disabled until clearAdminIdentity is called.
    function adminSetIdentity(address account, FundKitTypes.PackedIdentity calldata payload)
        external
        onlyOwner
    {
        if (account == address(0)) revert Identity_InvalidAddress();
        accountGeneration[account] += 1;
        _identity[account] = payload.data;
        administrativeIdentity[account] = true;
        registrationBlocked[account] = false;
        emit IdentitySetByAdmin(account, payload.data, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IIdentityAttestation (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    function setRegistrationBlocked(address account, bool blocked) external onlyOwnerOrOperator {
        if (account == address(0)) revert Identity_InvalidAddress();
        accountGeneration[account] += 1;
        registrationBlocked[account] = blocked;
        if (blocked) {
            delete _identity[account];
            delete administrativeIdentity[account];
        }
        emit RegistrationBlocked(account, blocked);
    }

    function clearAdminIdentity(address account) external onlyOwner {
        if (account == address(0)) revert Identity_InvalidAddress();
        accountGeneration[account] += 1;
        delete _identity[account];
        delete administrativeIdentity[account];
        emit AdminIdentityCleared(account);
    }

    function identityOf(address account) external view override returns (FundKitTypes.PackedIdentity memory) {
        if (registrationBlocked[account]) return FundKitTypes.PackedIdentity({data: uint256(2) << 24});
        uint256 packed = _identity[account];
        if (!administrativeIdentity[account]) {
            uint32 id = uint32(packed >> 96);
            if (providerSigner[id] == address(0) || _identityGeneration[account] != providerGeneration[id]) {
                return FundKitTypes.PackedIdentity({data: 0});
            }
        }
        return FundKitTypes.PackedIdentity({data: packed});
    }

    /// @notice Opaque signing nonce. Read this value; do not assume sequential arithmetic.
    function nonce(address account, uint32 providerId) external view override returns (uint256) {
        return _currentNonce(account, providerId);
    }

    function _currentNonce(address account, uint32 providerId) internal view returns (uint256) {
        return uint256(
            keccak256(
                abi.encode(
                    _nonce[account][providerId], accountGeneration[account], providerGeneration[providerId]
                )
            )
        );
    }

    /// @notice Register identity by provider-signed EIP-712 attestation.
    /// @param account Target account.
    /// @param payload Packed identity (includes providerId in bits [96..127]).
    /// @param deadline Unix timestamp; signature must be used before this.
    /// @param signature Provider signature (65 bytes or 64 bytes EIP-2098).
    function register(
        address account,
        FundKitTypes.PackedIdentity calldata payload,
        uint256 deadline,
        bytes calldata signature
    ) external override {
        if (account == address(0)) revert Identity_InvalidAddress();
        if (block.timestamp > deadline) revert Identity_Expired();
        if (registrationBlocked[account] || administrativeIdentity[account]) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        uint256 packed = payload.data;

        // Extract providerId from payload: bits [96..127]
        uint32 providerId = uint32(packed >> 96);
        address signer = providerSigner[providerId];
        if (signer == address(0)) revert Identity_UnknownProvider(providerId);

        uint256 n = _currentNonce(account, providerId);

        bytes32 structHash =
            keccak256(abi.encode(_REGISTER_TYPEHASH, account, packed, providerId, n, deadline));

        bytes32 digest = _hashTypedData(structHash);
        address recovered = _recover(digest, signature);
        if (recovered != signer) revert Identity_BadSignature();

        // CEI: update nonce + store identity
        _nonce[account][providerId] += 1;
        // A newer identity also invalidates attestations previously issued by other providers.
        accountGeneration[account] += 1;
        _identity[account] = packed;
        _identityGeneration[account] = providerGeneration[providerId];

        emit IdentityRegistered(account, providerId, packed, n, signer);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ECDSA recover (65 / 64 bytes) with malleability checks
    // ─────────────────────────────────────────────────────────────────────────────

    function _recover(bytes32 digest, bytes calldata sig) internal pure returns (address) {
        uint256 len = sig.length;

        bytes32 r;
        bytes32 s;
        uint8 v;

        if (len == 65) {
            // r (32) | s (32) | v (1)
            assembly ("memory-safe") {
                r := calldataload(sig.offset)
                s := calldataload(add(sig.offset, 32))
                v := byte(0, calldataload(add(sig.offset, 64)))
            }
            if (v < 27) v += 27;
        } else if (len == 64) {
            // r (32) | vs (32)  (EIP-2098)
            bytes32 vs;
            assembly ("memory-safe") {
                r := calldataload(sig.offset)
                vs := calldataload(add(sig.offset, 32))
            }
            // s = vs & (2^255-1), v = 27 + (vs >> 255)
            s = bytes32(uint256(vs) & 0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff);
            v = uint8((uint256(vs) >> 255) + 27);
        } else {
            revert Identity_BadSignature();
        }

        // Reject malleable signatures
        if (uint256(s) == 0 || uint256(s) > _SECP256K1N_HALF) revert Identity_BadSignature();
        if (v != 27 && v != 28) revert Identity_BadSignature();

        address recovered = ecrecover(digest, v, r, s);
        if (recovered == address(0)) revert Identity_BadSignature();
        return recovered;
    }
}
