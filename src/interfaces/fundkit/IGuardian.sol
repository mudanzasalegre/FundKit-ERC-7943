// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IGuardian is IFundKitModule {
    function isApproved(bytes32 opHash) external view returns (bool);
    function consumeApproval(bytes32 opHash) external;
}
