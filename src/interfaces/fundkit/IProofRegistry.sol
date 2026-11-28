// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IProofRegistry is IFundKitModule {
    event ProofRecorded(
        bytes32 indexed kind, bytes32 indexed proofHash, uint64 effectiveDate, bytes32 metaHash
    );

    function recordProof(bytes32 kind, bytes32 proofHash, uint64 effectiveDate, bytes32 metaHash) external;
    function latestProof(bytes32 kind)
        external
        view
        returns (bytes32 proofHash, uint64 effectiveDate, bytes32 metaHash);
}
