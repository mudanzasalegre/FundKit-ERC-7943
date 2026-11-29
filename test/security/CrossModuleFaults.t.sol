// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {InstitutionalBoundaryFixture} from "../institutional/InstitutionalBoundaries.t.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {CustodyVault} from "src/custody/CustodyVault.sol";
import {CustodyOracle} from "src/oracle/CustodyOracle.sol";
import {ComplianceModule} from "src/compliance/ComplianceModule.sol";
import {FreezeManager} from "src/control/FreezeManager.sol";

/// @dev Actual contracts, external treasury, exact mock asset and isolated dependency faults.
///      No public deployment. Each rejected operation must preserve the financial checkpoint.
contract CrossModuleFaultTest is InstitutionalBoundaryFixture {
    CustodyVault private vault;
    CustodyOracle private custody;
    ComplianceModule private compliance;
    FreezeManager private freeze;
    bytes32 private constant REF = keccak256("CROSS_MODULE_FAULT");
    uint256 private constant ELIGIBLE = uint256(1) << 24;
    uint256 private constant BLOCKED = uint256(2) << 24;
    error InjectedFault();

    function setUp() public override {
        super.setUp();
        compliance = new ComplianceModule(address(this), address(share));
        compliance.setIdentityPacked(ALICE, ELIGIBLE);
        compliance.setIdentityPacked(BOB, ELIGIBLE);
        compliance.setIdentityPacked(address(manager), ELIGIBLE);
        share.setComplianceModule(address(compliance));
        freeze = new FreezeManager(address(share), address(this));
        share.setFreezeModule(address(freeze));
        custody = new CustodyOracle(address(this), address(0), 60);
        manager.setCustodyOracle(address(custody));
        share.setCustodyOracle(address(custody));
        manager.setCustodyFreshness(true, 60);
        manager.setNavFreshness(60);
        _refreshCustody();
        vault = new CustodyVault(address(manager), address(this), CUSTODIAN);
        manager.setTreasury(address(vault));
        manager.setPaused(true);
        vault.authorizeManager(true);
        manager.setPaused(false);
        manager.setMode(1);
        vm.prank(BOB); share.approve(address(manager), type(uint256).max);
    }

    function _refreshCustody() private {
        custody.setCustody(FundKitTypes.CustodyData(1000e6, uint64(vm.getBlockTimestamp()), REF), REF);
    }

    function _request(uint256 assets, address receiver) private returns (uint256 id) {
        vm.prank(ALICE);
        id = manager.requestDeposit(assets, receiver, 0, 0);
    }

    function _checkpoint(uint256 id) private view returns (bytes32) {
        (FundKitTypes.Request memory q, FundKitTypes.RequestKind k) = queue.getRequest(id);
        return keccak256(abi.encode(
            q, k, queue.nextId(), manager.escrowAssets(id), manager.escrowShares(id),
            manager.totalEscrowAssets(), manager.totalEscrowShares(), manager.requestFeeBps(id),
            manager.depositPayer(id), manager.redeemReceiver(id), manager.flowNonce(),
            share.totalSupply(), share.supplyNonce(), share.lastSupplyChangeTimestamp(),
            share.balanceOf(ALICE), share.balanceOf(BOB), share.balanceOf(address(manager)),
            asset.totalSupply(), asset.balanceOf(ALICE), asset.balanceOf(BOB), asset.balanceOf(FEE),
            asset.balanceOf(address(manager)), asset.balanceOf(address(vault)), asset.balanceOf(address(this)),
            asset.allowance(address(vault), address(manager)), share.allowance(ALICE, address(manager)),
            manager.availableLiquidity(), freeze.getFrozenTokens(ALICE), freeze.getFrozenTokens(address(manager))
        ));
    }

    function _failedDeposit(uint256 id, uint256 minted, bytes4 reason) private {
        bytes32 beforeState = _checkpoint(id);
        if (reason == bytes4(0)) vm.expectRevert();
        else vm.expectRevert(reason);
        manager.processDeposit(id, minted, REF);
        assertEq(_checkpoint(id), beforeState, "deposit failure changed financial state");
    }

    function _seedShares() private {
        uint256 id = _request(100e6, ALICE);
        manager.processDeposit(id, 100e18, REF);
        assertEq(asset.balanceOf(address(vault)), 100e6);
    }

    function test_crossCustodyPauseRejectsSettlement() public {
        uint256 id = _request(10e6, BOB);
        custody.setPaused(true);
        _failedDeposit(id, 10e18, FundManager.FundManager_CustodyNotFresh.selector);
        custody.setPaused(false);
        manager.processDeposit(id, 10e18, REF);
        assertEq(share.balanceOf(BOB), 10e18);
    }

    function test_crossNavPauseRejectsSettlement() public {
        uint256 id = _request(10e6, BOB);
        nav.setPaused(true);
        _failedDeposit(id, 10e18, FundManager.FundManager_StaleNAV.selector);
        nav.setPaused(false);
        manager.processDeposit(id, 10e18, REF);
        assertEq(asset.balanceOf(address(vault)), 10e6);
    }

    function test_crossPayerRevokedAfterRequest() public {
        uint256 id = _request(10e6, BOB);
        compliance.setIdentityPacked(ALICE, BLOCKED);
        // BOB remains eligible: the mint hook cannot substitute for checking the payer.
        assertTrue(share.canReceive(BOB));
        _failedDeposit(id, 10e18, FundKitErrors.FundKit_NotAuthorized.selector);
        compliance.setIdentityPacked(ALICE, ELIGIBLE);
        manager.processDeposit(id, 10e18, REF);
        assertEq(share.balanceOf(BOB), 10e18);
    }

    function test_crossLateHoldingCapRevertsFeeAndQueue() public {
        manager.setFees(100, 0);
        uint256 id = _request(10e6, BOB);
        compliance.setPolicy(1 | 4 | 8);
        compliance.setAccountHoldingCap(BOB, 1e18);
        // onMint observes the updated share balance after queue processing, cash and fee moves.
        _failedDeposit(id, 9_900_000 * 1e12, FundKitErrors.FundKit_NotAuthorized.selector);
        compliance.setAccountHoldingCap(BOB, 0);
        manager.processDeposit(id, 9_900_000 * 1e12, REF);
        assertEq(asset.balanceOf(FEE), 100_000);
        assertEq(asset.balanceOf(address(vault)), 9_900_000);
    }

    function test_crossEscrowCannotBeFrozen() public {
        _seedShares();
        vm.prank(ALICE);
        uint256 id = manager.requestRedeem(20e18, BOB, 0, 0);
        bytes32 beforeState = _checkpoint(id);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        share.setFrozenTokens(address(manager), 1);
        assertEq(_checkpoint(id), beforeState);
        manager.processRedeem(id, 20e6, REF);
        assertEq(share.balanceOf(address(manager)), 0);
    }

    function test_crossVaultInsolvencyAndAllowanceRecovery() public {
        _seedShares();
        uint256 pending = _request(50e6, BOB);
        vm.prank(ALICE);
        uint256 red = manager.requestRedeem(75e18, BOB, 0, 0);
        _nav(2e18);
        bytes32 beforeState = _checkpoint(red);
        vm.expectRevert(abi.encodeWithSelector(FundManager.FundManager_InsufficientLiquidity.selector, 150e6, 100e6));
        manager.processRedeem(red, 150e6, REF);
        assertEq(_checkpoint(red), beforeState);
        asset.approve(address(vault), 50e6);
        vault.fundLiquidity(50e6, REF);
        manager.setPaused(true); vault.authorizeManager(false); manager.setPaused(false);
        beforeState = _checkpoint(red);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.processRedeem(red, 150e6, REF);
        assertEq(_checkpoint(red), beforeState, "burn and queue must roll back");
        manager.setPaused(true); vault.authorizeManager(true); manager.setPaused(false);
        manager.processRedeem(red, 150e6, REF);
        assertEq(share.totalSupply(), 25e18);
        assertEq(asset.balanceOf(address(vault)), 0);
        assertEq(manager.escrowAssets(pending), 50e6);
        assertEq(asset.balanceOf(address(manager)), 50e6);
    }

    function test_crossShareRefundPolicyAndOracleIndependentCashRefund() public {
        _seedShares();
        uint256 dep = _request(10e6, BOB);
        vm.prank(ALICE); uint256 red = manager.requestRedeem(20e18, BOB, 0, 0);
        vm.prank(ALICE); manager.cancelRedeem(red);
        vm.prank(ALICE); manager.cancelDeposit(dep);
        manager.setPaused(true); custody.setPaused(true); nav.setPaused(true);
        compliance.setIdentityPacked(ALICE, BLOCKED);
        bytes32 beforeState = _checkpoint(red);
        vm.prank(ALICE); vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.claimCanceledRedeem(red);
        assertEq(_checkpoint(red), beforeState);
        // Cash refund belongs to the payer and does not use NAV, custody, or share eligibility.
        uint256 cash = asset.balanceOf(ALICE);
        vm.prank(ALICE); manager.claimCanceledDeposit(dep);
        assertEq(asset.balanceOf(ALICE), cash + 10e6);
        compliance.setIdentityPacked(ALICE, ELIGIBLE);
        vm.prank(ALICE); manager.claimCanceledRedeem(red);
        assertEq(share.balanceOf(ALICE), 100e18);
        assertEq(share.balanceOf(BOB), 0);
        assertEq(manager.totalEscrowAssets(), 0);
        assertEq(manager.totalEscrowShares(), 0);
    }

    function _faultAndRecover(uint8 fault, uint256 amount) private {
        uint256 id = _request(amount, BOB);
        uint256 priorShares = share.balanceOf(BOB);
        uint256 priorVault = asset.balanceOf(address(vault));
        bytes4 reason;
        if (fault == 0) {
            vm.mockCallRevert(address(queue), abi.encodeCall(queue.processSingle, (id, amount, true)),
                abi.encodeWithSelector(InjectedFault.selector));
            reason = InjectedFault.selector;
        } else if (fault == 1) {
            vm.mockCallRevert(address(compliance), abi.encodeCall(compliance.onMint, (BOB, amount * 1e12)),
                abi.encodeWithSelector(InjectedFault.selector));
            reason = InjectedFault.selector;
        } else if (fault == 2) {
            asset.setTax(100);
            reason = FundManager.FundManager_InvalidParam.selector;
        } else {
            // Malformed ABI return: no success claim and no assumption about decoder error selector.
            vm.mockCall(address(custody), abi.encodeCall(custody.isFresh, (uint64(60))), hex"01");
        }
        _failedDeposit(id, amount * 1e12, reason);
        vm.clearMockedCalls();
        asset.setTax(0);
        manager.processDeposit(id, amount * 1e12, REF);
        assertEq(share.balanceOf(BOB), priorShares + amount * 1e12);
        assertEq(asset.balanceOf(address(vault)), priorVault + amount);
        assertEq(manager.escrowAssets(id), 0);
    }

    function test_crossFaultMatrixAllBranchesAndFreshnessBoundaries() public {
        for (uint8 i; i < 4; ++i) _faultAndRecover(i, 1e6);
        uint256 id = _request(10e6, BOB);
        vm.warp(vm.getBlockTimestamp() + 61);
        _failedDeposit(id, 10e18, FundManager.FundManager_CustodyNotFresh.selector);
        _refreshCustody();
        _failedDeposit(id, 10e18, FundManager.FundManager_StaleNAV.selector);
        _nav(1e18);
        manager.processDeposit(id, 10e18, REF);
        assertEq(manager.totalEscrowAssets(), 0);
    }

    function testFuzz_crossModuleDepositFaultRecovery(uint8 fault, uint64 seed) public {
        _faultAndRecover(fault % 4, bound(uint256(seed), 1e6, 100e6));
    }
}
