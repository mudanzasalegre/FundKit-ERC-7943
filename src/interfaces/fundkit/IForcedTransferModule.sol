// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IForcedTransferModule is IFundKitModule {
    function forcedTransfer(address from, address to, uint256 amount) external;
}
