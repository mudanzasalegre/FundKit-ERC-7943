// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @notice Minimal ERC20 mock (18 decimals) for tests.
/// @dev Mint/Burn are gated by `minters` (managed by `owner`) so invariant/integration harnesses can control supply.
contract MockERC20 {
    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-20
    // ─────────────────────────────────────────────────────────────────────────────

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    error ERC20InvalidSender(address sender);
    error ERC20InvalidReceiver(address receiver);
    error ERC20InsufficientBalance(address from, uint256 amount, uint256 balance);
    error ERC20InsufficientAllowance(address spender, uint256 amount, uint256 allowance);

    string public name;
    string public symbol;

    uint8 public constant decimals = 18;

    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    // ─────────────────────────────────────────────────────────────────────────────
    // Access (test harness)
    // ─────────────────────────────────────────────────────────────────────────────

    event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);
    event MinterSet(address indexed minter, bool allowed);

    error MockERC20_Unauthorized();

    address public owner;
    mapping(address => bool) public isMinter;

    modifier onlyOwner() {
        if (msg.sender != owner) revert MockERC20_Unauthorized();
        _;
    }

    modifier onlyMinter() {
        if (!isMinter[msg.sender]) revert MockERC20_Unauthorized();
        _;
    }

    constructor(string memory name_, string memory symbol_) {
        name = name_;
        symbol = symbol_;
        owner = msg.sender;
        isMinter[msg.sender] = true;
        emit MinterSet(msg.sender, true);
        emit OwnershipTransferred(address(0), msg.sender);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ERC20InvalidReceiver(address(0));
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setMinter(address minter, bool allowed) external onlyOwner {
        if (minter == address(0)) revert ERC20InvalidReceiver(address(0));
        isMinter[minter] = allowed;
        emit MinterSet(minter, allowed);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC-20 functions
    // ─────────────────────────────────────────────────────────────────────────────

    function approve(address spender, uint256 amount) external returns (bool) {
        if (spender == address(0)) revert ERC20InvalidReceiver(address(0));
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert ERC20InsufficientAllowance(msg.sender, amount, allowed);
            unchecked {
                allowance[from][msg.sender] = allowed - amount;
            }
            emit Approval(from, msg.sender, allowance[from][msg.sender]);
        }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        if (from == address(0)) revert ERC20InvalidSender(address(0));
        if (to == address(0)) revert ERC20InvalidReceiver(address(0));

        uint256 bal = balanceOf[from];
        if (bal < amount) revert ERC20InsufficientBalance(from, amount, bal);

        unchecked {
            balanceOf[from] = bal - amount;
            balanceOf[to] += amount;
        }

        emit Transfer(from, to, amount);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Mint/Burn (controlled)
    // ─────────────────────────────────────────────────────────────────────────────

    function mint(address to, uint256 amount) external onlyMinter {
        if (to == address(0)) revert ERC20InvalidReceiver(address(0));
        if (amount == 0) return;

        totalSupply += amount;
        unchecked {
            balanceOf[to] += amount;
        }
        emit Transfer(address(0), to, amount);
    }

    function burn(address from, uint256 amount) external onlyMinter {
        _burn(from, amount);
    }

    /// @notice Standard-style burn using allowance (handy for some test flows).
    function burnFrom(address from, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert ERC20InsufficientAllowance(msg.sender, amount, allowed);
            unchecked {
                allowance[from][msg.sender] = allowed - amount;
            }
            emit Approval(from, msg.sender, allowance[from][msg.sender]);
        }
        _burn(from, amount);
        return true;
    }

    function _burn(address from, uint256 amount) internal {
        if (from == address(0)) revert ERC20InvalidSender(address(0));
        if (amount == 0) return;

        uint256 bal = balanceOf[from];
        if (bal < amount) revert ERC20InsufficientBalance(from, amount, bal);

        unchecked {
            balanceOf[from] = bal - amount;
            totalSupply -= amount;
        }
        emit Transfer(from, address(0), amount);
    }
}
