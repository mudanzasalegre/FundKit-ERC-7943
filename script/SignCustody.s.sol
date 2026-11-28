// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import "forge-std/Script.sol";
import "forge-std/console2.sol";

interface ICustodyOracleLike {
    function signingNonce(uint192 localNonce) external view returns (uint256);
    function submitSignedCustody(bytes calldata signedBlob, bytes32 ref) external;

    // optional (if implemented like FundKit CustodyOracle)
    function verifySignedCustody(bytes calldata signedBlob)
        external
        view
        returns (bool ok, CustodyData memory data);
}

// ABI types (duplicated to avoid importing FundKitTypes in scripts)
struct CustodyData {
    uint256 totalUnderlyingAssets;
    uint64 asOfTimestamp;
    bytes32 reportHash;
}

struct SignedCustody {
    CustodyData data;
    uint256 nonce;
    uint64 sigDeadline;
    uint8 v;
    bytes32 r;
    bytes32 s;
}

contract SignCustody is Script {
    error InvalidEnvironmentValue();
    // EIP-712 Domain (MUST match CustodyOracle)
    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant NAME_HASH = keccak256("FundKit CustodyOracle");
    bytes32 private constant VERSION_HASH = keccak256("1");

    // Typehash (MUST match CustodyOracle)
    bytes32 private constant CUSTODY_ATTESTATION_TYPEHASH = keccak256(
        "CustodyAttestation(uint256 totalUnderlyingAssets,uint64 asOfTimestamp,bytes32 reportHash,uint256 nonce,uint64 sigDeadline)"
    );

    // Pack env inputs into a struct to avoid "stack too deep" during compilation.
    struct Env {
        address oracle;
        uint256 signerPk;
        uint256 totalAssets;
        uint64 asOfTs;
        bytes32 reportHash;
        uint256 nonce;
        uint64 sigDeadline;
        bytes32 ref;
        bool broadcastSubmit;
    }

    function run() external {
        Env memory e;

        // Required
        e.oracle = vm.envAddress("CUSTODY_ORACLE");
        e.signerPk = vm.envUint("SIGNER_PK");

        e.totalAssets = vm.envUint("TOTAL_UNDERLYING_ASSETS");
        e.asOfTs = _env64("ASOF_TIMESTAMP");
        e.reportHash = vm.envBytes32("REPORT_HASH");

        uint256 localNonce = vm.envUint("NONCE");
        if (localNonce > type(uint192).max) revert InvalidEnvironmentValue();
        e.nonce = ICustodyOracleLike(e.oracle).signingNonce(uint192(localNonce));
        e.sigDeadline = _env64("SIG_DEADLINE");

        // Optional
        if (vm.envOr("REF", false)) {
            e.ref = vm.envBytes32("REF_BYTES32");
        }
        e.broadcastSubmit = vm.envOr("SUBMIT", false);

        // 1) structHash
        bytes32 structHash = keccak256(
            abi.encode(
                CUSTODY_ATTESTATION_TYPEHASH, e.totalAssets, e.asOfTs, e.reportHash, e.nonce, e.sigDeadline
            )
        );

        // 2) domain separator
        bytes32 domainSeparator =
            keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, e.oracle));

        // 3) digest
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));

        // 4) sign
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(e.signerPk, digest);

        // 5) ABI encode EXACT for CustodyOracle: abi.encode(SignedCustody)
        SignedCustody memory sc;
        sc.data.totalUnderlyingAssets = e.totalAssets;
        sc.data.asOfTimestamp = e.asOfTs;
        sc.data.reportHash = e.reportHash;
        sc.nonce = e.nonce;
        sc.sigDeadline = e.sigDeadline;
        sc.v = v;
        sc.r = r;
        sc.s = s;

        bytes memory signedBlob = abi.encode(sc);

        // Logs for integration/tests
        console2.log("chainId:", block.chainid);
        console2.log("oracle:", e.oracle);
        console2.log("signer:", vm.addr(e.signerPk));
        console2.logBytes32(digest);

        console2.log("signedBlob (abi.encode(SignedCustody)):");
        console2.logBytes(signedBlob);

        // (Optional) on-chain verify (if exists)
        {
            (bool ok, bytes memory ret) =
                e.oracle.staticcall(abi.encodeWithSignature("verifySignedCustody(bytes)", signedBlob));
            if (ok && ret.length >= 32) {
                (bool verified,) = abi.decode(ret, (bool, CustodyData));
                console2.log("verifySignedCustody:", verified);
            }
        }

        // (Optional) submit on-chain
        if (e.broadcastSubmit) {
            vm.startBroadcast();
            ICustodyOracleLike(e.oracle).submitSignedCustody(signedBlob, e.ref);
            vm.stopBroadcast();
            console2.log("Submitted to CustodyOracle with ref:");
            console2.logBytes32(e.ref);
        }
    }

    function _env64(string memory key) internal view returns (uint64) {
        uint256 value = vm.envUint(key);
        if (value > type(uint64).max) revert InvalidEnvironmentValue();
        return uint64(value);
    }
}
