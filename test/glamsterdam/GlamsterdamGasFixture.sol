// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @dev Local test fixture only. Never part of a production fund.
contract GlamsterdamGasFixture {
    mapping(uint256 => uint256) public slot;

    function write(uint256 key, uint256 value) external {
        slot[key] = value;
    }
}
