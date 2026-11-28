// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";

interface IYieldModule is IFundKitModule {
    // Hooks desde el token (hot path). Pueden revertir (si config así lo decide).
    function onTransfer(address from, address to, uint256 amount) external;
    function onMint(address to, uint256 amount) external;
    function onBurn(address from, uint256 amount) external;

    // User-facing
    function claim(address receiver) external returns (uint256 amountClaimed);
    function pending(address account) external view returns (uint256 amount);
}
