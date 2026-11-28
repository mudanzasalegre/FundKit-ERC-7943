// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";

import {ComplianceAllowAll} from "test/mocks/ComplianceMocks.sol";
import {MockERC20} from "test/mocks/MockERC20.sol";

contract RequestProcessModeIntegrationTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant FEE = address(0xFEE);

    uint256 internal constant NAV_1E18 = 1e18;

    // Fees used by default in these integration tests.
    // (1% subscription, 0.5% redemption)
    uint16 internal constant SUB_FEE_BPS = 100;
    uint16 internal constant RED_FEE_BPS = 50;

    MockERC20 internal asset;
    ComplianceAllowAll internal compliance;
    CompliantFundShare internal share;

    NavOracle internal navOracle;
    SettlementQueue internal queue;
    FundManager internal fm;

    uint32 internal nextEpoch;

    function setUp() public {
        vm.label(ALICE, "ALICE");
        vm.label(BOB, "BOB");
        vm.label(FEE, "FEE");

        // Settlement asset (18 decimals)
        asset = new MockERC20("Settlement Asset", "USDCe18");

        // Allow-all compliance for audit-grade deterministic flows
        compliance = new ComplianceAllowAll();

        // NAV oracle (owner = this, signer unused here)
        navOracle = new NavOracle(address(this), address(0));
        nextEpoch = 1;
        _setNav(NAV_1E18);

        // Share token: fundManager is wired later once fm is deployed.
        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share";
        p.symbol = "FSH";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0); // owner bypass in tests
        p.fundManager = address(0); // temporary, will be updated to fm
        p.compliance = address(compliance);
        p.freeze = address(0);
        p.forced = address(0);
        p.navOracle = address(navOracle);
        p.custodyOracle = address(0);
        p.yieldModule = address(0);
        p.settlementQueue = address(0);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        share = new CompliantFundShare(p);

        // SettlementQueue (owner = this). Manager set after fm deployment.
        queue = new SettlementQueue(address(this), address(0));

        // FundManager in QUEUED mode (mode = 1).
        // treasury defaults to address(fm) when passing treasury_ = address(0).
        fm = new FundManager(
            address(this), // owner
            address(asset), // settlementAsset
            address(share), // shareToken
            address(navOracle), // navOracle
            address(queue), // settlementQueue
            address(0), // custodyOracle
            address(0), // treasury => defaults to address(this)=fm
            address(0), // feeRecipient set in tests
            1 // mode: QUEUED
        );

        vm.label(address(fm), "FundManager");
        vm.label(address(queue), "SettlementQueue");
        vm.label(address(navOracle), "NavOracle");
        vm.label(address(share), "CompliantFundShare");

        // Wire queue manager to fm; wire share fundManager to fm; set share modules for completeness.
        queue.setManager(address(fm));
        share.setFundManager(address(fm));
        share.setSettlementQueue(address(queue));
        share.setNavOracle(address(navOracle));

        // Set fees + feeRecipient (owner/operator path)
        fm.setFeeRecipient(FEE);
        fm.setFees(SUB_FEE_BPS, RED_FEE_BPS);

        // Fund users with settlement assets
        asset.mint(ALICE, 1_000_000 ether);
        asset.mint(BOB, 1_000_000 ether);

        // Approvals for queued flows
        vm.prank(ALICE);
        asset.approve(address(fm), type(uint256).max);
        vm.prank(BOB);
        asset.approve(address(fm), type(uint256).max);

        vm.prank(ALICE);
        share.approve(address(fm), type(uint256).max);
        vm.prank(BOB);
        share.approve(address(fm), type(uint256).max);

        // Sanity: treasury is fm itself in queued mode when treasury_ is zero.
        assertEq(fm.treasury(), address(fm));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // End-to-end Request/Process: Deposit
    // ─────────────────────────────────────────────────────────────────────────────

    function test_requestDeposit_then_processDeposit_mintsShares_updatesQueue_and_fees() public {
        uint256 assetsIn = 1000 ether;

        uint256 fee = _fee(assetsIn, SUB_FEE_BPS);
        uint256 expectedShares = assetsIn - fee; // NAV=1e18 => 1:1 shares for net assets

        // Request deposit (escrows assets into FundManager)
        vm.prank(ALICE);
        vm.expectEmit(true, true, true, true, address(fm));
        emit FundManager.DepositRequested(
            1, // requestId (queue starts at 1)
            ALICE, // payer
            ALICE, // receiver
            assetsIn,
            0, // minSharesOut
            0 // deadline
        );
        uint256 requestId = fm.requestDeposit(assetsIn, ALICE, 0, 0);

        // Escrow accounting
        assertEq(fm.escrowAssets(requestId), assetsIn, "escrow assets not recorded");
        assertEq(asset.balanceOf(address(fm)), assetsIn, "fm must hold escrowed assets");
        assertEq(asset.balanceOf(ALICE), 1_000_000 ether - assetsIn, "payer balance must decrease");

        // Queue state
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = queue.getRequest(requestId);
        assertEq(uint8(k), uint8(FundKitTypes.RequestKind.DEPOSIT), "kind mismatch");
        assertEq(r.account, ALICE, "receiver mismatch");
        assertEq(r.amount, assetsIn, "queued amount mismatch");
        assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.PENDING), "status must be PENDING");

        // Process deposit (owner/operator) – FundManager enforces deterministic pricing + slippage
        bytes32 ref = keccak256("DEP_REF");
        vm.expectEmit(true, true, false, true, address(fm));
        emit FundManager.DepositProcessed(requestId, ALICE, assetsIn, fee, expectedShares, ref, NAV_1E18);
        fm.processDeposit(requestId, expectedShares, ref);

        // Post: shares minted, escrow consumed, fee paid out (treasury==fm)
        assertEq(share.balanceOf(ALICE), expectedShares, "shares not minted");
        assertEq(share.totalSupply(), expectedShares, "supply mismatch");
        assertEq(fm.escrowAssets(requestId), 0, "escrow not cleared");

        // After paying fee, fm retains net assets (liability matches shares at NAV=1)
        assertEq(asset.balanceOf(FEE), fee, "fee not paid");
        assertEq(asset.balanceOf(address(fm)), assetsIn - fee, "fm must retain net assets");

        // Queue must be finalized by FundManager (processSingle(..., finalize=true))
        (r, k) = queue.getRequest(requestId);
        assertEq(uint8(k), uint8(FundKitTypes.RequestKind.DEPOSIT));
        assertEq(r.amount, 0, "queue amount must be 0");
        assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.PROCESSED), "queue must be PROCESSED");
    }

    function test_processDeposit_enforces_slippage_limit() public {
        // Disable fees to make the slippage bound crystal-clear.
        fm.setFees(0, 0);

        uint256 assetsIn = 1000 ether;
        uint256 expectedShares = assetsIn; // NAV=1e18, no fee

        // Request with a limit that cannot be met
        vm.prank(ALICE);
        uint256 requestId = fm.requestDeposit(assetsIn, ALICE, expectedShares + 1, 0);

        // Deterministic sharesOut must be passed, but it will fail the limit check.
        vm.expectRevert(FundManager.FundManager_Slippage.selector);
        fm.processDeposit(requestId, expectedShares, keccak256("SLIPPAGE"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // End-to-end Request/Process: Redeem
    // ─────────────────────────────────────────────────────────────────────────────

    function test_requestRedeem_then_processRedeem_burnsShares_paysAssets_updatesQueue_and_fees() public {
        uint256 assetsIn = 1000 ether;

        // 1) Deposit request + process to obtain shares
        uint256 subFee = _fee(assetsIn, SUB_FEE_BPS);
        uint256 sharesOut = assetsIn - subFee;

        vm.prank(ALICE);
        uint256 depId = fm.requestDeposit(assetsIn, ALICE, 0, 0);
        fm.processDeposit(depId, sharesOut, keccak256("DEP"));

        // 2) Redeem request (escrows shares into FundManager, queue stores owner as account)
        vm.prank(ALICE);
        vm.expectEmit(true, true, true, true, address(fm));
        emit FundManager.RedeemRequested(
            2, // requestId (next)
            ALICE, // owner
            ALICE, // receiver
            sharesOut,
            0, // minAssetsOut
            0 // deadline
        );
        uint256 redId = fm.requestRedeem(sharesOut, ALICE, 0, 0);

        // Shares escrowed
        assertEq(share.balanceOf(ALICE), 0, "shares should be escrowed to fm");
        assertEq(share.balanceOf(address(fm)), sharesOut, "fm must hold escrowed shares");
        assertEq(fm.escrowShares(redId), sharesOut, "escrow shares not recorded");

        // Queue state
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = queue.getRequest(redId);
        assertEq(uint8(k), uint8(FundKitTypes.RequestKind.REDEEM), "kind mismatch");
        assertEq(r.account, ALICE, "owner mismatch");
        assertEq(r.amount, sharesOut, "queued amount mismatch");
        assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.PENDING), "status must be PENDING");

        // 3) Process redeem (deterministic out based on NAV + redemption fee)
        uint256 grossAssets = sharesOut; // NAV=1 => 1:1
        uint256 redFee = _fee(grossAssets, RED_FEE_BPS);
        uint256 assetsOut = grossAssets - redFee;

        bytes32 ref = keccak256("RED_REF");
        vm.expectEmit(true, true, false, true, address(fm));
        emit FundManager.RedeemProcessed(
            redId,
            ALICE, // owner
            ALICE, // receiver
            sharesOut,
            redFee,
            assetsOut,
            ref,
            NAV_1E18
        );
        fm.processRedeem(redId, assetsOut, ref);

        // Shares burned, escrow cleared
        assertEq(share.totalSupply(), 0, "supply should be burned to 0");
        assertEq(share.balanceOf(address(fm)), 0, "fm should not hold shares post-burn");
        assertEq(fm.escrowShares(redId), 0, "escrow shares not cleared");

        // Assets paid to receiver; fee paid to feeRecipient; treasury (fm) drained by grossAssets
        // (fm held net assets from deposit; redeem transfers assetsOut + redFee == grossAssets)
        assertEq(asset.balanceOf(ALICE), 1_000_000 ether - assetsIn + assetsOut, "receiver assets mismatch");
        assertEq(asset.balanceOf(FEE), _fee(assetsIn, SUB_FEE_BPS) + redFee, "total fees mismatch");
        assertEq(asset.balanceOf(address(fm)), 0, "fm treasury should be drained after full redeem");

        // Queue finalized
        (r, k) = queue.getRequest(redId);
        assertEq(uint8(k), uint8(FundKitTypes.RequestKind.REDEEM));
        assertEq(r.amount, 0, "queue amount must be 0");
        assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.PROCESSED), "queue must be PROCESSED");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Authorization: only owner/operator can process
    // ─────────────────────────────────────────────────────────────────────────────

    function test_onlyOwnerOrOperator_can_processDeposit_and_processRedeem() public {
        uint256 assetsIn = 1000 ether;
        uint256 subFee = _fee(assetsIn, SUB_FEE_BPS);
        uint256 sharesOut = assetsIn - subFee;

        vm.prank(ALICE);
        uint256 depId = fm.requestDeposit(assetsIn, ALICE, 0, 0);

        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        fm.processDeposit(depId, sharesOut, keccak256("NO_AUTH_DEP"));

        // Process legitimately to mint shares, then request redeem
        fm.processDeposit(depId, sharesOut, keccak256("DEP_OK"));

        vm.prank(ALICE);
        uint256 redId = fm.requestRedeem(sharesOut, ALICE, 0, 0);

        uint256 grossAssets = sharesOut;
        uint256 redFee = _fee(grossAssets, RED_FEE_BPS);
        uint256 assetsOut = grossAssets - redFee;

        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        fm.processRedeem(redId, assetsOut, keccak256("NO_AUTH_RED"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Cancel / Expiry + Claims: audit-grade safety paths
    // ─────────────────────────────────────────────────────────────────────────────

    function test_cancelDeposit_byReceiver_then_claimRefund_byPayer() public {
        uint256 assetsIn = 500 ether;

        // ALICE pays, BOB is the receiver / request owner in the queue
        vm.prank(ALICE);
        uint256 id = fm.requestDeposit(assetsIn, BOB, 0, 0);

        // Receiver cancels (allowed before deadline)
        vm.prank(BOB);
        queue.cancel(id);

        // Payer claims refund from FundManager (payer tracked separately)
        uint256 aliceBefore = asset.balanceOf(ALICE);
        vm.prank(ALICE);
        fm.claimCanceledDeposit(id);

        assertEq(asset.balanceOf(ALICE), aliceBefore + assetsIn, "refund not received");
        assertEq(asset.balanceOf(address(fm)), 0, "fm escrow must be cleared");
        assertEq(fm.escrowAssets(id), 0, "escrow assets not cleared");
    }

    function test_expiredDeposit_claimRefund_without_explicit_cancel() public {
        uint256 assetsIn = 500 ether;

        uint64 deadline = uint64(vm.getBlockTimestamp() + 1);

        vm.prank(ALICE);
        uint256 id = fm.requestDeposit(assetsIn, ALICE, 0, deadline);

        // Let it expire; SettlementQueue.getRequest will surface EXPIRED status (effective expiry)
        vm.warp(vm.getBlockTimestamp() + 2);

        uint256 aliceBefore = asset.balanceOf(ALICE);
        vm.prank(ALICE);
        fm.claimCanceledDeposit(id);

        assertEq(asset.balanceOf(ALICE), aliceBefore + assetsIn, "refund not received");
        assertEq(asset.balanceOf(address(fm)), 0, "fm escrow must be cleared");
        assertEq(fm.escrowAssets(id), 0, "escrow assets not cleared");

        // View should report EXPIRED now
        (FundKitTypes.Request memory r,) = queue.getRequest(id);
        assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.EXPIRED), "queue view must report EXPIRED");
    }

    function test_cancelRedeem_then_claimSharesBack() public {
        uint256 assetsIn = 1000 ether;

        // Deposit -> process
        uint256 subFee = _fee(assetsIn, SUB_FEE_BPS);
        uint256 sharesOut = assetsIn - subFee;

        vm.prank(ALICE);
        uint256 depId = fm.requestDeposit(assetsIn, ALICE, 0, 0);
        fm.processDeposit(depId, sharesOut, keccak256("DEP"));

        // Request redeem (escrows shares)
        vm.prank(ALICE);
        uint256 redId = fm.requestRedeem(sharesOut, ALICE, 0, 0);

        // Owner cancels redeem request
        vm.prank(ALICE);
        queue.cancel(redId);

        // Claim back escrowed shares
        vm.prank(ALICE);
        fm.claimCanceledRedeem(redId);

        assertEq(fm.escrowShares(redId), 0, "escrow shares not cleared");
        assertEq(share.balanceOf(ALICE), sharesOut, "shares not returned");
        assertEq(share.balanceOf(address(fm)), 0, "fm should not hold shares after claim");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // SettlementQueue.batchProcess: module semantics (standalone)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_settlementQueue_batchProcess_standalone_semantics() public {
        // Deploy a standalone queue where THIS test contract is the manager,
        // so we can test batchProcess semantics without interfering with FundManager flows.
        SettlementQueue q2 = new SettlementQueue(address(this), address(this));

        // Create two requests
        uint256 id1 = q2.requestDeposit(ALICE, 100 ether, 0, 0);
        uint256 id2 = q2.requestRedeem(ALICE, 200 ether, 0, 0);

        // Partial fill id1 (40/100), finalize=false
        {
            uint256[] memory ids = new uint256[](1);
            uint256[] memory fills = new uint256[](1);
            bool[] memory fin = new bool[](1);

            ids[0] = id1;
            fills[0] = 40 ether;
            fin[0] = false;

            q2.batchProcess(ids, fills, fin);

            (FundKitTypes.Request memory r,) = q2.getRequest(id1);
            assertEq(uint8(r.status), uint8(FundKitTypes.RequestStatus.PARTIAL), "must be PARTIAL");
            assertEq(r.amount, 60 ether, "remaining must be decremented");
        }

        // Finalize remaining id1 (60/60) and id2 fully in one batch
        {
            uint256[] memory ids = new uint256[](2);
            uint256[] memory fills = new uint256[](2);
            bool[] memory fin = new bool[](2);

            ids[0] = id1;
            fills[0] = 60 ether;
            fin[0] = true;

            ids[1] = id2;
            fills[1] = 200 ether;
            fin[1] = true;

            q2.batchProcess(ids, fills, fin);

            (FundKitTypes.Request memory r1,) = q2.getRequest(id1);
            (FundKitTypes.Request memory r2,) = q2.getRequest(id2);

            assertEq(uint8(r1.status), uint8(FundKitTypes.RequestStatus.PROCESSED), "id1 must be PROCESSED");
            assertEq(r1.amount, 0, "id1 amount must be 0");

            assertEq(uint8(r2.status), uint8(FundKitTypes.RequestStatus.PROCESSED), "id2 must be PROCESSED");
            assertEq(r2.amount, 0, "id2 amount must be 0");
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _setNav(uint256 nav1e18) internal {
        FundKitTypes.NavData memory nav = FundKitTypes.NavData({
            nav1e18: nav1e18, timestamp: uint64(vm.getBlockTimestamp()), epoch: nextEpoch++, validUntil: 0
        });

        navOracle.setNav(nav, keccak256("NAV"));
    }

    function _fee(uint256 amount, uint16 bps) internal pure returns (uint256) {
        if (bps == 0 || amount == 0) return 0;
        return (amount * uint256(bps)) / 10_000;
    }
}
