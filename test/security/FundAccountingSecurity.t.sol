// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockComplianceDenyOne} from "../mocks/MockComplianceDenyOne.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";

/// @dev Deliberately configurable adversarial settlement token, used only by tests.
contract AccountingAsset {
    uint8 public immutable decimals;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint16 public taxBps;
    address public callback;
    bytes public callbackData;
    bool public reentrySucceeded;

    function setCallback(address target, bytes calldata data) external {
        callback = target;
        callbackData = data;
    }

    constructor(uint8 d) {
        decimals = d;
    }

    function setTax(uint16 bps) external {
        taxBps = bps;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function burn(address from, uint256 amount) external {
        balanceOf[from] -= amount;
        totalSupply -= amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal {
        uint256 tax = amount * taxBps / 10_000;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - tax;
        totalSupply -= tax;
        if (callback != address(0)) (reentrySucceeded,) = callback.call(callbackData);
    }
}

contract FundAccountingSecurityTest is Test {
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    address constant FEES = address(0xFEE);
    address constant OPERATOR = address(0x0F0);
    AccountingAsset asset;
    CompliantFundShare share;
    NavOracle nav;
    FundManager manager;
    SettlementQueue queue;

    function setUp() public {
        vm.warp(1_000_000);
        _deploy(6);
    }

    function _deploy(uint8 d) internal {
        asset = new AccountingAsset(d);
        CompliantFundShare.InitParams memory p;
        p.name = "FundKit Security";
        p.symbol = "FKSEC";
        p.decimals = 18;
        p.owner = address(this);
        p.fundManager = address(0);
        p.compliance = address(new ComplianceAllowAll());
        share = new CompliantFundShare(p);
        nav = new NavOracle(address(this), address(0));
        queue = new SettlementQueue(address(this), address(0));
        manager = new FundManager(
            address(this),
            address(asset),
            address(share),
            address(nav),
            address(queue),
            address(0),
            address(0),
            FEES,
            0
        );
        queue.setManager(address(manager));
        share.setFundManager(address(manager));
        share.setNavOracle(address(nav));
        share.setSettlementQueue(address(queue));
        _nav(1e18);
        asset.mint(ALICE, 1e24);
        asset.mint(BOB, 1e24);
        vm.startPrank(ALICE);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(BOB);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
    }

    function _nav(uint256 price) internal {
        FundKitTypes.NavData memory n =
            FundKitTypes.NavData(price, uint64(vm.getBlockTimestamp()), nav.latest().epoch + 1, 0);
        nav.setNav(n, keccak256("NAV"));
    }

    function _deposit(uint256 amount) internal returns (uint256) {
        vm.prank(ALICE);
        return manager.deposit(amount, ALICE, 0);
    }

    function test_subscriptionsCannotMintUntrackedSharesToEscrowOrToken() public {
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidAddress.selector);
        manager.deposit(10e6, address(manager), 0);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidAddress.selector);
        manager.deposit(10e6, address(share), 0);
        manager.setMode(1);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidAddress.selector);
        manager.requestDeposit(10e6, address(manager), 0, 0);
        assertEq(manager.totalEscrowAssets(), 0);
        assertEq(share.balanceOf(address(manager)), 0);
    }

    function test_sixDecimalAssetAtTwoUnitNavRoundTrip() public {
        _nav(2e18);
        assertEq(manager.conversionScale(), 1e30);
        assertEq(manager.previewDeposit(100e6), 50e18);
        uint256 shares = _deposit(100e6);
        assertEq(shares, 50e18);
        assertEq(manager.previewRedeem(shares), 100e6);
        vm.prank(ALICE);
        assertEq(manager.redeem(shares, ALICE, ALICE, 100e6), 100e6);
        assertEq(share.totalSupply(), 0);
        assertEq(manager.flowNonce(), 2);
    }

    function testFuzz_roundTripNeverCreatesSettlementAssets(uint96 rawAssets, uint96 rawNav) public {
        uint256 assets = bound(uint256(rawAssets), 1e6, 1e20);
        uint256 price = bound(uint256(rawNav), 1e15, 1e24);
        _nav(price);
        uint256 minted = _deposit(assets);
        uint256 expected = manager.assetsAtNav(minted, price);
        assertLe(expected, assets);
        vm.prank(ALICE);
        uint256 received = manager.redeem(minted, ALICE, ALICE, expected);
        assertEq(received, expected);
        assertLe(assets - received, 1); // 18-decimal shares settle to 6-decimal assets in these bounded cases.
    }

    function test_thirdPartyAllowanceCannotRedirectRedemption() public {
        uint256 shares = _deposit(100e6);
        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.redeem(shares, BOB, ALICE, 0);
        assertEq(share.balanceOf(ALICE), shares);
        assertEq(asset.balanceOf(address(manager)), 100e6);
    }

    function test_thirdPartyPermitCannotRedirectRedemption() public {
        uint256 shares = _deposit(100e6);
        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.redeemWithPermit(
            shares, BOB, ALICE, 0, vm.getBlockTimestamp() + 1 days, 27, bytes32(0), bytes32(0)
        );
    }

    function test_ownerSignedPermitRedeemWorksAndNonceCannotReplay() public {
        uint256 key = 0xACE;
        address holder = vm.addr(key);
        asset.mint(holder, 10e6);
        vm.startPrank(holder);
        asset.approve(address(manager), 10e6);
        manager.deposit(10e6, holder, 0);
        vm.stopPrank();
        uint256 deadline = vm.getBlockTimestamp() + 1 days;
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
                ),
                holder,
                address(manager),
                10e18,
                uint256(0),
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", share.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        vm.prank(holder);
        assertEq(manager.redeemWithPermit(10e18, BOB, holder, 10e6, deadline, v, r, s), 10e6);
        assertEq(share.nonces(holder), 1);
        vm.expectRevert();
        share.permit(holder, address(manager), 10e18, deadline, v, r, s);
    }

    function test_zeroShareDepositRejectedWithoutLosingAssets() public {
        _nav(1e40);
        uint256 before = asset.balanceOf(ALICE);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.deposit(1, ALICE, 0);
        assertEq(asset.balanceOf(ALICE), before);
        assertEq(share.totalSupply(), 0);
    }

    function test_zeroAssetRedemptionRejectedWithoutBurningShares() public {
        _deposit(1);
        uint256 before = share.balanceOf(ALICE);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.redeem(1, ALICE, ALICE, 0);
        assertEq(share.balanceOf(ALICE), before);
    }

    function test_settlementCallbackCannotReenterManager() public {
        asset.setCallback(address(manager), abi.encodeCall(manager.deposit, (0, ALICE, 0)));
        _deposit(10e6);
        assertFalse(asset.reentrySucceeded());
        assertEq(share.totalSupply(), 10e18);
    }

    function test_feeOnTransferDepositRejectedAtomically() public {
        asset.setTax(100);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.deposit(100e6, ALICE, 0);
        assertEq(asset.balanceOf(address(manager)), 0);
        assertEq(share.totalSupply(), 0);
    }

    function test_feeOnTransferPayoutRejectedAtomically() public {
        uint256 shares = _deposit(100e6);
        asset.setTax(100);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.redeem(shares, ALICE, ALICE, 0);
        assertEq(share.balanceOf(ALICE), shares);
        assertEq(asset.balanceOf(address(manager)), 100e6);
    }

    function test_pendingDepositsCannotFinanceAnotherInvestorRedemption() public {
        uint256 shares = _deposit(100e6);
        manager.setMode(1);
        vm.prank(BOB);
        uint256 depositId = manager.requestDeposit(100e6, BOB, 0, 0);
        vm.prank(ALICE);
        uint256 redeemId = manager.requestRedeem(shares, ALICE, 0, 0);
        _nav(2e18);
        assertEq(manager.availableLiquidity(), 100e6);
        vm.expectRevert(
            abi.encodeWithSelector(FundManager.FundManager_InsufficientLiquidity.selector, 200e6, 100e6)
        );
        manager.processRedeem(redeemId, 200e6, keccak256("PROCESS"));
        assertEq(manager.totalEscrowAssets(), 100e6);
        assertEq(manager.totalEscrowShares(), shares);
        vm.startPrank(BOB);
        manager.cancelDeposit(depositId);
        manager.claimCanceledDeposit(depositId);
        vm.stopPrank();
        assertEq(asset.balanceOf(address(manager)), 100e6);
    }

    function test_payerCanCancelGiftSubscriptionAndRefundWhilePaused() public {
        manager.setMode(1);
        uint256 before = asset.balanceOf(ALICE);
        vm.prank(ALICE);
        uint256 id = manager.requestDeposit(50e6, BOB, 0, 0);
        manager.setPaused(true);
        vm.startPrank(ALICE);
        manager.cancelDeposit(id);
        manager.claimCanceledDeposit(id);
        vm.stopPrank();
        assertEq(asset.balanceOf(ALICE), before);
        assertEq(manager.totalEscrowAssets(), 0);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.claimCanceledDeposit(id);
    }

    function test_modeChangeWithEscrowRejectedThenAllowedAfterRefund() public {
        manager.setMode(1);
        vm.prank(ALICE);
        uint256 id = manager.requestDeposit(10e6, ALICE, 0, 0);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.setMode(0);
        vm.startPrank(ALICE);
        manager.cancelDeposit(id);
        manager.claimCanceledDeposit(id);
        vm.stopPrank();
        manager.setMode(0);
        assertEq(manager.mode(), 0);
    }

    function test_requestFeesCannotBeChangedRetroactively() public {
        manager.setFees(100, 200);
        manager.setMode(1);
        vm.prank(ALICE);
        uint256 id = manager.requestDeposit(100e6, ALICE, 99e18, 0);
        manager.setFees(9000, 9000);
        manager.processDeposit(id, 99e18, keccak256("PROCESS"));
        assertEq(share.balanceOf(ALICE), 99e18);
        assertEq(asset.balanceOf(FEES), 1e6);
        assertEq(manager.requestFeeBps(id), 100);
    }

    function test_queueCannotBeSwappedOrManagerReassigned() public {
        SettlementQueue other = new SettlementQueue(address(this), address(manager));
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.setSettlementQueue(address(other));
        vm.expectRevert(SettlementQueue.SettlementQueue_InvalidParam.selector);
        queue.setManager(BOB);
    }

    function test_queueCannotDiscardUnfilledBalance() public {
        SettlementQueue standalone = new SettlementQueue(address(this), address(this));
        uint256 id = standalone.requestDeposit(ALICE, 100, 0, 0);
        vm.expectRevert(SettlementQueue.SettlementQueue_InvalidParam.selector);
        standalone.processSingle(id, 40, true);
        vm.expectRevert(SettlementQueue.SettlementQueue_InvalidParam.selector);
        standalone.processSingle(id, 0, false);
        (FundKitTypes.Request memory request,) = standalone.getRequest(id);
        assertEq(request.amount, 100);
    }

    function test_corePausesPropagateToManager() public {
        share.pauseFundOps(true);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_Paused.selector);
        manager.deposit(10e6, ALICE, 0);
        share.pauseFundOps(false);
        share.pauseOracle(true);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        manager.previewDeposit(10e6);
    }

    function test_navOraclePauseBlocksConsumption() public {
        nav.setPaused(true);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        manager.deposit(10e6, ALICE, 0);
    }

    function test_staleNavBlocksBothPreviewsAndExecution() public {
        manager.setNavFreshness(60);
        vm.warp(vm.getBlockTimestamp() + 61);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        manager.previewDeposit(1e6);
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        manager.deposit(1e6, ALICE, 0);
    }

    function test_closedSubscriptionsDoNotPreventRedemption() public {
        uint256 shares = _deposit(10e6);
        manager.setSubscriptionPolicy(true, 0);
        assertFalse(manager.subscriptionsOpen());
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.deposit(10e6, ALICE, 0);
        vm.prank(ALICE);
        assertEq(manager.redeem(shares, ALICE, ALICE, 0), 10e6);
    }

    function test_maturityStopsNewRequestsButAcceptedRequestsCanSettle() public {
        manager.setMode(1);
        manager.setSubscriptionPolicy(false, uint64(vm.getBlockTimestamp() + 10));
        vm.prank(ALICE);
        uint256 id = manager.requestDeposit(10e6, ALICE, 0, 0);
        vm.warp(vm.getBlockTimestamp() + 10);
        vm.prank(BOB);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.requestDeposit(10e6, BOB, 0, 0);
        manager.processDeposit(id, 10e18, keccak256("PROCESS"));
        assertEq(share.balanceOf(ALICE), 10e18);
    }

    function test_assetAndShareEscrowCanNeverBeSwept() public {
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.sweepERC20(address(asset), BOB, 0);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.sweepERC20(address(share), BOB, 0);
    }

    function test_blockedCashBeneficiaryCannotBypassCompliance() public {
        uint256 shares = _deposit(10e6);
        share.setComplianceModule(address(new MockComplianceDenyOne(BOB)));
        vm.prank(ALICE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.redeem(shares, BOB, ALICE, 0);
    }

    function test_treasuryPointerCannotStrandExistingFunds() public {
        _deposit(10e6);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.setTreasury(BOB);
        manager.setPaused(true);
        uint256 old = asset.balanceOf(BOB);
        manager.migrateInternalTreasury(BOB, keccak256("CUSTODY MIGRATION"));
        assertEq(manager.treasury(), BOB);
        assertEq(asset.balanceOf(BOB), old + 10e6);
        assertEq(asset.balanceOf(address(manager)), 0);
    }

    function test_externalTreasuryPaysFeesAndRedemptionExactly() public {
        manager.setTreasury(OPERATOR);
        vm.prank(OPERATOR);
        asset.approve(address(manager), type(uint256).max);
        manager.setFees(100, 100);
        uint256 shares = _deposit(100e6);
        assertEq(asset.balanceOf(OPERATOR), 99e6);
        assertEq(asset.balanceOf(FEES), 1e6);
        vm.prank(ALICE);
        assertEq(manager.redeem(shares, ALICE, ALICE, 0), 98_010_000);
        assertEq(asset.balanceOf(FEES), 1_990_000);
        assertEq(asset.balanceOf(OPERATOR), 0);
    }

    function test_periodicFeePaymentRequiresNewNavBeforeFurtherTrading() public {
        _deposit(100e6);
        manager.setPaused(true);
        manager.setFeeManager(address(this));
        uint32 epoch = nav.latest().epoch;
        manager.payPeriodicFee(epoch, 1e6, keccak256("FEES"));
        assertEq(asset.balanceOf(FEES), 1e6);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        manager.previewRedeem(1e18);
        _nav(99e16);
        manager.setPaused(false);
        vm.prank(ALICE);
        assertEq(manager.redeem(100e18, ALICE, ALICE, 0), 99e6);
    }

    function test_periodicFeeCannotSpendPendingEscrow() public {
        manager.setMode(1);
        vm.prank(ALICE);
        manager.requestDeposit(100e6, ALICE, 0, 0);
        manager.setPaused(true);
        manager.setFeeManager(address(this));
        uint32 epoch = nav.latest().epoch;
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.payPeriodicFee(epoch, 1e6, keccak256("FEES"));
    }

    function test_operatorCannotChangeEconomicsOrReopenEmergencyPause() public {
        manager.setOperator(OPERATOR, true);
        vm.startPrank(OPERATOR);
        manager.setPaused(true);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.setPaused(false);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.setFees(100, 100);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.setTreasury(OPERATOR);
        vm.stopPrank();
    }

    function test_yieldFundCannotEnterQueuedMode() public {
        YieldAccumulator rewards = new YieldAccumulator(address(share), address(this), address(asset));
        share.setYieldModule(address(rewards));
        vm.expectRevert(FundManager.FundManager_InvalidMode.selector);
        manager.setMode(1);
    }

    function test_closeoutRecoveryRequiresZeroSupplyAndEscrow() public {
        uint256 minted = _deposit(10e6);
        manager.setPaused(true);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.withdrawResidualAssets(BOB, 1e6, keccak256("CLOSE"));
        manager.setPaused(false);
        vm.prank(ALICE);
        manager.redeem(minted, ALICE, ALICE, 0);
        asset.mint(address(manager), 1e6);
        manager.setPaused(true);
        uint256 before = asset.balanceOf(BOB);
        manager.withdrawResidualAssets(BOB, 1e6, keccak256("CLOSE"));
        assertEq(asset.balanceOf(BOB), before + 1e6);
    }
}
