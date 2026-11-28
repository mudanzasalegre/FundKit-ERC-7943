// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

contract MockComplianceRevert is IComplianceModule {
    error MockRevert();

    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure override returns (bool) {
        revert MockRevert();
    }

    function canTransfer(address, address, uint256) external pure override returns (bool) {
        revert MockRevert();
    }

    function transferStatus(address, address, uint256)
        external
        pure
        override
        returns (bool, FundKitTypes.BlockReason)
    {
        revert MockRevert();
    }

    function onTransfer(address, address, uint256) external pure override {
        revert MockRevert();
    }

    function onMint(address, uint256) external pure override {
        revert MockRevert();
    }

    function onBurn(address, uint256) external pure override {
        revert MockRevert();
    }

    function onForcedTransfer(address, address, uint256) external pure override {
        revert MockRevert();
    }
}
