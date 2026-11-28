// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {AccountingAsset} from "../security/FundAccountingSecurity.t.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";

/// @notice Differential model uses bounded native arithmetic, not Math512 or manager previews.
/// @dev Each run operates both instant and queued paths with distinct payer and beneficiary,
///      independently calculated fees, live pending deposits and independently checked balances.
contract AccountingDifferentialTest is Test {
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant FEES = address(0xFEE);
    uint256 private constant SEED = 1e25;
    AccountingAsset private asset;
    CompliantFundShare private share;
    FundManager private manager;
    NavOracle private oracle;
    SettlementQueue private queue;

    function _deploy(uint8 d, uint256 price) private {
        vm.warp(1_000_000);
        asset = new AccountingAsset(d);
        CompliantFundShare.InitParams memory p;
        p.name = "Differential";
        p.symbol = "DIFF";
        p.decimals = 18;
        p.owner = address(this);
        p.compliance = address(new ComplianceAllowAll());
        share = new CompliantFundShare(p);
        oracle = new NavOracle(address(this), address(0));
        queue = new SettlementQueue(address(this), address(0));
        manager = new FundManager(address(this), address(asset), address(share), address(oracle),
            address(queue), address(0), address(0), FEES, 0);
        queue.setManager(address(manager));
        share.setFundManager(address(manager));
        share.setNavOracle(address(oracle));
        share.setSettlementQueue(address(queue));
        oracle.setNav(FundKitTypes.NavData(price, uint64(vm.getBlockTimestamp()), 1, 0), keccak256("NAV"));
        asset.mint(ALICE, SEED);
        asset.mint(BOB, SEED);
        vm.startPrank(ALICE);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
        vm.prank(BOB);
        asset.approve(address(manager), type(uint256).max);
    }

    function test_feeRecipientCannotBeClearedWhileOldFeeRequestIsReserved() public {
        _deploy(6, 1e18);
        manager.setFees(250, 250);
        vm.prank(ALICE);
        manager.deposit(100e6, ALICE, 0);
        manager.setMode(1);
        vm.prank(BOB);
        uint256 dep = manager.requestDeposit(100e6, ALICE, 0, 0);
        vm.prank(ALICE);
        uint256 red = manager.requestRedeem(50e18, ALICE, 0, 0);
        manager.setFees(0, 0);
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.setFeeRecipient(address(0));
        manager.processDeposit(dep, 97_500_000 * 1e12, keccak256("DEPOSIT"));
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        manager.setFeeRecipient(address(0));
        manager.processRedeem(red, 48_750_000, keccak256("REDEEM"));
        manager.setFeeRecipient(address(0));
        assertEq(manager.feeRecipient(), address(0));
        assertEq(manager.totalEscrowAssets(), 0);
        assertEq(manager.totalEscrowShares(), 0);
    }

    struct State {
        uint256 price;
        uint256 scale;
        uint256 initial;
        uint256 pending;
        uint256 feeIn;
        uint256 feeOut;
        uint256 feePending;
        uint256 minted;
        uint256 gross;
        uint256 paid;
        uint256 burn;
        uint256 subRate;
        uint256 redRate;
    }

    function testFuzz_exactAccountingAcrossModes(uint8 decimalsSeed, uint96 assetSeed,
        uint96 navSeed, uint16 feeSeed, uint16 redemptionSeed, bool settlePending) public {
        uint8 d = decimalsSeed % 2 == 0 ? 6 : 18;
        State memory m;
        m.price = bound(uint256(navSeed), 1e15, 1e23);
        m.scale = 10 ** (36 - uint256(d));
        m.initial = bound(uint256(assetSeed), 1e9, 1e20);
        m.pending = m.initial / 3;
        m.subRate = uint256(feeSeed) % 1001;
        m.redRate = uint256(redemptionSeed) % 1001;
        m.feeIn = m.initial * m.subRate / 10000;
        m.minted = (m.initial - m.feeIn) * m.scale / m.price;
        m.burn = m.minted / 2;
        m.gross = m.burn * m.price / m.scale;
        m.feeOut = m.gross * m.redRate / 10000;
        m.paid = m.gross - m.feeOut;
        m.feePending = m.pending * m.subRate / 10000;
        _deploy(d, m.price);
        manager.setFees(uint16(m.subRate), uint16(m.redRate));
        assertEq(manager.conversionScale(), m.scale);
        assertEq(manager.previewDeposit(m.initial), m.minted);
        vm.prank(ALICE);
        assertEq(manager.deposit(m.initial, ALICE, m.minted), m.minted);
        assertEq(asset.balanceOf(address(manager)), m.initial - m.feeIn);
        assertEq(asset.balanceOf(FEES), m.feeIn);
        assertEq(manager.previewRedeem(m.burn), m.paid);
        manager.setMode(1);
        vm.prank(BOB);
        uint256 dep = manager.requestDeposit(m.pending, ALICE, 0, 0);
        vm.prank(ALICE);
        uint256 red = manager.requestRedeem(m.burn, ALICE, m.paid, 0);
        assertEq(manager.totalEscrowAssets(), m.pending);
        assertEq(manager.totalEscrowShares(), m.burn);
        assertEq(manager.requestFeeBps(dep), m.subRate);
        assertEq(manager.requestFeeBps(red), m.redRate);
        assertEq(manager.availableLiquidity(), m.initial - m.feeIn);
        manager.setFees(0, 0);
        manager.processRedeem(red, m.paid, keccak256("REDEEM"));
        assertEq(manager.totalEscrowShares(), 0);
        assertEq(share.totalSupply(), m.minted - m.burn);
        assertEq(share.balanceOf(ALICE), m.minted - m.burn);
        assertEq(share.balanceOf(address(manager)), 0);
        assertEq(manager.availableLiquidity(), m.initial - m.feeIn - m.gross);
        assertEq(manager.totalEscrowAssets(), m.pending);
        assertEq(asset.balanceOf(ALICE), SEED - m.initial + m.paid);
        assertEq(asset.balanceOf(FEES), m.feeIn + m.feeOut);
        if (settlePending) {
            uint256 extra = (m.pending - m.feePending) * m.scale / m.price;
            manager.processDeposit(dep, extra, keccak256("DEPOSIT"));
            assertEq(share.totalSupply(), m.minted - m.burn + extra);
            assertEq(share.balanceOf(ALICE), share.totalSupply());
            assertEq(asset.balanceOf(BOB), SEED - m.pending);
            assertEq(asset.balanceOf(FEES), m.feeIn + m.feeOut + m.feePending);
            assertEq(asset.balanceOf(address(manager)), m.initial - m.feeIn - m.gross + m.pending - m.feePending);
            assertEq(manager.flowNonce(), 3);
        } else {
            vm.prank(BOB);
            manager.cancelDeposit(dep);
            vm.prank(BOB);
            manager.claimCanceledDeposit(dep);
            assertEq(asset.balanceOf(BOB), SEED);
            assertEq(asset.balanceOf(address(manager)), m.initial - m.feeIn - m.gross);
            vm.prank(BOB);
            vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
            manager.claimCanceledDeposit(dep);
            assertEq(manager.flowNonce(), 2);
        }
        assertEq(manager.totalEscrowAssets(), 0);
        assertEq(manager.escrowAssets(dep), 0);
        assertEq(asset.balanceOf(ALICE) + asset.balanceOf(BOB) + asset.balanceOf(FEES)
            + asset.balanceOf(address(manager)), 2 * SEED, "asset conservation");
    }
}
