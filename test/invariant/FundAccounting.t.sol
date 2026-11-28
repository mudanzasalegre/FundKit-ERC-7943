// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
Audit-grade invariant suite: FundAccounting

Goal:
- Catch any accounting drift between:
  (a) share totalSupply vs. balances (including escrowed shares held by FundManager)
  (b) escrow mappings vs. queue requests lifecycle
  (c) collateralization: treasury assets must cover (shares liability at NAV) + escrowed pending deposits

Scope:
- Covers both modes:
  - Instant: deposit/redeem
  - Queued: requestDeposit/requestRedeem + process + cancel/expiry + claimCanceled*

Assumptions:
- NAV oracle is controlled in this suite and kept at 1e18 (can be extended later).
- settlementAsset has 18 decimals (MockERC20 per project).
- treasury = address(fm) (FundManager default when constructor treasury_ = address(0)).
*/

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";

import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract FundAccountingInvariantTest is StdInvariant, Test {
    // System under test
    FundManager internal fm;
    CompliantFundShare internal share;
    MockERC20 internal asset;
    SettlementQueue internal queue;
    NavOracle internal navOracle;

    // Handler (fuzz target)
    FundAccountingHandler internal handler;

    // Actors (only addresses we allow in state-space to keep supply accounting exact)
    address internal ALICE;
    address internal BOB;
    address internal CAROL;
    address internal DAVE;
    address internal EVE;

    address internal FEE_RECIPIENT = address(0xFEE);

    function setUp() public {
        ALICE = makeAddr("ALICE");
        BOB = makeAddr("BOB");
        CAROL = makeAddr("CAROL");
        DAVE = makeAddr("DAVE");
        EVE = makeAddr("EVE");

        // ─────────────────────────────────────────────────────────────────────────
        // Deploy modules
        // ─────────────────────────────────────────────────────────────────────────

        ComplianceAllowAll compliance = new ComplianceAllowAll();

        // Settlement asset (18 decimals). Constructor shape must match your MockERC20.
        // If your MockERC20 uses a different constructor, adapt this line accordingly.
        asset = new MockERC20("Settlement Asset", "SET");

        // NAV oracle: keep NAV at 1e18 in this suite (can be extended later).
        navOracle = new NavOracle(address(this), address(0)); // owner=this, signer optional

        // Share token with temporary fundManager = this, then we point to FundManager post-deploy.
        {
            CompliantFundShare.InitParams memory p;
            p.name = "Fund Share";
            p.symbol = "FSH";
            p.decimals = 18;
            p.owner = address(this);
            p.roleManager = address(0); // owner bypass
            p.fundManager = address(0); // temporary
            p.compliance = address(compliance);
            p.freeze = address(0);
            p.forced = address(0);
            p.navOracle = address(navOracle);
            p.custodyOracle = address(0);
            p.yieldModule = address(0);
            p.settlementQueue = address(0); // set later
            p.proofRegistry = address(0);
            p.documentRegistry = address(0);
            p.guardian = address(0);

            share = new CompliantFundShare(p);
        }

        // FundManager: treasury defaults to address(this) if treasury_ == address(0),
        // and here "this" is the FundManager itself (constructor context), so pass 0.
        fm = new FundManager(
            address(this), // owner
            address(asset), // settlement asset
            address(share), // share token
            address(navOracle),
            address(0), // settlementQueue set after deploy
            address(0), // custody oracle
            address(0), // treasury => defaults to address(fm)
            FEE_RECIPIENT, // fee recipient (can be changed by handler)
            0 // start mode: INSTANT (0); handler will switch to QUEUED (1)
        );

        // Settlement queue managed by FundManager
        queue = new SettlementQueue(address(this), address(fm));
        fm.setSettlementQueue(address(queue));

        // Wire token -> fund manager and (optionally) settlement queue module for views.
        share.setFundManager(address(fm));
        share.setSettlementQueue(address(queue));

        // Set NAV = 1e18
        {
            FundKitTypes.NavData memory nav;
            nav.nav1e18 = 1e18;
            nav.timestamp = uint64(vm.getBlockTimestamp());
            nav.epoch = 1;
            nav.validUntil = 0;
            navOracle.setNav(nav, bytes32("INIT_NAV_1E18"));
        }

        // Allow handler to act as operator for backoffice functions.
        fm.setOperator(address(this), true); // this test contract
        queue.setOperator(address(this), true);

        // Seed settlement assets to actors (so handler doesn’t need mint privileges mid-run).
        // This assumes MockERC20.mint is callable by deployer/owner (common pattern).
        uint256 seed = 1e30;
        asset.mint(ALICE, seed);
        asset.mint(BOB, seed);
        asset.mint(CAROL, seed);
        asset.mint(DAVE, seed);
        asset.mint(EVE, seed);

        // Pre-approve FundManager for asset + shares from actors.
        _approveAll(ALICE);
        _approveAll(BOB);
        _approveAll(CAROL);
        _approveAll(DAVE);
        _approveAll(EVE);

        // Handler (fuzz target)
        handler = new FundAccountingHandler(
            fm, share, asset, queue, navOracle, FEE_RECIPIENT, ALICE, BOB, CAROL, DAVE, EVE
        );

        // Operator permissions for handler (so it can set mode/fees and do admin-y processing).
        fm.setOperator(address(handler), true);
        queue.setOperator(address(handler), true);

        targetContract(address(handler));
    }

    /// @notice Explicitly proves the invariant handler can reach every accounting lifecycle.
    function test_handlerExecutesNonVacuousLifecycle() public {
        handler.op_instantDeposit(100 ether, 0, 0);
        handler.op_instantRedeem(50 ether, 0, 0);
        handler.op_setMode(1);
        handler.op_requestDeposit(100 ether, 1, 1, 1);
        handler.op_process(1);
        handler.op_requestRedeem(50 ether, 0, 0, 1);
        handler.op_process(2);
        handler.op_requestDeposit(5 ether, 2, 2, 1);
        handler.op_cancel(3);
        handler.op_claimCanceled(3);
        assertEq(handler.successfulDeposits(), 1);
        assertEq(handler.successfulRedemptions(), 1);
        assertEq(handler.successfulRequests(), 3);
        assertEq(handler.successfulSettlements(), 2);
        assertEq(handler.successfulRefunds(), 1);
        invariant_shareSupplyMatchesTrackedBalances();
        invariant_escrowSharesEqualsFundManagerBalance();
        invariant_requestEscrowStateIsConsistent();
        invariant_treasuryIsNotUndercollateralized();
    }

    function _approveAll(address who) internal {
        vm.startPrank(who);
        asset.approve(address(fm), type(uint256).max);
        share.approve(address(fm), type(uint256).max);
        vm.stopPrank();
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Invariants
    // ─────────────────────────────────────────────────────────────────────────────

    /// Invariant 1: totalSupply equals sum of balances over our closed actor set (+ fm/handler/test).
    /// This catches any mint/burn drift (including burn-from-escrow mistakes).
    function invariant_shareSupplyMatchesTrackedBalances() public view {
        uint256 supply = share.totalSupply();

        uint256 sum = share.balanceOf(ALICE) + share.balanceOf(BOB) + share.balanceOf(CAROL)
            + share.balanceOf(DAVE) + share.balanceOf(EVE) + share.balanceOf(address(fm))
            + share.balanceOf(address(handler)) + share.balanceOf(address(this))
            + share.balanceOf(FEE_RECIPIENT);

        assertEq(sum, supply, "totalSupply != sum(balances) over tracked set");
    }

    /// Invariant 2: FundManager share balance equals sum of escrowShares across all queue requestIds.
    /// (FundManager should only hold shares as escrow for queued redemptions.)
    function invariant_escrowSharesEqualsFundManagerBalance() public view {
        uint256 nextId = queue.nextId();
        uint256 sumEscrowShares;

        for (uint256 id = 1; id < nextId; id++) {
            sumEscrowShares += fm.escrowShares(id);
        }

        assertEq(fm.totalEscrowShares(), sumEscrowShares, "aggregate escrow shares mismatch");
        assertEq(share.balanceOf(address(fm)), sumEscrowShares, "fm share balance != sum(escrowShares)");
    }

    /// Invariant 3: Request-kind linkage is consistent, and processed requests have no remaining escrow.
    /// Also: for PENDING/PARTIAL, escrow equals queue.remaining amount.
    function invariant_requestEscrowStateIsConsistent() public view {
        uint256 nextId = queue.nextId();

        for (uint256 id = 1; id < nextId; id++) {
            (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = queue.getRequest(id);

            // FundManager’s recorded kind must match the queue’s kind for every created request.
            assertEq(uint8(fm.requestKind(id)), uint8(k), "request kind mismatch fm vs queue");

            if (r.status == FundKitTypes.RequestStatus.PROCESSED) {
                if (k == FundKitTypes.RequestKind.DEPOSIT) {
                    assertEq(fm.escrowAssets(id), 0, "processed deposit has leftover escrowAssets");
                } else {
                    assertEq(fm.escrowShares(id), 0, "processed redeem has leftover escrowShares");
                }
                // Processed requests in queue should have 0 remaining amount.
                assertEq(r.amount, 0, "processed request has nonzero remaining amount");
            }

            if (
                r.status == FundKitTypes.RequestStatus.PENDING
                    || r.status == FundKitTypes.RequestStatus.PARTIAL
            ) {
                // In this kit, FundManager processes full fills; PARTIAL exists for completeness.
                if (k == FundKitTypes.RequestKind.DEPOSIT) {
                    assertEq(fm.escrowAssets(id), r.amount, "pending deposit escrowAssets != r.amount");
                    assertTrue(fm.depositPayer(id) != address(0), "pending deposit missing payer");
                } else {
                    assertEq(fm.escrowShares(id), r.amount, "pending redeem escrowShares != r.amount");
                    assertTrue(fm.redeemReceiver(id) != address(0), "pending redeem missing receiver");
                }
            }
        }
    }

    /// Invariant 4: Collateralization.
    /// Treasury (address(fm)) must always have enough settlement assets to cover:
    ///   - liabilities for ALL outstanding shares at current NAV
    ///   - PLUS escrowed pending deposits (refund liability before conversion)
    ///
    /// This catches “phantom shares” (mint without assets), or spending escrowed deposits.
    function invariant_treasuryIsNotUndercollateralized() public view {
        uint256 nextId = queue.nextId();
        uint256 sumEscrowAssets;

        for (uint256 id = 1; id < nextId; id++) {
            sumEscrowAssets += fm.escrowAssets(id);
        }

        assertEq(fm.totalEscrowAssets(), sumEscrowAssets, "aggregate escrow assets mismatch");
        uint256 nav1e18 = navOracle.latest().nav1e18;
        // Convert shares liability into asset units (floor).
        uint256 liabilitiesAssets = (share.totalSupply() * nav1e18) / 1e18;

        uint256 treasuryBal = asset.balanceOf(address(fm));

        assertGe(
            treasuryBal,
            liabilitiesAssets + sumEscrowAssets,
            "undercollateralized: treasury < liabilities(shares@NAV) + escrowDeposits"
        );
    }
}

contract FundAccountingHandler is Test {
    uint256 public successfulDeposits;
    uint256 public successfulRedemptions;
    uint256 public successfulRequests;
    uint256 public successfulSettlements;
    uint256 public successfulRefunds;
    FundManager internal fm;
    CompliantFundShare internal share;
    MockERC20 internal asset;
    SettlementQueue internal queue;
    NavOracle internal navOracle;

    address internal feeRecipient;

    address[5] internal actors;

    uint256 internal constant MAX_ASSETS = 1e24; // cap to keep arithmetic safe + state manageable

    constructor(
        FundManager fm_,
        CompliantFundShare share_,
        MockERC20 asset_,
        SettlementQueue queue_,
        NavOracle navOracle_,
        address feeRecipient_,
        address a,
        address b,
        address c,
        address d,
        address e
    ) {
        fm = fm_;
        share = share_;
        asset = asset_;
        queue = queue_;
        navOracle = navOracle_;
        feeRecipient = feeRecipient_;

        actors[0] = a;
        actors[1] = b;
        actors[2] = c;
        actors[3] = d;
        actors[4] = e;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin-ish knobs (operator on FundManager/Queue)
    // ─────────────────────────────────────────────────────────────────────────────

    function op_setMode(uint8 m) external {
        vm.prank(fm.owner());
        fm.setMode(m % 2);
    }

    function op_setFees(uint16 subBps, uint16 redBps) external {
        // Keep within [0..10000]
        subBps = uint16(bound(uint256(subBps), 0, 10_000));
        redBps = uint16(bound(uint256(redBps), 0, 10_000));
        vm.prank(fm.owner());
        fm.setFees(subBps, redBps);
    }

    function op_setFeeRecipient(uint8 choice) external {
        // toggle between feeRecipient and zero (retain fees in treasury)
        address recipient = choice % 2 == 0 ? feeRecipient : fm.treasury();
        vm.prank(fm.owner());
        fm.setFeeRecipient(recipient);
    }

    function op_warp(uint256 secsFwd) external {
        uint256 fwd = bound(secsFwd, 0, 30 days);
        vm.warp(vm.getBlockTimestamp() + fwd);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Instant mode actions
    // ─────────────────────────────────────────────────────────────────────────────

    function op_instantDeposit(uint256 amountSeed, uint8 payerSeed, uint8 receiverSeed) external {
        if (fm.mode() != 0) return;

        address payer = _actor(payerSeed);
        address receiver = _actor(receiverSeed);

        uint256 assetsIn = bound(amountSeed, 1, MAX_ASSETS);

        // Ensure payer has enough balance (we seeded huge amounts; still guard anyway)
        if (asset.balanceOf(payer) < assetsIn) return;

        vm.prank(payer);
        // minSharesOut = 0 to avoid slippage reverts during invariant exploration
        fm.deposit(assetsIn, receiver, 0);
        ++successfulDeposits;
    }

    function op_instantRedeem(uint256 sharesSeed, uint8 ownerSeed, uint8 receiverSeed) external {
        if (fm.mode() != 0) return;

        address owner = _actor(ownerSeed);
        address receiver = _actor(receiverSeed);

        uint256 bal = share.balanceOf(owner);
        if (bal == 0) return;

        uint256 sharesIn = bound(sharesSeed, 1, bal);

        vm.prank(owner);
        fm.redeem(sharesIn, receiver, owner, 0);
        ++successfulRedemptions;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Queued mode actions
    // ─────────────────────────────────────────────────────────────────────────────

    function op_requestDeposit(uint256 amountSeed, uint8 payerSeed, uint8 receiverSeed, uint64 deadlineSeed)
        external
    {
        if (fm.mode() != 1) return;

        address payer = _actor(payerSeed);
        address receiver = _actor(receiverSeed);

        uint256 assetsIn = bound(amountSeed, 1, MAX_ASSETS);
        if (asset.balanceOf(payer) < assetsIn) return;

        uint64 deadline = _maybeDeadline(deadlineSeed);

        vm.prank(payer);
        fm.requestDeposit(assetsIn, receiver, 0, deadline);
        ++successfulRequests;
    }

    function op_requestRedeem(uint256 sharesSeed, uint8 ownerSeed, uint8 receiverSeed, uint64 deadlineSeed)
        external
    {
        if (fm.mode() != 1) return;

        address owner = _actor(ownerSeed);
        address receiver = _actor(receiverSeed);

        uint256 bal = share.balanceOf(owner);
        if (bal == 0) return;

        uint256 sharesIn = bound(sharesSeed, 1, bal);
        uint64 deadline = _maybeDeadline(deadlineSeed);

        vm.prank(owner);
        fm.requestRedeem(sharesIn, receiver, 0, deadline);
        ++successfulRequests;
    }

    function op_process(uint256 idSeed) external {
        if (fm.mode() != 1) return;

        uint256 nextId = queue.nextId();
        if (nextId <= 1) return;

        uint256 id = bound(idSeed, 1, nextId - 1);

        (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = queue.getRequest(id);

        // Only process if still actionable (not processed/canceled/expired).
        if (r.status != FundKitTypes.RequestStatus.PENDING && r.status != FundKitTypes.RequestStatus.PARTIAL) return;

        // Compute deterministic expected outputs (FundManager enforces exact param match).
        uint256 nav1e18 = navOracle.latest().nav1e18;

        if (k == FundKitTypes.RequestKind.DEPOSIT) {
            uint256 assetsIn = fm.escrowAssets(id);
            if (assetsIn == 0) return;

            uint256 fee = _fee(assetsIn, fm.requestFeeBps(id));
            uint256 netAssets = assetsIn - fee;

            uint256 sharesOut = (netAssets * 1e18) / nav1e18;

            // ref can be anything deterministic-ish
            fm.processDeposit(id, sharesOut, bytes32("PROC_DEP"));
            ++successfulSettlements;
        } else {
            uint256 sharesIn = fm.escrowShares(id);
            if (sharesIn == 0) return;

            uint256 grossAssets = (sharesIn * nav1e18) / 1e18;
            uint256 fee = _fee(grossAssets, fm.requestFeeBps(id));
            uint256 assetsOut = grossAssets - fee;

            fm.processRedeem(id, assetsOut, bytes32("PROC_RED"));
            ++successfulSettlements;
        }
    }

    function op_cancel(uint256 idSeed) external {
        // Queue cancel does not require queued mode, but it only matters there.
        uint256 nextId = queue.nextId();
        if (nextId <= 1) return;

        uint256 id = bound(idSeed, 1, nextId - 1);

        (FundKitTypes.Request memory r,) = queue.getRequest(id);
        if (
            r.status == FundKitTypes.RequestStatus.PROCESSED
                || r.status == FundKitTypes.RequestStatus.CANCELED
        ) return;

        // As operator, we can cancel (before deadline) or after expiry.
        queue.cancel(id);
    }

    function op_claimCanceled(uint256 idSeed) external {
        if (fm.mode() != 1) return;

        uint256 nextId = queue.nextId();
        if (nextId <= 1) return;

        uint256 id = bound(idSeed, 1, nextId - 1);

        (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = queue.getRequest(id);

        if (r.status != FundKitTypes.RequestStatus.CANCELED && r.status != FundKitTypes.RequestStatus.EXPIRED)
        {
            return;
        }

        if (k == FundKitTypes.RequestKind.DEPOSIT) {
            uint256 amt = fm.escrowAssets(id);
            if (amt == 0) return;
            address payer = fm.depositPayer(id);
            if (payer == address(0)) return;

            vm.prank(payer);
            fm.claimCanceledDeposit(id);
            ++successfulRefunds;
        } else {
            uint256 sh = fm.escrowShares(id);
            if (sh == 0) return;

            // r.account is the redeem owner
            vm.prank(r.account);
            fm.claimCanceledRedeem(id);
            ++successfulRefunds;
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _actor(uint8 seed) internal view returns (address) {
        return actors[uint256(seed) % actors.length];
    }

    function _maybeDeadline(uint64 seed) internal view returns (uint64) {
        // 75%: no deadline (0) to keep processing paths available,
        // 25%: short deadline to explore expiry + claim paths.
        if (seed % 4 != 0) return 0;
        uint64 delta = uint64(1 + (seed % uint64(3 days)));
        return uint64(vm.getBlockTimestamp()) + delta;
    }

    function _fee(uint256 amount, uint16 bps) internal pure returns (uint256) {
        if (bps == 0) return 0;
        return (amount * uint256(bps)) / 10_000;
    }
}
