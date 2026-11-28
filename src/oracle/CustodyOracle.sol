// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math512} from "../libraries/Math512.sol";

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {ICustodyOracle} from "../interfaces/fundkit/ICustodyOracle.sol";

/// @notice CustodyOracle for ERC7943-FundKit.
/// @dev
/// - Stores latest CustodyData (totalUnderlyingAssets, asOfTimestamp, reportHash).
/// - Supports signed updates via EIP-712 (permissionless relay).
/// - Owner/operators can also set data directly (optional ops path).
/// - isFresh(maxAgeSeconds) is view and does NOT revert (returns false on missing/too-old).
contract CustodyOracle is ICustodyOracle {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error CustodyOracle_AlreadyInitialized();
    error CustodyOracle_InvalidAddress();
    error CustodyOracle_InvalidParam();
    error CustodyOracle_Paused();
    error CustodyOracle_BadSignature();
    error CustodyOracle_ReplayedNonce();
    error CustodyOracle_AsOfNotMonotonic();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);

    event Paused(bool paused);

    event SignerUpdated(address indexed oldSigner, address indexed newSigner);
    event DefaultMaxAgeUpdated(uint64 oldMaxAgeSeconds, uint64 newMaxAgeSeconds);

    event CustodyUpdated(
        uint256 totalUnderlyingAssets, uint64 asOfTimestamp, bytes32 reportHash, bytes32 ref
    );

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

    // Latest custody data stored
    FundKitTypes.CustodyData private _latest;

    // Authorized signer for custody attestations
    address public custodySigner;
    uint64 public signerGeneration;

    /// @notice Combine the current signer generation with an application-unique 192-bit nonce.
    function signingNonce(uint192 localNonce) external view returns (uint256) {
        return (uint256(signerGeneration) << 192) | uint256(localNonce);
    }

    // If isFresh(maxAgeSeconds==0) => use this as oracle policy (0 => "exists == fresh")
    uint64 public defaultMaxAgeSeconds;

    // Anti-replay: nonce usage per signer
    mapping(address => mapping(uint256 => bool)) public usedNonce;

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712
    // ─────────────────────────────────────────────────────────────────────────────
    bytes32 private constant _EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant _NAME_HASH = keccak256("FundKit CustodyOracle");
    bytes32 private constant _VERSION_HASH = keccak256("1");

    // We sign this payload:
    // CustodyAttestation(
    //   uint256 totalUnderlyingAssets,
    //   uint64  asOfTimestamp,
    //   bytes32 reportHash,
    //   uint256 nonce,
    //   uint64  sigDeadline
    // )
    bytes32 private constant _CUSTODY_ATTESTATION_TYPEHASH = keccak256(
        "CustodyAttestation(uint256 totalUnderlyingAssets,uint64 asOfTimestamp,bytes32 reportHash,uint256 nonce,uint64 sigDeadline)"
    );

    struct SignedCustody {
        FundKitTypes.CustodyData data;
        uint256 nonce;
        uint64 sigDeadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address owner_, address signer_, uint64 defaultMaxAgeSeconds_) {
        _init(owner_, signer_, defaultMaxAgeSeconds_);
    }

    function initialize(address owner_, address signer_, uint64 defaultMaxAgeSeconds_) external {
        _init(owner_, signer_, defaultMaxAgeSeconds_);
    }

    function _init(address owner_, address signer_, uint64 defaultMaxAgeSeconds_) internal {
        if (_initialized) revert CustodyOracle_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert CustodyOracle_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        custodySigner = signer_;
        emit SignerUpdated(address(0), signer_);

        defaultMaxAgeSeconds = defaultMaxAgeSeconds_;
        emit DefaultMaxAgeUpdated(0, defaultMaxAgeSeconds_);

        paused = false;
        emit Paused(false);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule (via ICustodyOracle)
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_CUSTODY;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ICustodyOracle
    // ─────────────────────────────────────────────────────────────────────────────

    function latest() external view override returns (FundKitTypes.CustodyData memory data) {
        return _latest;
    }

    /// @notice Returns whether the latest custody attestation is within the freshness window.
    /// @dev MUST NOT revert; returns false if missing/too old.
    /// @param maxAgeSeconds If 0, uses oracle policy defaultMaxAgeSeconds (0 => "exists == fresh").
    function isFresh(uint64 maxAgeSeconds) external view override returns (bool) {
        FundKitTypes.CustodyData memory d = _latest;
        uint64 asOf = d.asOfTimestamp;
        if (paused || asOf == 0 || uint256(asOf) > block.timestamp) return false;

        uint64 window = maxAgeSeconds;
        if (window == 0) window = defaultMaxAgeSeconds;

        // Policy: if window==0 => "exists == fresh"
        if (window == 0) return true;

        // If report is from the future, treat as not fresh (defensive)
        if (uint256(asOf) > block.timestamp) return false;

        unchecked {
            return (block.timestamp - uint256(asOf)) <= uint256(window);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert CustodyOracle_InvalidAddress();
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
        if (op == address(0)) revert CustodyOracle_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        if (!p && msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        paused = p;
        emit Paused(p);
    }

    function setSigner(address newSigner) external onlyOwner {
        address old = custodySigner;
        if (old != newSigner) signerGeneration += 1;
        custodySigner = newSigner;
        emit SignerUpdated(old, newSigner);
    }

    function setDefaultMaxAgeSeconds(uint64 newMaxAgeSeconds) external onlyOwner {
        uint64 old = defaultMaxAgeSeconds;
        defaultMaxAgeSeconds = newMaxAgeSeconds;
        emit DefaultMaxAgeUpdated(old, newMaxAgeSeconds);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Custody updates
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Operator path: set custody data directly (no signature).
    function setCustody(FundKitTypes.CustodyData calldata data, bytes32 ref) external onlyOwnerOrOperator {
        if (paused) revert CustodyOracle_Paused();
        _apply(data, ref);
    }

    /// @notice Permissionless path: submit signed custody attestation.
    /// @dev signedBlob must be abi.encode(SignedCustody({...}))
    function submitSignedCustody(bytes calldata signedBlob, bytes32 ref) external {
        if (paused) revert CustodyOracle_Paused();

        SignedCustody memory sc = abi.decode(signedBlob, (SignedCustody));

        (bool ok,) = _verifySigned(sc, true);
        if (!ok) revert CustodyOracle_BadSignature();

        usedNonce[custodySigner][sc.nonce] = true;

        _apply(sc.data, ref);
    }

    /// @notice Helper (view): verify a signed blob without mutating state.
    function verifySignedCustody(bytes calldata signedBlob)
        external
        view
        returns (bool ok, FundKitTypes.CustodyData memory data)
    {
        if (signedBlob.length != 256) return (false, data);
        uint256 asOfWord;
        uint256 deadlineWord;
        uint256 vWord;
        // Validate narrow ABI values before decoding so malformed input returns false.
        assembly ("memory-safe") {
            asOfWord := calldataload(add(signedBlob.offset, 32))
            deadlineWord := calldataload(add(signedBlob.offset, 128))
            vWord := calldataload(add(signedBlob.offset, 160))
        }
        if (asOfWord > type(uint64).max || deadlineWord > type(uint64).max || vWord > type(uint8).max) {
            return (false, data);
        }
        SignedCustody memory sc = abi.decode(signedBlob, (SignedCustody));
        (ok, data) = _verifySigned(sc, true);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: apply data (sanity + monotonicity)
    // ─────────────────────────────────────────────────────────────────────────────
    function _apply(FundKitTypes.CustodyData memory data, bytes32 ref) internal {
        // asOfTimestamp is required for freshness semantics
        if (
            data.asOfTimestamp == 0 || uint256(data.asOfTimestamp) > block.timestamp
                || data.reportHash == bytes32(0)
        ) revert CustodyOracle_InvalidParam();

        FundKitTypes.CustodyData memory prev = _latest;

        // asOfTimestamp monotonic (non-decreasing). If you want strict, change to <=
        if (data.asOfTimestamp < prev.asOfTimestamp) {
            revert CustodyOracle_AsOfNotMonotonic();
        }

        _latest = data;

        emit CustodyUpdated(data.totalUnderlyingAssets, data.asOfTimestamp, data.reportHash, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal: signature verification (EIP-712)
    // ─────────────────────────────────────────────────────────────────────────────
    function _verifySigned(SignedCustody memory sc, bool checkNonce)
        internal
        view
        returns (bool ok, FundKitTypes.CustodyData memory data)
    {
        data = sc.data;

        // deadline for signature usage
        if (sc.sigDeadline != 0 && uint64(block.timestamp) > sc.sigDeadline) {
            return (false, data);
        }

        address signer = custodySigner;
        if (signer == address(0)) return (false, data);

        if (uint64(sc.nonce >> 192) != signerGeneration) return (false, data);
        if (checkNonce && usedNonce[signer][sc.nonce]) {
            return (false, data);
        }

        bytes32 digest = _hashTypedDataV4(_hashCustodyAttestation(sc));
        address recovered = _recover(digest, sc.v, sc.r, sc.s);
        if (recovered != signer) {
            return (false, data);
        }

        return (true, data);
    }

    function _hashCustodyAttestation(SignedCustody memory sc) internal pure returns (bytes32) {
        FundKitTypes.CustodyData memory d = sc.data;
        return keccak256(
            abi.encode(
                _CUSTODY_ATTESTATION_TYPEHASH,
                d.totalUnderlyingAssets,
                d.asOfTimestamp,
                d.reportHash,
                sc.nonce,
                sc.sigDeadline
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
        if (
            uint256(s) == 0 || uint256(s) > 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0
        ) return address(0);
        return ecrecover(digest, v, r, s);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Optional helper for over-collateral mint caps (off-chain / FundManager can use it)
    // maxShareSupply(nav1e18) = totalUnderlyingAssets * 1e18 / nav1e18
    // ─────────────────────────────────────────────────────────────────────────────
    function maxShareSupply(uint256 nav1e18) external view returns (uint256) {
        if (nav1e18 == 0) return 0;
        FundKitTypes.CustodyData memory d = _latest;
        // 512-bit mulDivDown to avoid overflow on assets * 1e18
        return _mulDivDown(d.totalUnderlyingAssets, 1e18, nav1e18);
    }

    /// @notice Decimal-aware cap in raw share units; underlying report uses raw settlement units.
    function maxShareSupplyForDecimals(uint256 nav1e18, uint8 assetDecimals, uint8 shareDecimals)
        external
        view
        returns (uint256)
    {
        if (assetDecimals > 18 || shareDecimals > 18 || nav1e18 == 0) return 0;
        return _mulDivDown(
            _latest.totalUnderlyingAssets,
            10 ** (18 + uint256(shareDecimals) - uint256(assetDecimals)),
            nav1e18
        );
    }

    function _mulDivDown(uint256 x, uint256 y, uint256 d) internal pure returns (uint256) {
        if (d == 0) return 0;
        uint256 high;
        // Only the high limb is needed to reject an overflowing quotient in this fail-closed view.
        assembly ("memory-safe") {
            let low := mul(x, y)
            let mm := mulmod(x, y, not(0))
            high := sub(sub(mm, low), lt(mm, low))
        }
        if (high >= d) return 0;
        return Math512.mulDiv(x, y, d);
    }
}
