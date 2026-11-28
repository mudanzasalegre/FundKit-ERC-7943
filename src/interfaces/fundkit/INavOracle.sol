// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";
import {FundKitTypes} from "./FundKitTypes.sol";

interface INavOracle is IFundKitModule {
    function latest() external view returns (FundKitTypes.NavData memory);

    // (Opcional) verificación en view de paquete firmado
    function verifySignedNav(FundKitTypes.NavData calldata nav, bytes calldata sig)
        external
        view
        returns (bool);
}
