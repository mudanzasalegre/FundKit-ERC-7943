// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

interface IMintBurnShare {
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
}
