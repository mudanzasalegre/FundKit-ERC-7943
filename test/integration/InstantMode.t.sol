// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
test/integration/InstantMode.t.sol

End-to-end Instant flow:
- deposit() pulls settlementAsset from payer -> treasury, mints shares to receiver
- redeem() pulls shares from owner -> FundManager, burns them, pays assets from treasury -> receiver

Configuration pinned to the spec:
- NAV = 1e18 (1 share == 1 settlementAsset unit, both 18 decimals)
- settlementAsset.decimals() == 18
- treasury = address(fm) (i.e., FundManager treasury defaults to itself when treasury_ == address(0))
*/

import {Test} from "forge-std/Test.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";

import {ComplianceAllowAll} from "test/mocks/ComplianceMocks.sol";
import {MockERC20} from "test/mocks/MockERC20.sol";

contract InstantModeIntegrationTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    MockERC20 internal asset;
    CompliantFundShare internal share;
    NavOracle internal navOracle;
    FundManager internal fm;

    uint256 internal constant NAV_1E18 = 1e18;

    function setUp() public {
        // ─────────────────────────────────────────────────────────────────────────────
        // Settlement asset (18 decimals)
        // ─────────────────────────────────────────────────────────────────────────────
        asset = new MockERC20("Settlement Asset", "SET");
        assertEq(uint256(asset.decimals()), 18, "settlementAsset must be 18 decimals");

        // ─────────────────────────────────────────────────────────────────────────────
        // NAV oracle (operator/owner path used here)
        // ─────────────────────────────────────────────────────────────────────────────
        navOracle = new NavOracle(address(this), address(0));

        // set initial NAV (epoch must be strictly monotonic; first update uses epoch=1)
        _setNav(NAV_1E18, 1, uint64(vm.getBlockTimestamp()), 0);

        // ─────────────────────────────────────────────────────────────────────────────
        // Share token (ERC-7943 core)
        // ─────────────────────────────────────────────────────────────────────────────
        ComplianceAllowAll allowAll = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p = CompliantFundShare.InitParams({
            name: "Fund Share",
            symbol: "FSH",
            decimals: 18,
            owner: address(this),
            roleManager: address(0), // owner bypass
            fundManager: address(0), // temporary; updated to FundManager after deploy
            compliance: address(allowAll),
            freeze: address(0),
            forced: address(0),
            navOracle: address(0), // optional for this test; we still wire it post-deploy
            custodyOracle: address(0),
            yieldModule: address(0),
            settlementQueue: address(0),
            proofRegistry: address(0),
            documentRegistry: address(0),
            guardian: address(0)
        });

        share = new CompliantFundShare(p);

        // Wire NAV oracle into token (not required for FundManager instant ops, but good hygiene).
        share.setNavOracle(address(navOracle));

        // ─────────────────────────────────────────────────────────────────────────────
        // FundManager in INSTANT mode, treasury must default to address(fm)
        // ─────────────────────────────────────────────────────────────────────────────
        fm = new FundManager(
            address(this), // owner
            address(asset), // settlementAsset
            address(share), // shareToken
            address(navOracle), // navOracle (used for conversions)
            address(0), // settlementQueue (unused in instant mode)
            address(0), // custodyOracle (freshness disabled by default)
            address(0), // treasury => defaults to address(this) inside FundManager (i.e., address(fm))
            address(0), // feeRecipient
            0 // mode = INSTANT
        );

        // Now authorize FundManager as the token fundManager (mint/burn access)
        share.setFundManager(address(fm));

        // Sanity: spec requires treasury = address(fm)
        assertEq(fm.treasury(), address(fm), "treasury must default to address(fm)");
        assertEq(fm.mode(), 0, "FundManager must start in INSTANT mode");

        // Seed ALICE with settlement assets
        asset.mint(ALICE, 10_000 ether);

        // Approvals (ALICE approves FundManager for asset + share)
        vm.startPrank(ALICE);
        asset.approve(address(fm), type(uint256).max);
        share.approve(address(fm), type(uint256).max);
        vm.stopPrank();
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _setNav(uint256 nav1e18, uint32 epoch, uint64 timestamp, uint64 validUntil) internal {
        FundKitTypes.NavData memory nav = FundKitTypes.NavData({
            nav1e18: nav1e18, timestamp: timestamp, epoch: epoch, validUntil: validUntil
        });

        navOracle.setNav(nav, bytes32("NAV"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Tests: happy path
    // ─────────────────────────────────────────────────────────────────────────────

    function test_instant_deposit_mints_exact_shares_at_nav1e18_and_moves_assets_to_treasury() public {
        uint256 assetsIn = 1_000 ether;

        uint256 aliceAssetBefore = asset.balanceOf(ALICE);
        uint256 treasuryAssetBefore = asset.balanceOf(address(fm));

        // Expect DepositInstant event
        vm.expectEmit(true, true, false, true, address(fm));
        emit FundManager.DepositInstant(
            ALICE,
            ALICE,
            assetsIn,
            0, // fee = 0
            assetsIn, // sharesOut = assetsIn (NAV=1e18, fees=0)
            NAV_1E18
        );

        vm.prank(ALICE);
        uint256 sharesOut = fm.deposit(assetsIn, ALICE, assetsIn);

        assertEq(sharesOut, assetsIn, "sharesOut must equal assetsIn at NAV=1e18 (no fees)");
        assertEq(share.balanceOf(ALICE), assetsIn, "ALICE share balance mismatch");
        assertEq(share.totalSupply(), assetsIn, "share totalSupply mismatch");

        assertEq(asset.balanceOf(ALICE), aliceAssetBefore - assetsIn, "ALICE asset balance mismatch");
        assertEq(
            asset.balanceOf(address(fm)), treasuryAssetBefore + assetsIn, "treasury asset balance mismatch"
        );
    }

    function test_instant_redeem_burns_shares_and_pays_exact_assets_at_nav1e18() public {
        uint256 assetsIn = 1_000 ether;

        // 1) Deposit -> mint shares
        vm.prank(ALICE);
        uint256 sharesOut = fm.deposit(assetsIn, ALICE, 0);
        assertEq(sharesOut, assetsIn, "setup: sharesOut mismatch");

        uint256 aliceAssetAfterDeposit = asset.balanceOf(ALICE);
        uint256 treasuryAfterDeposit = asset.balanceOf(address(fm));

        // 2) Redeem -> burn shares, pay assets
        // Expect RedeemInstant event
        vm.expectEmit(true, true, true, true, address(fm));
        emit FundManager.RedeemInstant(
            ALICE, // caller
            ALICE, // owner
            ALICE, // receiver
            assetsIn, // sharesIn
            0, // fee
            assetsIn, // assetsOut
            NAV_1E18
        );

        vm.prank(ALICE);
        uint256 assetsOut = fm.redeem(assetsIn, ALICE, ALICE, assetsIn);

        assertEq(assetsOut, assetsIn, "assetsOut must equal sharesIn at NAV=1e18 (no fees)");
        assertEq(share.balanceOf(ALICE), 0, "ALICE shares must be burned");
        assertEq(share.totalSupply(), 0, "totalSupply must return to 0 after full roundtrip");

        assertEq(asset.balanceOf(ALICE), aliceAssetAfterDeposit + assetsIn, "ALICE assets not returned");
        assertEq(
            asset.balanceOf(address(fm)), treasuryAfterDeposit - assetsIn, "treasury assets not decremented"
        );
    }

    function test_instant_redeem_rejects_third_party_even_if_owner_approved_fundmanager() public {
        vm.prank(ALICE);
        fm.deposit(100 ether, ALICE, 0);
        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        fm.redeem(100 ether, BOB, ALICE, 0);
        assertEq(share.balanceOf(ALICE), 100 ether);
        vm.prank(ALICE);
        uint256 received = fm.redeem(100 ether, BOB, ALICE, 0);
        assertEq(received, 100 ether);
        assertEq(asset.balanceOf(BOB), 100 ether);
    }

    function test_deposit_reverts_when_paused() public {
        fm.setPaused(true);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_Paused.selector);
        fm.deposit(1 ether, ALICE, 0);
    }

    function test_redeem_reverts_when_paused() public {
        vm.prank(ALICE);
        fm.deposit(1 ether, ALICE, 0);

        fm.setPaused(true);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_Paused.selector);
        fm.redeem(1 ether, ALICE, ALICE, 0);
    }

    function test_deposit_reverts_in_queued_mode() public {
        fm.setMode(1);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidMode.selector);
        fm.deposit(1 ether, ALICE, 0);
    }

    function test_redeem_reverts_in_queued_mode() public {
        vm.prank(ALICE);
        fm.deposit(1 ether, ALICE, 0);

        fm.setMode(1);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_InvalidMode.selector);
        fm.redeem(1 ether, ALICE, ALICE, 0);
    }

    function test_deposit_respects_minSharesOut_slippage_guard() public {
        uint256 assetsIn = 100 ether;

        // At NAV=1e18 and no fees, sharesOut == assetsIn.
        // Set minSharesOut to assetsIn + 1 to force revert.
        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_Slippage.selector);
        fm.deposit(assetsIn, ALICE, assetsIn + 1);
    }

    function test_redeem_respects_minAssetsOut_slippage_guard() public {
        uint256 assetsIn = 100 ether;

        vm.prank(ALICE);
        fm.deposit(assetsIn, ALICE, 0);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_Slippage.selector);
        fm.redeem(assetsIn, ALICE, ALICE, assetsIn + 1);
    }

    function test_redeem_requires_owner_has_approved_fundmanager_for_shares() public {
        uint256 assetsIn = 100 ether;

        // Deposit shares to ALICE
        vm.prank(ALICE);
        fm.deposit(assetsIn, ALICE, 0);

        // Revoke approval for shares (set to 0)
        vm.startPrank(ALICE);
        share.approve(address(fm), 0);
        vm.stopPrank();

        vm.prank(ALICE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        fm.redeem(assetsIn, ALICE, ALICE, 0);
    }

    function test_redeem_reverts_if_treasury_has_insufficient_liquidity() public {
        uint256 assetsIn = 100 ether;

        vm.prank(ALICE);
        fm.deposit(assetsIn, ALICE, 0);

        // Point treasury at BOB (who has 0 settlement assets) to force insufficient liquidity.
        asset.burn(address(fm), asset.balanceOf(address(fm)));
        assertEq(asset.balanceOf(BOB), 0, "BOB should have 0 settlement assets for this test");

        vm.prank(ALICE);
        vm.expectRevert(
            abi.encodeWithSelector(FundManager.FundManager_InsufficientLiquidity.selector, assetsIn, 0)
        );
        fm.redeem(assetsIn, ALICE, ALICE, 0);
    }

    function test_zero_amounts_are_noops_and_return_zero() public {
        uint256 tsBefore = share.totalSupply();
        uint256 aliceSharesBefore = share.balanceOf(ALICE);
        uint256 aliceAssetsBefore = asset.balanceOf(ALICE);
        uint256 treasuryBefore = asset.balanceOf(address(fm));

        vm.prank(ALICE);
        uint256 s0 = fm.deposit(0, ALICE, 0);
        assertEq(s0, 0, "deposit(0) must return 0");

        vm.prank(ALICE);
        uint256 a0 = fm.redeem(0, ALICE, ALICE, 0);
        assertEq(a0, 0, "redeem(0) must return 0");

        assertEq(share.totalSupply(), tsBefore, "totalSupply changed on zero ops");
        assertEq(share.balanceOf(ALICE), aliceSharesBefore, "share balance changed on zero ops");
        assertEq(asset.balanceOf(ALICE), aliceAssetsBefore, "asset balance changed on zero ops");
        assertEq(asset.balanceOf(address(fm)), treasuryBefore, "treasury balance changed on zero ops");
    }
}
