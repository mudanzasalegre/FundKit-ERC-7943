// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IDocumentRegistry} from "../interfaces/fundkit/IDocumentRegistry.sol";

/// @notice DocumentRegistry for ERC7943-FundKit.
/// @dev
/// - Stores hashes (e.g. IPFS CID hash / PDF hash / Merkle root) for documents associated with the fund.
/// - `docType` is a bytes32 key (recommended: keccak256("PROSPECTUS"), keccak256("KID"), keccak256("TERMS"), etc).
/// - Keeps full history per docType (extra helpers), while `latestDocument()` returns the most recently recorded entry.
/// - Ownership: two-step. Operators can record docs.
contract DocumentRegistry is IDocumentRegistry {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error DocumentRegistry_AlreadyInitialized();
    error DocumentRegistry_InvalidAddress();
    error DocumentRegistry_InvalidParam();
    error DocumentRegistry_Paused();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events (extras)
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);
    event Paused(bool paused);

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership / Operators
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // State
    // ─────────────────────────────────────────────────────────────────────────────
    bool public paused;
    bool private _initialized;

    struct DocEntry {
        bytes32 docHash;
        uint64 effectiveDate; // semantic date (can be as-of date); not necessarily block.timestamp
        uint64 recordedAt; // block timestamp when recorded
    }

    // docType => history
    mapping(bytes32 => DocEntry[]) private _history;

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address owner_) {
        _init(owner_);
    }

    function initialize(address owner_) external {
        _init(owner_);
    }

    function _init(address owner_) internal {
        if (_initialized) revert DocumentRegistry_AlreadyInitialized();
        _initialized = true;

        if (owner_ == address(0)) revert DocumentRegistry_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        paused = false;
        emit Paused(false);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_DOCS;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert DocumentRegistry_InvalidAddress();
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
        if (op == address(0)) revert DocumentRegistry_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        paused = p;
        emit Paused(p);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IDocumentRegistry (frozen API)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Record a new document hash for a given docType.
    /// @dev
    /// - Monotonic `effectiveDate` per docType is enforced to keep "latest" deterministic & cheap.
    /// - If you need to backfill older docs, record them in chronological order, or use effectiveDate=0 to mean "immediate".
    function recordDocument(bytes32 docType, bytes32 docHash, uint64 effectiveDate)
        external
        override
        onlyOwnerOrOperator
    {
        if (paused) revert DocumentRegistry_Paused();
        if (docType == bytes32(0) || docHash == bytes32(0)) revert DocumentRegistry_InvalidParam();

        DocEntry[] storage arr = _history[docType];

        // Enforce monotonic effectiveDate to keep latestDocument O(1) and unambiguous.
        if (arr.length != 0) {
            uint64 prevEff = arr[arr.length - 1].effectiveDate;
            if (effectiveDate < prevEff) revert DocumentRegistry_InvalidParam();
        }

        uint64 recAt = uint64(block.timestamp);
        arr.push(DocEntry({docHash: docHash, effectiveDate: effectiveDate, recordedAt: recAt}));

        emit DocumentRecorded(docType, docHash, effectiveDate);
    }

    /// @notice Return latest recorded document for docType (or zeros if none).
    function latestDocument(bytes32 docType)
        external
        view
        override
        returns (bytes32 docHash, uint64 effectiveDate)
    {
        DocEntry[] storage arr = _history[docType];
        uint256 n = arr.length;
        if (n == 0) return (bytes32(0), uint64(0));
        DocEntry storage e = arr[n - 1];
        return (e.docHash, e.effectiveDate);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Extras (not part of frozen API; safe additions)
    // ─────────────────────────────────────────────────────────────────────────────

    function documentCount(bytes32 docType) external view returns (uint256) {
        return _history[docType].length;
    }

    function documentAt(bytes32 docType, uint256 index)
        external
        view
        returns (bytes32 docHash, uint64 effectiveDate, uint64 recordedAt)
    {
        DocEntry[] storage arr = _history[docType];
        if (index >= arr.length) revert DocumentRegistry_InvalidParam();
        DocEntry storage e = arr[index];
        return (e.docHash, e.effectiveDate, e.recordedAt);
    }

    /// @notice Convenience: returns the latest entry including recordedAt.
    function latestEntry(bytes32 docType)
        external
        view
        returns (bytes32 docHash, uint64 effectiveDate, uint64 recordedAt)
    {
        DocEntry[] storage arr = _history[docType];
        uint256 n = arr.length;
        if (n == 0) return (bytes32(0), uint64(0), uint64(0));
        DocEntry storage e = arr[n - 1];
        return (e.docHash, e.effectiveDate, e.recordedAt);
    }
}
