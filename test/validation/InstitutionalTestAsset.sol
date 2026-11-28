// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @notice Non-economic, six-decimal settlement fixture. Never deploy to mainnet.
/// @dev No external dependencies, fees, rebases, upgrade hooks, or arbitrary burning.
contract InstitutionalTestAsset {
    string public constant name = "FundKit TEST ONLY - NO VALUE";
    string public constant symbol = "FKTESTUSD";
    uint8 public constant decimals = 6;
    uint256 public constant CAP = 1_000_000_000 * 1e6;
    address public immutable issuer;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    error WrongNetwork();
    error InvalidOperation();

    constructor(address issuer_) {
        if (block.chainid != 31337 && block.chainid != 11155111) revert WrongNetwork();
        if (issuer_ == address(0)) revert InvalidOperation();
        issuer = issuer_;
    }
    function mint(address to, uint256 value) external {
        if (msg.sender != issuer || to == address(0) || value == 0 || value > CAP - totalSupply)
            revert InvalidOperation();
        totalSupply += value;
        balanceOf[to] += value;
        emit Transfer(address(0), to, value);
    }
    function approve(address spender, uint256 value) external returns (bool) {
        if (spender == address(0)) revert InvalidOperation();
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }
    function transfer(address to, uint256 value) external returns (bool) {
        _move(msg.sender, to, value);
        return true;
    }
    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        allowance[from][msg.sender] -= value;
        _move(from, to, value);
        return true;
    }
    function _move(address from, address to, uint256 value) private {
        if (to == address(0) || from == address(0)) revert InvalidOperation();
        balanceOf[from] -= value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
    }
}
