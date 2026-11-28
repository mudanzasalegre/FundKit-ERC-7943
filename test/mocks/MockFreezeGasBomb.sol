// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFreezeModule} from "src/interfaces/fundkit/IFreezeModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

contract MockFreezeGasBomb is IFreezeModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_FREEZE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function getFrozenTokens(address) external pure override returns (uint256) {
        while (true) {}
        // solhint-disable-next-line no-unreachable
        return 0;
    }

    function setFrozenTokens(address, uint256) external pure override {
        while (true) {}
    }
}
