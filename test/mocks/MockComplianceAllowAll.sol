// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

/// @dev Minimal compliance mock: allow everything; hooks no-op.
contract MockComplianceAllowAll is IComplianceModule {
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
