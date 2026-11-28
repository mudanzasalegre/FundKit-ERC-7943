// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IBridgeAdapter is IFundKitModule {
    function bridgeMint(address to, uint256 amount, bytes32 srcChain, bytes32 srcTx) external;
    function bridgeBurn(address from, uint256 amount, bytes32 dstChain, bytes32 dstAccount) external;
}
