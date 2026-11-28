// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

library FundKitTypes {
    // SemVer compacta: 2_00_00 => 20000
    uint64 internal constant API_VERSION = 20000;

    // Gas stipend para staticcall en vistas (configurable por el token, defaults aquí).
    uint32 internal constant DEFAULT_GAS_COMPLIANCE_VIEW = 200_000;
    uint32 internal constant DEFAULT_GAS_CUSTODY_VIEW = 160_000;

    // Module IDs (congelados). Recomendación: bytes32 constant = keccak256("ERC7943-FundKit:<NAME>:v1")
    bytes32 internal constant MODULE_COMPLIANCE = keccak256("ERC7943-FundKit:Compliance:v1");
    bytes32 internal constant MODULE_FREEZE = keccak256("ERC7943-FundKit:Freeze:v1");
    bytes32 internal constant MODULE_FORCED_XFER = keccak256("ERC7943-FundKit:ForcedTransfer:v1");
    bytes32 internal constant MODULE_NAV_ORACLE = keccak256("ERC7943-FundKit:NAVOracle:v1");
    bytes32 internal constant MODULE_CUSTODY = keccak256("ERC7943-FundKit:CustodyOracle:v1");
    bytes32 internal constant MODULE_YIELD = keccak256("ERC7943-FundKit:YieldModule:v1");
    bytes32 internal constant MODULE_QUEUE = keccak256("ERC7943-FundKit:SettlementQueue:v1");
    bytes32 internal constant MODULE_PROOFS = keccak256("ERC7943-FundKit:ProofRegistry:v1");
    bytes32 internal constant MODULE_DOCS = keccak256("ERC7943-FundKit:DocumentRegistry:v1");
    bytes32 internal constant MODULE_GUARDIAN = keccak256("ERC7943-FundKit:Guardian:v1");
    bytes32 internal constant MODULE_BRIDGE = keccak256("ERC7943-FundKit:BridgeAdapter:v1");

    // Reason codes opcionales (no filtran PII). 0 = OK.
    enum BlockReason {
        OK,
        PAUSED,
        FROM_CANNOT_TRANSACT,
        TO_CANNOT_TRANSACT,
        COMPLIANCE_RULE,
        INSUFFICIENT_UNFROZEN,
        STALE_NAV,
        CUSTODY_NOT_FRESH,
        INVALID_MODE
    }

    // Identity payload packed. Layout congelado:
    // bits [0..15]   jurisdiction (uint16)
    // bits [16..23]  tier (uint8)
    // bits [24..55]  flags (uint32)
    // bits [56..95]  expiry (uint40 unix seconds)
    // bits [96..127] providerId (uint32)
    // bits [128..255] reserved
    struct PackedIdentity {
        uint256 data;
    }

    // NAV snapshot (oracle)
    struct NavData {
        uint256 nav1e18; // price per share, 1e18
        uint64 timestamp; // as-of
        uint32 epoch; // monotonic
        uint64 validUntil; // optional expiry
    }

    // Custody attestation
    struct CustodyData {
        uint256 totalUnderlyingAssets; // units of settlement asset (or agreed unit)
        uint64 asOfTimestamp;
        bytes32 reportHash; // hash of off-chain report
    }

    // Settlement Queue request
    enum RequestStatus {
        NONE,
        PENDING,
        PARTIAL,
        PROCESSED,
        CANCELED,
        EXPIRED
    }

    struct Request {
        uint256 id;
        address account;
        uint256 amount; // assets for deposit OR shares for redeem (see RequestKind)
        uint256 limit; // minSharesOut (deposit) OR minAssetsOut (redeem)
        uint64 deadline;
        RequestStatus status;
    }

    enum RequestKind {
        DEPOSIT,
        REDEEM
    }
}
