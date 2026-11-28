// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IDocumentRegistry is IFundKitModule {
    event DocumentRecorded(bytes32 indexed docType, bytes32 indexed docHash, uint64 effectiveDate);

    function recordDocument(bytes32 docType, bytes32 docHash, uint64 effectiveDate) external;
    function latestDocument(bytes32 docType) external view returns (bytes32 docHash, uint64 effectiveDate);
}
