// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {IFreezeModule} from "src/interfaces/fundkit/IFreezeModule.sol";

contract FreezeReverter is IFreezeModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_FREEZE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function getFrozenTokens(address) external pure override returns (uint256) {
        revert("FREEZE_REVERT");
    }

    function setFrozenTokens(address, uint256) external pure override {
        revert("FREEZE_REVERT");
    }
}

contract FreezeGasBomb is IFreezeModule {
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_FREEZE;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function getFrozenTokens(address) external pure override returns (uint256) {
        _burnGas();
        return 0;
    }

    function setFrozenTokens(address, uint256) external pure override {
        _burnGas();
    }

    function _burnGas() internal pure {
        assembly {
            for {} 1 {} {}
        }
    }
}
