// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {INavOracle} from "../interfaces/fundkit/INavOracle.sol";

/// @notice NAV Oracle for FundKit.
/// @dev
/// - Implements INavOracle + IFundKitModule exactly as in your frozen interfaces.
/// - Supports:
///   (A) Operator direct setNav(nav, ref)
///   (B) Permissionless submitSignedNav(abi.encode(SignedNav), ref) with EIP-712 signer + nonce replay protection
/// - Also implements verifySignedNav(nav, sig) as required by interface:
///   where `sig` is ABI-encoded tuple: (uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s).
contract NavOracle is INavOracle {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error NavOracle_AlreadyInitialized();
    error NavOracle_InvalidAddress();
    error NavOracle_InvalidParam();
    error NavOracle_Paused();
    error NavOracle_BadSignature();
    error NavOracle_ReplayedNonce();
    error NavOracle_EpochNotMonotonic();
    error NavOracle_TimestampNotMonotonic();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);

    event Paused(bool paused);
    event SignerUpdated(address indexed oldSigner, address indexed newSigner);

    event NavUpdated(uint256 nav1e18, uint64 timestamp, uint32 epoch, uint64 validUntil, bytes32 ref);

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership / operators
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // State
    // ─────────────────────────────────────────────────────────────────────────────
    bool public paused;

    FundKitTypes.NavData private _latest;

    /// @notice Authorized EIP-712 signer for NAV attestations (NAV_UPDATER)
    address public navSigner;
    uint64 public signerGeneration;

    /// @notice Combine the current signer generation with an application-unique 192-bit nonce.
    function signingNonce(uint192 localNonce) external view returns (uint256) {
        return (uint256(signerGeneration) << 192) | uint256(localNonce);
    }

    /// @notice Anti-replay: nonce used per signer
    mapping(address => mapping(uint256 => bool)) public usedNonce;

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 private constant _EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant _NAME_HASH = keccak256("FundKit NavOracle");
    bytes32 private constant _VERSION_HASH = keccak256("1");

    /// NavAttestation(
    ///   uint256 nav1e18,
    ///   uint64  timestamp,
    ///   uint32  epoch,
    ///   uint64  validUntil,
    ///   uint256 nonce,
    ///   uint64  sigDeadline
    /// )
    bytes32 private constant _NAV_ATTESTATION_TYPEHASH = keccak256(
        "NavAttestation(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil,uint256 nonce,uint64 sigDeadline)"
    );

    // secp256k1n/2 (lower-s malleability check)
    uint256 private constant _SECP256K1N_HALF =
        0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    struct SignedNav {
        FundKitTypes.NavData nav;
        uint256 nonce;
        uint64 sigDeadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address owner_, address signer_) {
        _init(owner_, signer_);
    }

    function initialize(address owner_, address signer_) external {
        _init(owner_, signer_);
    }

    function _init(address owner_, address signer_) internal {
        if (_initialized) revert NavOracle_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert NavOracle_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        navSigner = signer_;
        emit SignerUpdated(address(0), signer_);

        paused = false;
        emit Paused(false);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule (via INavOracle)
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_NAV_ORACLE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // INavOracle
    // ─────────────────────────────────────────────────────────────────────────────
    function latest() external view override returns (FundKitTypes.NavData memory nav) {
        return _latest;
    }

    /// @notice Verify signed NAV (interface-mandated).
    /// @dev `sig` must be: abi.encode(uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s)
    /// Returns true iff signature matches current navSigner, is not expired, AND nonce is unused.
    function verifySignedNav(FundKitTypes.NavData calldata nav, bytes calldata sig)
        external
        view
        override
        returns (bool)
    {
        (bool ok, uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s) = _decodeSig160(sig);
        if (!ok) return false;

        return _verify(nav, nonce, sigDeadline, v, r, s, true);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert NavOracle_InvalidAddress();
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
        if (op == address(0)) revert NavOracle_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        if (!p && msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        paused = p;
        emit Paused(p);
    }

    function setSigner(address newSigner) external onlyOwner {
        address old = navSigner;
        if (old != newSigner) signerGeneration += 1;
        navSigner = newSigner;
        emit SignerUpdated(old, newSigner);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // NAV updates
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Operator path: set NAV directly (no signature).
    function setNav(FundKitTypes.NavData calldata nav, bytes32 ref) external onlyOwnerOrOperator {
        if (paused) revert NavOracle_Paused();
        _applyNav(nav, ref);
    }

    /// @notice Permissionless path: submit signed NAV as abi.encode(SignedNav).
    function submitSignedNav(bytes calldata signedNav, bytes32 ref) external {
        if (paused) revert NavOracle_Paused();

        SignedNav memory sn = abi.decode(signedNav, (SignedNav));

        address signer = navSigner;
        if (signer == address(0)) revert NavOracle_InvalidAddress();
        if (usedNonce[signer][sn.nonce]) revert NavOracle_ReplayedNonce();

        bool ok = _verify(sn.nav, sn.nonce, sn.sigDeadline, sn.v, sn.r, sn.s, false);
        if (!ok) revert NavOracle_BadSignature();

        // Mark nonce used AFTER successful verify
        usedNonce[signer][sn.nonce] = true;

        _applyNav(sn.nav, ref);
    }

    /// @notice Convenience: submit nav + `sig` tuple (same format as verifySignedNav).
    function submitNav(FundKitTypes.NavData calldata nav, bytes calldata sig, bytes32 ref) external {
        if (paused) revert NavOracle_Paused();

        (bool okDec, uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s) = _decodeSig160(sig);
        if (!okDec) revert NavOracle_BadSignature();

        address signer = navSigner;
        if (signer == address(0)) revert NavOracle_InvalidAddress();
        if (usedNonce[signer][nonce]) revert NavOracle_ReplayedNonce();

        bool ok = _verify(nav, nonce, sigDeadline, v, r, s, false);
        if (!ok) revert NavOracle_BadSignature();

        usedNonce[signer][nonce] = true;
        _applyNav(nav, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: apply NAV (monotonicity + sanity)
    // ─────────────────────────────────────────────────────────────────────────────
    function _applyNav(FundKitTypes.NavData memory nav, bytes32 ref) internal {
        if (nav.nav1e18 == 0 || nav.timestamp == 0 || uint256(nav.timestamp) > block.timestamp) {
            revert NavOracle_InvalidParam();
        }

        FundKitTypes.NavData memory prev = _latest;

        // strict epoch monotonic
        if (nav.epoch <= prev.epoch) revert NavOracle_EpochNotMonotonic();

        // timestamp monotonic (non-decreasing)
        if (nav.timestamp < prev.timestamp) revert NavOracle_TimestampNotMonotonic();

        // validUntil sanity
        if (nav.validUntil != 0 && nav.validUntil < nav.timestamp) {
            revert NavOracle_InvalidParam();
        }

        _latest = nav;

        emit NavUpdated(nav.nav1e18, nav.timestamp, nav.epoch, nav.validUntil, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: signature verification
    // ─────────────────────────────────────────────────────────────────────────────
    function _verify(
        FundKitTypes.NavData memory nav,
        uint256 nonce,
        uint64 sigDeadline,
        uint8 v,
        bytes32 r,
        bytes32 s,
        bool checkNonce
    ) internal view returns (bool) {
        // Signature usage deadline
        if (sigDeadline != 0 && uint64(block.timestamp) > sigDeadline) return false;

        address signer = navSigner;
        if (signer == address(0)) return false;

        if (uint64(nonce >> 192) != signerGeneration) return false;
        if (checkNonce && usedNonce[signer][nonce]) return false;

        bytes32 digest = _hashTypedDataV4(_hashNavAttestation(nav, nonce, sigDeadline));
        address recovered = _recover(digest, v, r, s);

        return recovered == signer;
    }

    function _hashNavAttestation(FundKitTypes.NavData memory nav, uint256 nonce, uint64 sigDeadline)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                _NAV_ATTESTATION_TYPEHASH,
                nav.nav1e18,
                nav.timestamp,
                nav.epoch,
                nav.validUntil,
                nonce,
                sigDeadline
            )
        );
    }

    function _domainSeparatorV4() internal view returns (bytes32) {
        return keccak256(
            abi.encode(_EIP712_DOMAIN_TYPEHASH, _NAME_HASH, _VERSION_HASH, block.chainid, address(this))
        );
    }

    function _hashTypedDataV4(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparatorV4(), structHash));
    }

    function _recover(bytes32 digest, uint8 v, bytes32 r, bytes32 s) internal pure returns (address) {
        // Accept v in {27,28} or {0,1}
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return address(0);
        if (uint256(s) == 0 || uint256(s) > _SECP256K1N_HALF) return address(0);

        return ecrecover(digest, v, r, s);
    }

    /// @dev Decode `sig` expected to be abi.encode(uint256,uint64,uint8,bytes32,bytes32)
    /// without risking abi.decode revert.
    function _decodeSig160(bytes calldata sig)
        internal
        pure
        returns (bool ok, uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s)
    {
        if (sig.length != 160) {
            return (false, 0, 0, 0, bytes32(0), bytes32(0));
        }

        uint256 w0;
        uint256 w1;
        uint256 w2;

        assembly ("memory-safe") {
            w0 := calldataload(sig.offset)
            w1 := calldataload(add(sig.offset, 32))
            w2 := calldataload(add(sig.offset, 64))
            r := calldataload(add(sig.offset, 96))
            s := calldataload(add(sig.offset, 128))
        }

        if (w1 > type(uint64).max || w2 > type(uint8).max) return (false, 0, 0, 0, bytes32(0), bytes32(0));
        nonce = w0;
        sigDeadline = uint64(w1);
        v = uint8(w2);
        ok = true;
    }
}
