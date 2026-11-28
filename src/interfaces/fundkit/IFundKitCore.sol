// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

interface IFundKitCore {
    // --- module getters ---
    function complianceModule() external view returns (address);
    function freezeModule() external view returns (address);
    function forcedTransferModule() external view returns (address);
    function navOracle() external view returns (address);
    function custodyOracle() external view returns (address);
    function yieldModule() external view returns (address);
    function settlementQueue() external view returns (address);
    function proofRegistry() external view returns (address);
    function documentRegistry() external view returns (address);
    function guardian() external view returns (address);

    // --- view gas limits for safe staticcalls (fail-closed if module fails) ---
    function viewGasCompliance() external view returns (uint32);
    function viewGasCustody() external view returns (uint32);

    // --- admin setters (must emit events in implementation) ---
    function setComplianceModule(address module) external;
    function setFreezeModule(address module) external;
    function setForcedTransferModule(address module) external;
    function setNavOracle(address oracle) external;
    function setCustodyOracle(address oracle) external;
    function setYieldModule(address module) external;
    function setSettlementQueue(address queue) external;
    function setProofRegistry(address registry) external;
    function setDocumentRegistry(address registry) external;
    function setGuardian(address guardian_) external;

    function setViewGasLimits(uint32 gasCompliance, uint32 gasCustody) external;
}
