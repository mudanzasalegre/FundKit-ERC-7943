// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";

contract ComplianceAllowAll is IComplianceModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure override returns (bool) {
        return true;
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        return true;
    }

    function transferStatus(address, address, uint256)
        external
        pure
        override
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        return (true, FundKitTypes.BlockReason.OK);
    }

    function onTransfer(address, address, uint256) external pure override {}
    function onMint(address, uint256) external pure override {}
    function onBurn(address, uint256) external pure override {}
    function onForcedTransfer(address, address, uint256) external pure override {}
}

contract ComplianceReverter is IComplianceModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure override returns (bool) {
        revert("COMPLIANCE_REVERT");
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        revert("COMPLIANCE_REVERT");
    }

    function transferStatus(address, address, uint256)
        external
        pure
        override
        returns (bool, FundKitTypes.BlockReason)
    {
        revert("COMPLIANCE_REVERT");
    }

    function onTransfer(address, address, uint256) external pure override {}
    function onMint(address, uint256) external pure override {}
    function onBurn(address, uint256) external pure override {}
    function onForcedTransfer(address, address, uint256) external pure override {}
}

contract ComplianceGasBomb is IComplianceModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure override returns (bool) {
        _burnGas();
        return true;
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        _burnGas();
        return true;
    }

    function transferStatus(address, address, uint256)
        external
        pure
        override
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        _burnGas();
        return (true, FundKitTypes.BlockReason.OK);
    }

    function onTransfer(address, address, uint256) external pure override {}
    function onMint(address, uint256) external pure override {}
    function onBurn(address, uint256) external pure override {}
    function onForcedTransfer(address, address, uint256) external pure override {}

    function _burnGas() internal pure {
        // infinite loop will OOG under token's staticcall stipend (fail-closed).
        assembly {
            for {} 1 {} {}
        }
    }
}
