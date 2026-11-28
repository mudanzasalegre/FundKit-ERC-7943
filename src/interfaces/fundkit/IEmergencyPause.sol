// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IEmergencyPause is IFundKitModule {
    function transfersPaused() external view returns (bool);
    function fundOpsPaused() external view returns (bool);
    function oraclePaused() external view returns (bool);

    function pauseTransfers(bool paused) external;
    function pauseFundOps(bool paused) external;
    function pauseOracle(bool paused) external;
}
