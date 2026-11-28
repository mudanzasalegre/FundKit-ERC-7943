// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundManager} from "../fund/FundManager.sol";
import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {Math512} from "../libraries/Math512.sol";

interface IFeeShare {
    function totalSupply() external view returns (uint256);
    function supplyNonce() external view returns (uint256);
    function lastSupplyChangeTimestamp() external view returns (uint64);
}

/// @notice Optional fees for explicitly closed, constant-supply accounting intervals.
/// @dev Management fees use interval-end gross AUM and elapsed time (ACT/365 convention).
///      This is not investor-level performance-fee equalization for continuously open funds.
contract FeeManager {
    FundManager public immutable manager;
    address public immutable governance;
    uint16 public immutable annualManagementBps;
    uint16 public immutable performanceBps;
    uint64 public lastCrystallized;
    uint32 public lastEpoch;
    uint256 public checkpointSupplyNonce;
    uint256 public highWaterNav;
    bool public initialized;

    error Unauthorized();
    error InvalidConfiguration();
    error SupplyChanged();
    error InvalidPeriod();
    event FeeCheckpoint(
        uint32 indexed epoch, uint256 supplyNonce, uint256 highWaterNav, bytes32 referenceHash
    );
    event FeesCrystallized(
        uint32 indexed epoch,
        uint256 managementFee,
        uint256 performanceFee,
        uint256 netNav,
        uint256 highWaterNav,
        bytes32 referenceHash
    );

    constructor(address manager_, address governance_, uint16 annualBps_, uint16 performanceBps_) {
        if (
            manager_.code.length == 0 || governance_ == address(0) || annualBps_ > 1_000
                || performanceBps_ > 5_000
        ) revert InvalidConfiguration();
        manager = FundManager(manager_);
        governance = governance_;
        annualManagementBps = annualBps_;
        performanceBps = performanceBps_;
    }

    modifier onlyGovernance() {
        if (msg.sender != governance) revert Unauthorized();
        _;
    }

    function initializeFees(bytes32 ref) external onlyGovernance {
        if (initialized) revert InvalidConfiguration();
        _checkpoint(ref);
        initialized = true;
    }

    /// @notice Starts a fresh interval after mint/burn activity, waiving uncrystallized prior fees.
    /// @dev Explicit governance evidence is required; fees cannot be backcharged across a supply change.
    function checkpointAfterFlows(bytes32 ref) external onlyGovernance {
        if (!initialized || IFeeShare(manager.shareToken()).supplyNonce() == checkpointSupplyNonce) {
            revert InvalidConfiguration();
        }
        _checkpoint(ref);
    }

    function _checkpoint(bytes32 ref) private {
        _requireClosedAndPaused();
        IFeeShare share = IFeeShare(manager.shareToken());
        if (share.totalSupply() == 0 || ref == bytes32(0)) revert InvalidConfiguration();
        FundKitTypes.NavData memory nav = manager.navForFees();
        if (
            nav.timestamp < share.lastSupplyChangeTimestamp()
                || (initialized && (nav.epoch <= lastEpoch || nav.timestamp < lastCrystallized))
        ) revert InvalidPeriod();
        if (nav.nav1e18 > highWaterNav) highWaterNav = nav.nav1e18;
        lastCrystallized = nav.timestamp;
        lastEpoch = nav.epoch;
        checkpointSupplyNonce = share.supplyNonce();
        emit FeeCheckpoint(nav.epoch, checkpointSupplyNonce, highWaterNav, ref);
    }

    function quote()
        public
        view
        returns (uint256 managementFee, uint256 performanceFee, uint256 netNav, uint32 epoch)
    {
        if (!initialized || !manager.subscriptionsClosed()) revert InvalidConfiguration();
        IFeeShare share = IFeeShare(manager.shareToken());
        if (share.supplyNonce() != checkpointSupplyNonce) revert SupplyChanged();
        FundKitTypes.NavData memory nav = manager.navForFees();
        if (nav.epoch <= lastEpoch || nav.timestamp <= lastCrystallized) revert InvalidPeriod();
        uint256 elapsed = nav.timestamp - lastCrystallized;
        if (elapsed > 366 days) revert InvalidPeriod();
        uint256 supply = share.totalSupply();
        uint256 aum = manager.assetsAtNav(supply, nav.nav1e18);
        if (supply == 0 || aum == 0) revert InvalidConfiguration();
        managementFee = Math512.mulDiv(aum, uint256(annualManagementBps) * elapsed, 365 days * 10_000);
        uint256 managementNav = _feeNavCeil(managementFee, supply);
        if (managementNav >= nav.nav1e18) revert InvalidConfiguration();
        uint256 navAfterManagement = nav.nav1e18 - managementNav;
        if (navAfterManagement > highWaterNav) {
            uint256 gainAssets = manager.assetsAtNav(supply, navAfterManagement - highWaterNav);
            performanceFee = Math512.mulDiv(gainAssets, performanceBps, 10_000);
        }
        uint256 fee = managementFee + performanceFee;
        if (fee >= aum) revert InvalidConfiguration();
        netNav = nav.nav1e18 - _feeNavCeil(fee, supply);
        epoch = nav.epoch;
    }

    function crystallize(bytes32 ref) external onlyGovernance {
        _requireClosedAndPaused();
        if (ref == bytes32(0)) revert InvalidConfiguration();
        (uint256 managementFee, uint256 performanceFee, uint256 netNav, uint32 epoch) = quote();
        FundKitTypes.NavData memory nav = manager.navForFees();
        lastCrystallized = nav.timestamp;
        lastEpoch = epoch;
        if (netNav > highWaterNav) highWaterNav = netNav;
        uint256 totalFee = managementFee + performanceFee;
        if (totalFee != 0) manager.payPeriodicFee(epoch, totalFee, ref);
        emit FeesCrystallized(epoch, managementFee, performanceFee, netNav, highWaterNav, ref);
    }

    function _feeNavCeil(uint256 fee, uint256 supply) private view returns (uint256 result) {
        uint256 scale = manager.conversionScale();
        result = Math512.mulDiv(fee, scale, supply);
        if (mulmod(fee, scale, supply) != 0) ++result;
    }

    function _requireClosedAndPaused() private view {
        if (
            !manager.paused() || !manager.subscriptionsClosed() || manager.feeManager() != address(this)
                || manager.totalEscrowAssets() != 0 || manager.totalEscrowShares() != 0
        ) revert InvalidConfiguration();
    }
}
