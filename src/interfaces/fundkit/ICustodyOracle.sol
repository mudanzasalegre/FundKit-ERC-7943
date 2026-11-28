// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";
import {FundKitTypes} from "./FundKitTypes.sol";

interface ICustodyOracle is IFundKitModule {
    function latest() external view returns (FundKitTypes.CustodyData memory);
    function isFresh(uint64 maxAgeSeconds) external view returns (bool);
}
