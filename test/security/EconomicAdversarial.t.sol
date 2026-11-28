// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {AccountingAsset} from "./FundAccountingSecurity.t.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";

/// @notice Multi-actor economic regression scenarios. No real asset or public transaction.
contract EconomicAdversarialTest is Test {
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant FEES = address(0xFEE);
    bytes32 private constant REF = keccak256("ECONOMIC_TEST");
    AccountingAsset private asset;
    CompliantFundShare private share;
    FundManager private manager;
    SettlementQueue private queue;
    NavOracle private nav;

    function setUp() public {
        vm.warp(1_000_000);
        asset = new AccountingAsset(6);
        CompliantFundShare.InitParams memory p;
        p.name = "Economic"; p.symbol = "ECON"; p.decimals = 18;
        p.owner = address(this); p.compliance = address(new ComplianceAllowAll());
        share = new CompliantFundShare(p);
        nav = new NavOracle(address(this), address(0));
        queue = new SettlementQueue(address(this), address(0));
        manager = new FundManager(address(this), address(asset), address(share), address(nav),
            address(queue), address(0), address(0), FEES, 0);
        queue.setManager(address(manager));
        share.setFundManager(address(manager));
        share.setNavOracle(address(nav));
        share.setSettlementQueue(address(queue));
        _price(1e18);
        asset.mint(ALICE, 1e15);
        asset.mint(BOB, 1e15);
        vm.startPrank(ALICE);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(BOB);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
    }

    function _price(uint256 price) private {
        nav.setNav(FundKitTypes.NavData(price, uint64(vm.getBlockTimestamp()), nav.latest().epoch+1, 0), REF);
    }
    function _deposit(uint256 assets) private returns (uint256) {
        vm.prank(ALICE);
        return manager.deposit(assets, ALICE, 0);
    }
    function _status(uint256 id) private view returns (FundKitTypes.RequestStatus) {
        (FundKitTypes.Request memory q,) = queue.getRequest(id);
        return q.status;
    }
    function _conservation() private view {
        assertEq(asset.balanceOf(ALICE)+asset.balanceOf(BOB)+asset.balanceOf(FEES)
            +asset.balanceOf(address(manager)),2e15);
        assertEq(share.balanceOf(ALICE)+share.balanceOf(BOB)+share.balanceOf(address(manager)),share.totalSupply());
        assertEq(share.balanceOf(address(manager)),manager.totalEscrowShares());
    }

    function test_economicPendingCashCannotFundRedemption() public {
        _deposit(100e6);
        manager.setMode(1);
        vm.prank(BOB);
        uint256 dep = manager.requestDeposit(100e6, BOB, 0, 0);
        vm.prank(ALICE);
        uint256 red = manager.requestRedeem(100e18, ALICE, 0, 0);
        _price(2e18);
        assertEq(asset.balanceOf(address(manager)),200e6);
        assertEq(manager.availableLiquidity(),100e6);
        vm.expectRevert(abi.encodeWithSelector(FundManager.FundManager_InsufficientLiquidity.selector,200e6,100e6));
        manager.processRedeem(red,200e6,REF);
        assertEq(uint8(_status(red)),uint8(FundKitTypes.RequestStatus.PENDING));
        assertEq(manager.totalEscrowAssets(),100e6);
        assertEq(manager.totalEscrowShares(),100e18);
        manager.setPaused(true);
        vm.prank(BOB); manager.cancelDeposit(dep);
        vm.prank(BOB); manager.claimCanceledDeposit(dep);
        vm.prank(BOB); asset.transfer(address(manager),100e6);
        manager.setPaused(false);
        manager.processRedeem(red,200e6,REF);
        assertEq(share.totalSupply(),0);
        assertEq(manager.availableLiquidity(),0);
        _conservation();
    }

    function test_economicLockedFeesAndRollback() public {
        _deposit(100e6);
        manager.setMode(1);
        manager.setFees(250,500);
        vm.prank(BOB); uint256 dep = manager.requestDeposit(40e6,BOB,0,0);
        vm.prank(ALICE); uint256 red = manager.requestRedeem(20e18,ALICE,0,0);
        manager.setFees(0,0);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.processDeposit(dep,40e18,REF);
        assertEq(manager.totalEscrowAssets(),40e6);
        manager.processDeposit(dep,39e18,REF);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.processRedeem(red,20e6,REF);
        assertEq(manager.totalEscrowShares(),20e18);
        manager.processRedeem(red,19e6,REF);
        assertEq(asset.balanceOf(FEES),2e6);
        assertEq(asset.balanceOf(address(manager)),119e6);
        assertEq(share.totalSupply(),119e18);
        assertEq(share.balanceOf(ALICE),80e18);
        assertEq(share.balanceOf(BOB),39e18);
        _conservation();
    }

    function test_economicSlippageAtomicAcrossNavShock() public {
        manager.setMode(1);
        vm.prank(BOB); uint256 dep = manager.requestDeposit(10e6,BOB,10e18,0);
        _price(2e18);
        vm.expectRevert(FundManager.FundManager_Slippage.selector);
        manager.processDeposit(dep,5e18,REF);
        assertEq(manager.escrowAssets(dep),10e6);
        assertEq(uint8(_status(dep)),uint8(FundKitTypes.RequestStatus.PENDING));
        assertEq(share.totalSupply(),0);
        manager.setPaused(true);
        vm.prank(BOB); manager.cancelDeposit(dep);
        vm.prank(BOB); manager.claimCanceledDeposit(dep);
        assertEq(asset.balanceOf(BOB),1e15);
        _conservation();
    }

    function test_economicSettlementFailureRollsBackQueueAndReserve() public {
        manager.setMode(1);
        manager.setFees(250,0);
        vm.prank(BOB); uint256 dep = manager.requestDeposit(100e6,BOB,0,0);
        asset.setTax(100);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.processDeposit(dep,97_500_000*1e12,REF);
        assertEq(asset.balanceOf(address(manager)),100e6);
        assertEq(asset.balanceOf(FEES),0);
        assertEq(manager.escrowAssets(dep),100e6);
        assertEq(manager.totalEscrowAssets(),100e6);
        assertEq(manager.flowNonce(),0);
        assertEq(uint8(_status(dep)),uint8(FundKitTypes.RequestStatus.PENDING));
        assertEq(share.totalSupply(),0);
        asset.setTax(0);
        manager.processDeposit(dep,97_500_000*1e12,REF);
        assertEq(asset.balanceOf(FEES),2_500_000);
        _conservation();
    }

    function test_economicExpiryRefundCannotBeReplayed() public {
        manager.setMode(1);
        uint64 deadline = uint64(vm.getBlockTimestamp()+30);
        vm.prank(BOB); uint256 dep = manager.requestDeposit(10e6,ALICE,0,deadline);
        vm.warp(deadline);
        assertEq(uint8(_status(dep)),uint8(FundKitTypes.RequestStatus.PENDING));
        vm.warp(deadline+1);
        assertEq(uint8(_status(dep)),uint8(FundKitTypes.RequestStatus.EXPIRED));
        manager.setPaused(true);
        vm.prank(BOB); manager.claimCanceledDeposit(dep);
        vm.prank(BOB); vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.claimCanceledDeposit(dep);
        assertEq(asset.balanceOf(BOB),1e15);
        assertEq(manager.totalEscrowAssets(),0);
        _conservation();
    }

    function test_economicRoundingFeesArePerTransaction() public {
        manager.setFees(1,0);
        _deposit(9_999);
        _deposit(9_999);
        assertEq(asset.balanceOf(FEES),0);
        assertEq(share.balanceOf(ALICE),19_998*1e12);
        _deposit(19_998);
        assertEq(asset.balanceOf(FEES),1);
        assertEq(share.balanceOf(ALICE),39_995*1e12);
        _conservation();
    }

    function testFuzz_economicRoundTripWithFeesAndSplits(uint96 raw,uint96 priceSeed,uint16 subSeed,uint16 redSeed) public {
        uint256 assets = bound(uint256(raw),100e6,1e12);
        uint256 price = bound(uint256(priceSeed),1e17,1e20);
        uint16 sub = uint16(bound(uint256(subSeed),0,1000));
        uint16 red = uint16(bound(uint256(redSeed),0,1000));
        _price(price); manager.setFees(sub,red);
        uint256 feeIn = assets*sub/10000;
        uint256 minted = (assets-feeIn)*1e30/price;
        assertEq(_deposit(assets),minted);
        uint256 a = minted/2;
        uint256 b = minted-a;
        uint256 grossA = a*price/1e30;
        uint256 grossB = b*price/1e30;
        uint256 feeA = grossA*red/10000;
        uint256 feeB = grossB*red/10000;
        vm.prank(ALICE); assertEq(manager.redeem(a,ALICE,ALICE,grossA-feeA),grossA-feeA);
        vm.prank(ALICE); assertEq(manager.redeem(b,ALICE,ALICE,grossB-feeB),grossB-feeB);
        assertLe(grossA+grossB,assets-feeIn);
        assertEq(asset.balanceOf(FEES),feeIn+feeA+feeB);
        assertEq(asset.balanceOf(address(manager)),assets-feeIn-grossA-grossB);
        assertEq(share.totalSupply(),0);
        _conservation();
    }
}
