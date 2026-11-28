// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

interface IFundKitModule {
    function moduleId() external pure returns (bytes32);
    function apiVersion() external pure returns (uint64);
}
