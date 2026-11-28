// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import "forge-std/Script.sol";
import "forge-std/console2.sol";

import {FundKitTypes} from "../src/interfaces/fundkit/FundKitTypes.sol";

interface INavSigningNonce {
    function signingNonce(uint192 localNonce) external view returns (uint256);
}

contract BuildSignedNav is Script {
    error InvalidEnvironmentValue();
    bytes32 private constant _EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    bytes32 private constant _NAME_HASH = keccak256("FundKit NavOracle");
    bytes32 private constant _VERSION_HASH = keccak256("1");

    bytes32 private constant _NAV_ATTESTATION_TYPEHASH = keccak256(
        "NavAttestation(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil,uint256 nonce,uint64 sigDeadline)"
    );

    struct SignedNav {
        FundKitTypes.NavData nav;
        uint256 nonce;
        uint64 sigDeadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function run() external view {
        // Env vars:
        // NAV_SIGNER_PK (uint)
        // NAV_ORACLE (address)
        // NAV_1E18 (uint)
        // NAV_TS (uint)          // uint64
        // NAV_EPOCH (uint)       // uint32
        // NAV_VALID_UNTIL (uint) // uint64
        // NAV_NONCE (uint192 local nonce; generation read from oracle)
        // NAV_SIG_DEADLINE (uint)// uint64

        uint256 pk = vm.envUint("NAV_SIGNER_PK");
        address oracle = vm.envAddress("NAV_ORACLE");

        uint256 nav1e18 = vm.envUint("NAV_1E18");
        uint64 ts = _env64("NAV_TS");
        uint256 epochRaw = vm.envUint("NAV_EPOCH");
        if (epochRaw > type(uint32).max) revert InvalidEnvironmentValue();
        uint32 epoch = uint32(epochRaw);
        uint64 validUntil = _env64("NAV_VALID_UNTIL");

        uint256 localNonce = vm.envUint("NAV_NONCE");
        if (localNonce > type(uint192).max) revert InvalidEnvironmentValue();
        uint256 nonce = INavSigningNonce(oracle).signingNonce(uint192(localNonce));
        uint64 sigDeadline = _env64("NAV_SIG_DEADLINE");

        FundKitTypes.NavData memory nav =
            FundKitTypes.NavData({nav1e18: nav1e18, timestamp: ts, epoch: epoch, validUntil: validUntil});

        bytes32 digest = _digest(oracle, nav, nonce, sigDeadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);

        SignedNav memory sn = SignedNav({nav: nav, nonce: nonce, sigDeadline: sigDeadline, v: v, r: r, s: s});

        bytes memory signedNav = abi.encode(sn);

        // Also produce the `sig` expected by INavOracle.verifySignedNav(nav, sig):
        // sig = abi.encode(nonce, sigDeadline, v, r, s)
        bytes memory sig = abi.encode(nonce, sigDeadline, v, r, s);

        console2.log("digest:");
        console2.logBytes32(digest);

        console2.log("signedNav (abi.encode(SignedNav)):");
        console2.logBytes(signedNav);

        console2.log("sig (for verifySignedNav(nav, sig)):");
        console2.logBytes(sig);
    }

    function _env64(string memory key) internal view returns (uint64) {
        uint256 value = vm.envUint(key);
        if (value > type(uint64).max) revert InvalidEnvironmentValue();
        return uint64(value);
    }

    function _digest(
        address verifyingContract,
        FundKitTypes.NavData memory nav,
        uint256 nonce,
        uint64 sigDeadline
    ) internal view returns (bytes32) {
        bytes32 domainSeparator = keccak256(
            abi.encode(_EIP712_DOMAIN_TYPEHASH, _NAME_HASH, _VERSION_HASH, block.chainid, verifyingContract)
        );

        bytes32 structHash = keccak256(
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

        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
    }
}
