// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

/// @dev Infinite-loop gas bomb to force staticcall failure under stipend.
contract MockComplianceGasBomb is IComplianceModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure override returns (bool) {
        while (true) {}
        // solhint-disable-next-line no-unreachable
        return false;
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        while (true) {}
        // solhint-disable-next-line no-unreachable
        return false;
    }

    function transferStatus(address, address, uint256)
        external
        pure
        override
        returns (bool, FundKitTypes.BlockReason)
    {
        while (true) {}
        // solhint-disable-next-line no-unreachable
        return (false, FundKitTypes.BlockReason.COMPLIANCE_RULE);
    }

    function onTransfer(address, address, uint256) external pure override {
        while (true) {}
    }

    function onMint(address, uint256) external pure override {
        while (true) {}
    }

    function onBurn(address, uint256) external pure override {
        while (true) {}
    }

    function onForcedTransfer(address, address, uint256) external pure override {
        while (true) {}
    }
}
