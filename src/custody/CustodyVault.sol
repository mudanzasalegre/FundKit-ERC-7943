// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundManager} from "../fund/FundManager.sol";

interface IVaultAsset {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

/// @notice On-chain cash treasury with explicit evidence for off-chain custodian releases.
/// @dev Off-chain recoverability remains the custodian's responsibility; a report is not a bank balance proof.
contract CustodyVault {
    FundManager public immutable manager;
    address public immutable underlying;
    address public immutable governance;
    address public custodian;
    bool transient private _entered;

    error Unauthorized();
    error InvalidConfiguration();
    error TransferFailed();
    event ManagerAllowance(bool enabled);
    event CustodianChanged(address indexed previous, address indexed current);
    event LiquidityFunded(address indexed payer, uint256 amount, bytes32 indexed referenceHash);
    event ReleasedToCustodian(address indexed custodian, uint256 amount, bytes32 indexed referenceHash);

    constructor(address manager_, address governance_, address custodian_) {
        if (
            manager_.code.length == 0 || governance_ == address(0) || custodian_ == address(0)
                || custodian_ == address(this) || custodian_ == manager_
        ) revert InvalidConfiguration();
        manager = FundManager(manager_);
        underlying = FundManager(manager_).settlementAsset();
        governance = governance_;
        custodian = custodian_;
    }

    modifier guarded() {
        if (_entered) revert TransferFailed();
        _entered = true;
        _;
        _entered = false;
    }

    modifier onlyGovernancePaused() {
        if (msg.sender != governance) revert Unauthorized();
        if (!manager.paused()) revert InvalidConfiguration();
        _;
    }

    function authorizeManager(bool enabled) external guarded onlyGovernancePaused {
        _call(abi.encodeCall(IVaultAsset.approve, (address(manager), 0)));
        if (enabled) _call(abi.encodeCall(IVaultAsset.approve, (address(manager), type(uint256).max)));
        emit ManagerAllowance(enabled);
    }

    function setCustodian(address next) external onlyGovernancePaused {
        if (next == address(0) || next == address(this) || next == address(manager)) {
            revert InvalidConfiguration();
        }
        address old = custodian;
        custodian = next;
        emit CustodianChanged(old, next);
    }

    function fundLiquidity(uint256 amount, bytes32 ref) external guarded {
        if (amount == 0 || ref == bytes32(0) || msg.sender == address(this)) revert InvalidConfiguration();
        uint256 beforeBalance = IVaultAsset(underlying).balanceOf(address(this));
        uint256 payerBefore = IVaultAsset(underlying).balanceOf(msg.sender);
        _call(abi.encodeCall(IVaultAsset.transferFrom, (msg.sender, address(this), amount)));
        uint256 afterBalance = IVaultAsset(underlying).balanceOf(address(this));
        uint256 payerAfter = IVaultAsset(underlying).balanceOf(msg.sender);
        if (
            afterBalance < beforeBalance || afterBalance - beforeBalance != amount || payerAfter > payerBefore
                || payerBefore - payerAfter != amount
        ) revert TransferFailed();
        emit LiquidityFunded(msg.sender, amount, ref);
    }

    function releaseToCustodian(uint256 amount, bytes32 ref) external guarded onlyGovernancePaused {
        if (
            amount == 0 || ref == bytes32(0) || manager.treasury() != address(this)
                || manager.totalEscrowAssets() != 0 || manager.totalEscrowShares() != 0
        ) revert InvalidConfiguration();
        address receiver = custodian;
        uint256 vaultBefore = IVaultAsset(underlying).balanceOf(address(this));
        uint256 receiverBefore = IVaultAsset(underlying).balanceOf(receiver);
        _call(abi.encodeCall(IVaultAsset.transfer, (receiver, amount)));
        uint256 vaultAfter = IVaultAsset(underlying).balanceOf(address(this));
        uint256 receiverAfter = IVaultAsset(underlying).balanceOf(receiver);
        if (
            vaultAfter > vaultBefore || vaultBefore - vaultAfter != amount || receiverAfter < receiverBefore
                || receiverAfter - receiverBefore != amount
        ) revert TransferFailed();
        emit ReleasedToCustodian(receiver, amount, ref);
    }

    function _call(bytes memory data) private {
        (bool ok, bytes memory result) = underlying.call(data);
        if (!ok || (result.length != 0 && (result.length != 32 || !abi.decode(result, (bool))))) {
            revert TransferFailed();
        }
    }
}
