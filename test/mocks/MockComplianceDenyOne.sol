// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

/// @dev Denies canTransact for a single address; canTransfer otherwise true.
contract MockComplianceDenyOne is IComplianceModule {
    address public immutable denied;

    constructor(address denied_) {
        denied = denied_;
    }

    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address account) external view override returns (bool) {
        return account != denied && account != address(0);
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        return true;
    }

    function transferStatus(
        address from,
        address to,
        uint256 /*amount*/
    )
        external
        view
        override
        returns (bool ok, FundKitTypes.BlockReason reason)
    {
        // Minimal reasoning for UX: only covers deny-one case.
        if (from == denied || to == denied) return (false, FundKitTypes.BlockReason.TO_CANNOT_TRANSACT);
        return (true, FundKitTypes.BlockReason.OK);
    }

    function onTransfer(address, address, uint256) external pure override {}
    function onMint(address, uint256) external pure override {}
    function onBurn(address, uint256) external pure override {}
    function onForcedTransfer(address, address, uint256) external pure override {}
}
