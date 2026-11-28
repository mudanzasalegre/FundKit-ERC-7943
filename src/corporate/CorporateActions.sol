// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundManager} from "../fund/FundManager.sol";
import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {INavOracle} from "../interfaces/fundkit/INavOracle.sol";

interface IActionShare {
    function yieldModule() external view returns (address);
    function totalSupply() external view returns (uint256);
}

interface IActionYield {
    function rewardToken() external view returns (address);
    function notifyReward(uint256 amount, bytes32 ref) external;
}

interface IActionAsset {
    function balanceOf(address account) external view returns (uint256);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

/// @notice Funded cash actions and document-backed notices with one-time execution.
/// @dev External valuations must include the ex-distribution treatment. Principal distributions
///      pay cash pro rata; they do not rewrite an external bond's legal principal automatically.
contract CorporateActions {
    enum Kind {
        Dividend,
        Distribution,
        PrincipalDistribution,
        MaturityNotice,
        OtherNotice
    }
    enum Status {
        Unknown,
        Announced,
        Executed,
        Canceled
    }

    struct Action {
        Kind kind;
        Status status;
        uint64 effectiveAt;
        uint32 announcedNavEpoch;
        uint256 amount;
        bytes32 documentHash;
        bytes32 executionReference;
    }

    FundManager public immutable manager;
    address public immutable governance;
    uint256 public nextId = 1;
    mapping(uint256 => Action) public actions;
    bool transient private _entered;

    error Unauthorized();
    error InvalidAction();
    error TransferFailed();
    event ActionAnnounced(
        uint256 indexed id, Kind kind, uint64 effectiveAt, uint256 amount, bytes32 documentHash
    );
    event ActionExecuted(uint256 indexed id, uint32 navEpoch, bytes32 referenceHash);
    event ActionCanceled(uint256 indexed id, bytes32 referenceHash);

    constructor(address manager_, address governance_) {
        if (manager_.code.length == 0 || governance_ == address(0)) revert InvalidAction();
        manager = FundManager(manager_);
        governance = governance_;
    }

    modifier onlyGovernance() {
        if (msg.sender != governance) revert Unauthorized();
        _;
    }
    modifier guarded() {
        if (_entered) revert TransferFailed();
        _entered = true;
        _;
        _entered = false;
    }

    function announce(Kind kind, uint64 effectiveAt, uint256 amount, bytes32 documentHash)
        external
        onlyGovernance
        returns (uint256 id)
    {
        if (
            effectiveAt < block.timestamp || documentHash == bytes32(0)
                || (uint8(kind) <= uint8(Kind.PrincipalDistribution) ? amount == 0 : amount != 0)
        ) revert InvalidAction();
        uint32 epoch = INavOracle(manager.navOracle()).latest().epoch;
        id = nextId++;
        actions[id] = Action(kind, Status.Announced, effectiveAt, epoch, amount, documentHash, bytes32(0));
        emit ActionAnnounced(id, kind, effectiveAt, amount, documentHash);
    }

    function cancel(uint256 id, bytes32 ref) external onlyGovernance {
        Action storage action = actions[id];
        if (action.status != Status.Announced || ref == bytes32(0)) revert InvalidAction();
        action.status = Status.Canceled;
        action.executionReference = ref;
        emit ActionCanceled(id, ref);
    }

    /// @notice Governance supplies the cash, after publishing a fresh ex-distribution NAV while paused.
    function executeDistribution(uint256 id, uint32 expectedNavEpoch, bytes32 ref)
        external
        guarded
        onlyGovernance
    {
        Action storage action = actions[id];
        _requireDue(action, ref);
        IActionShare share = IActionShare(manager.shareToken());
        address yieldAddress = share.yieldModule();
        address asset = manager.settlementAsset();
        if (
            uint8(action.kind) > uint8(Kind.PrincipalDistribution) || !manager.paused() || manager.mode() != 0
                || manager.totalEscrowAssets() != 0 || manager.totalEscrowShares() != 0
                || share.totalSupply() == 0 || yieldAddress == address(0)
                || IActionYield(yieldAddress).rewardToken() != asset
        ) revert InvalidAction();
        FundKitTypes.NavData memory nav = manager.navForFees();
        if (
            nav.epoch != expectedNavEpoch || nav.epoch <= action.announcedNavEpoch
                || nav.timestamp < action.effectiveAt
        ) revert InvalidAction();
        uint256 amount = action.amount;
        action.status = Status.Executed;
        action.executionReference = ref;
        uint256 beforeBalance = IActionAsset(asset).balanceOf(address(this));
        uint256 payerBefore = IActionAsset(asset).balanceOf(msg.sender);
        _call(asset, abi.encodeCall(IActionAsset.transferFrom, (msg.sender, address(this), amount)));
        uint256 fundedBalance = IActionAsset(asset).balanceOf(address(this));
        uint256 payerAfter = IActionAsset(asset).balanceOf(msg.sender);
        if (
            fundedBalance < beforeBalance || fundedBalance - beforeBalance != amount
                || payerAfter > payerBefore || payerBefore - payerAfter != amount
        ) revert TransferFailed();
        _call(asset, abi.encodeCall(IActionAsset.approve, (yieldAddress, 0)));
        _call(asset, abi.encodeCall(IActionAsset.approve, (yieldAddress, amount)));
        IActionYield(yieldAddress).notifyReward(amount, ref);
        _call(asset, abi.encodeCall(IActionAsset.approve, (yieldAddress, 0)));
        if (IActionAsset(asset).balanceOf(address(this)) != beforeBalance) revert TransferFailed();
        emit ActionExecuted(id, nav.epoch, ref);
    }

    function recordNotice(uint256 id, bytes32 ref) external onlyGovernance {
        Action storage action = actions[id];
        _requireDue(action, ref);
        if (uint8(action.kind) <= uint8(Kind.PrincipalDistribution)) revert InvalidAction();
        if (action.kind == Kind.MaturityNotice && manager.subscriptionsOpen()) revert InvalidAction();
        action.status = Status.Executed;
        action.executionReference = ref;
        emit ActionExecuted(id, INavOracle(manager.navOracle()).latest().epoch, ref);
    }

    function _requireDue(Action storage action, bytes32 ref) private view {
        if (action.status != Status.Announced || action.effectiveAt > block.timestamp || ref == bytes32(0)) {
            revert InvalidAction();
        }
    }

    function _call(address token, bytes memory data) private {
        (bool ok, bytes memory result) = token.call(data);
        if (!ok || (result.length != 0 && (result.length != 32 || !abi.decode(result, (bool))))) {
            revert TransferFailed();
        }
    }
}
