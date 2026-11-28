// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IFreezeModule is IFundKitModule {
    // ERC-7943 getFrozenTokens semantic: view, no revert, puede ser > balance.
    function getFrozenTokens(address account) external view returns (uint256);

    // ERC-7943 setFrozenTokens: admin, puede revertir.
    function setFrozenTokens(address account, uint256 amount) external;
}
