// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {FeeManager} from "src/fees/FeeManager.sol";
import {CustodyVault} from "src/custody/CustodyVault.sol";
import {JurisdictionProfiles} from "src/policy/JurisdictionProfiles.sol";
import {ComplianceModule} from "src/compliance/ComplianceModule.sol";
import {CorporateActions} from "src/corporate/CorporateActions.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {AccountingAsset} from "../security/FundAccountingSecurity.t.sol";

/// @dev Real manager/share/oracle fixtures, with a configurable adversarial ERC-20 asset.
abstract contract InstitutionalBoundaryFixture is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant FEE = address(0xFEE);
    address internal constant CUSTODIAN = address(0xC057);
    AccountingAsset internal asset;
    CompliantFundShare internal share;
    FundManager internal manager;
    NavOracle internal nav;
    SettlementQueue internal queue;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        asset = new AccountingAsset(6);
        CompliantFundShare.InitParams memory p;
        p.name = "FundKit Institutional Boundaries";
        p.symbol = "FKB";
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
            FEE,
            0
        );
        queue.setManager(address(manager));
        share.setFundManager(address(manager));
        share.setNavOracle(address(nav));
        share.setSettlementQueue(address(queue));
        _nav(1e18);
        asset.mint(ALICE, 1_000e6);
        asset.mint(BOB, 1_000e6);
        asset.mint(address(this), 1_000e6);
        vm.startPrank(ALICE);
        asset.approve(address(manager), type(uint256).max);
        share.approve(address(manager), type(uint256).max);
        vm.stopPrank();
        vm.prank(BOB);
        asset.approve(address(manager), type(uint256).max);
    }

    function _nav(uint256 price) internal {
        uint32 epoch = nav.latest().epoch + 1;
        nav.setNav(
            FundKitTypes.NavData(price, uint64(vm.getBlockTimestamp()), epoch, 0), keccak256("VALUATION")
        );
    }

    function _deposit(uint256 amount) internal {
        vm.prank(ALICE);
        manager.deposit(amount, ALICE, 0);
    }
}

contract CustodyVaultBoundaryTest is InstitutionalBoundaryFixture {
    function _vault(bool wireTreasury) private returns (CustodyVault vault) {
        vault = new CustodyVault(address(manager), address(this), CUSTODIAN);
        if (wireTreasury) manager.setTreasury(address(vault));
    }

    function _fund(CustodyVault vault, uint256 amount) private {
        asset.approve(address(vault), amount);
        vault.fundLiquidity(amount, keccak256("BANK RECEIPT"));
    }

    function testVaultAllowanceRevocationStopsRedemptionAndReapprovalRestoresIt() public {
        CustodyVault vault = _vault(true);
        manager.setPaused(true);
        vault.authorizeManager(true);
        assertEq(asset.allowance(address(vault), address(manager)), type(uint256).max);
        manager.setPaused(false);
        _deposit(100e6);
        manager.setPaused(true);
        vault.authorizeManager(false);
        assertEq(asset.allowance(address(vault), address(manager)), 0);
        manager.setPaused(false);
        vm.prank(ALICE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        manager.redeem(100e18, ALICE, ALICE, 0);
        assertEq(share.balanceOf(ALICE), 100e18);
        assertEq(asset.balanceOf(address(vault)), 100e6);
        manager.setPaused(true);
        vault.authorizeManager(true);
        manager.setPaused(false);
        vm.prank(ALICE);
        assertEq(manager.redeem(100e18, ALICE, ALICE, 100e6), 100e6);
        assertEq(asset.balanceOf(address(vault)), 0);
    }

    function testVaultAuthorizationAndCustodianChangesRequireGovernancePause() public {
        CustodyVault vault = _vault(false);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.authorizeManager(true);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.setCustodian(BOB);
        manager.setPaused(true);
        vm.startPrank(BOB);
        vm.expectRevert(CustodyVault.Unauthorized.selector);
        vault.authorizeManager(true);
        vm.expectRevert(CustodyVault.Unauthorized.selector);
        vault.setCustodian(BOB);
        vm.stopPrank();
        vault.setCustodian(BOB);
        assertEq(vault.custodian(), BOB);
    }

    function testVaultRejectsSelfManagerAndZeroCustodians() public {
        CustodyVault vault = _vault(false);
        manager.setPaused(true);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.setCustodian(address(0));
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.setCustodian(address(vault));
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.setCustodian(address(manager));
        assertEq(vault.custodian(), CUSTODIAN);
    }

    function testVaultFundingFromInvestorCreditsExactLiquidity() public {
        CustodyVault vault = _vault(false);
        uint256 before = asset.balanceOf(BOB);
        vm.startPrank(BOB);
        asset.approve(address(vault), 25e6);
        vault.fundLiquidity(25e6, keccak256("INVESTOR FUNDING"));
        vm.stopPrank();
        assertEq(asset.balanceOf(BOB), before - 25e6);
        assertEq(asset.balanceOf(address(vault)), 25e6);
        assertEq(share.totalSupply(), 0); // Funding liquidity does not issue participation tokens.
    }

    function testVaultFundingRejectsMissingReferenceZeroAmountAndAllowance() public {
        CustodyVault vault = _vault(false);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.fundLiquidity(0, keccak256("ZERO"));
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.fundLiquidity(1, bytes32(0));
        vm.expectRevert(CustodyVault.TransferFailed.selector);
        vault.fundLiquidity(1e6, keccak256("NO APPROVAL"));
        assertEq(asset.balanceOf(address(vault)), 0);
    }

    function testVaultTaxedFundingRollsBackBothTokenBalances() public {
        CustodyVault vault = _vault(false);
        asset.approve(address(vault), 100e6);
        asset.setTax(100);
        uint256 before = asset.balanceOf(address(this));
        vm.expectRevert(CustodyVault.TransferFailed.selector);
        vault.fundLiquidity(100e6, keccak256("TAX"));
        assertEq(asset.balanceOf(address(this)), before);
        assertEq(asset.balanceOf(address(vault)), 0);
        assertEq(asset.allowance(address(this), address(vault)), 100e6);
    }

    function testVaultTaxedReleaseRevertsWithoutLosingCustodyCash() public {
        CustodyVault vault = _vault(true);
        _fund(vault, 100e6);
        manager.setPaused(true);
        asset.setTax(100);
        vm.expectRevert(CustodyVault.TransferFailed.selector);
        vault.releaseToCustodian(20e6, keccak256("TAX"));
        assertEq(asset.balanceOf(address(vault)), 100e6);
        assertEq(asset.balanceOf(CUSTODIAN), 0);
    }

    function testVaultCannotReleaseWhilePendingInvestorEscrowExists() public {
        CustodyVault vault = _vault(true);
        _fund(vault, 100e6);
        manager.setMode(1);
        vm.prank(BOB);
        manager.requestDeposit(10e6, BOB, 0, 0);
        manager.setPaused(true);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.releaseToCustodian(10e6, keccak256("PENDING"));
        assertEq(asset.balanceOf(address(vault)), 100e6);
        assertEq(manager.totalEscrowAssets(), 10e6);
    }

    function testVaultReleaseRequiresTreasuryLinkAndEvidence() public {
        CustodyVault vault = _vault(false);
        _fund(vault, 100e6);
        manager.setPaused(true);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.releaseToCustodian(10e6, keccak256("UNLINKED"));
        manager.setTreasury(address(vault));
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.releaseToCustodian(0, keccak256("ZERO"));
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        vault.releaseToCustodian(10e6, bytes32(0));
        assertEq(asset.balanceOf(address(vault)), 100e6);
    }

    function testVaultMalformedOrFailedApprovalsCannotGrantAnAllowance() public {
        CustodyVault vault = _vault(false);
        manager.setPaused(true);
        vm.mockCall(address(asset), abi.encodeWithSelector(asset.approve.selector), abi.encode(false));
        vm.expectRevert(CustodyVault.TransferFailed.selector);
        vault.authorizeManager(true);
        vm.clearMockedCalls();
        vm.mockCall(address(asset), abi.encodeWithSelector(asset.approve.selector), hex"01");
        vm.expectRevert(CustodyVault.TransferFailed.selector);
        vault.authorizeManager(true);
        vm.clearMockedCalls();
        assertEq(asset.allowance(address(vault), address(manager)), 0);
    }

    function testVaultFundingCallbackCannotReenterFunding() public {
        CustodyVault vault = _vault(false);
        asset.setCallback(address(vault), abi.encodeCall(vault.fundLiquidity, (1, keccak256("REENTER"))));
        _fund(vault, 100e6);
        assertFalse(asset.reentrySucceeded());
        assertEq(asset.balanceOf(address(vault)), 100e6);
    }

    function testVaultConstructorRejectsUnusableAuthorityAndCustodian() public {
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        new CustodyVault(address(0), address(this), CUSTODIAN);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        new CustodyVault(address(manager), address(0), CUSTODIAN);
        vm.expectRevert(CustodyVault.InvalidConfiguration.selector);
        new CustodyVault(address(manager), address(this), address(manager));
    }
}

contract FeeManagerBoundaryTest is InstitutionalBoundaryFixture {
    function _fees(uint16 annual, uint16 performance) private returns (FeeManager fees) {
        _deposit(100e6);
        fees = new FeeManager(address(manager), address(this), annual, performance);
        manager.setPaused(true);
        manager.setSubscriptionPolicy(true, 0);
        manager.setFeeManager(address(fees));
        fees.initializeFees(keccak256("INITIAL CHECKPOINT"));
    }

    function _ready() private {
        vm.warp(vm.getBlockTimestamp() + 365 days);
        _nav(12e17);
    }

    function testFeesRejectUnauthorizedInitializationCheckpointAndCrystallization() public {
        FeeManager fees = new FeeManager(address(manager), address(this), 200, 2000);
        vm.startPrank(BOB);
        vm.expectRevert(FeeManager.Unauthorized.selector);
        fees.initializeFees(keccak256("START"));
        vm.expectRevert(FeeManager.Unauthorized.selector);
        fees.checkpointAfterFlows(keccak256("RESET"));
        vm.expectRevert(FeeManager.Unauthorized.selector);
        fees.crystallize(keccak256("PAY"));
        vm.stopPrank();
        assertFalse(fees.initialized());
        assertEq(asset.balanceOf(FEE), 0);
    }

    function testFeesInitializationRequiresFundedClosedPausedAndWiredFund() public {
        FeeManager fees = new FeeManager(address(manager), address(this), 200, 2000);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.initializeFees(keccak256("UNPAUSED"));
        manager.setPaused(true);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.initializeFees(keccak256("OPEN"));
        manager.setSubscriptionPolicy(true, 0);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.initializeFees(keccak256("UNWIRED"));
        manager.setFeeManager(address(fees));
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.initializeFees(keccak256("ZERO SUPPLY"));
        assertFalse(fees.initialized());
    }

    function testFeesCannotInitializeTwiceOrResetWithoutSupplyChange() public {
        FeeManager fees = _fees(200, 2000);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.initializeFees(keccak256("AGAIN"));
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.checkpointAfterFlows(keccak256("NO FLOW"));
        assertEq(fees.lastEpoch(), 1);
    }

    function testFeesCannotCrystallizeUnpausedOrWithReopenedSubscriptions() public {
        FeeManager fees = _fees(200, 2000);
        _ready();
        manager.setPaused(false);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.crystallize(keccak256("UNPAUSED"));
        manager.setPaused(true);
        manager.setSubscriptionPolicy(false, 0);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.crystallize(keccak256("OPEN"));
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.quote();
        assertEq(asset.balanceOf(FEE), 0);
    }

    function testFeesRejectEmptyEvidenceWithoutChangingCheckpoint() public {
        FeeManager fees = _fees(200, 2000);
        _ready();
        uint64 before = fees.lastCrystallized();
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.crystallize(bytes32(0));
        assertEq(fees.lastCrystallized(), before);
        assertEq(fees.highWaterNav(), 1e18);
    }

    function testFeesRejectPendingSubscriptionsWithoutConsumingTheirCash() public {
        FeeManager fees = _fees(200, 2000);
        manager.setSubscriptionPolicy(false, 0);
        manager.setPaused(false);
        manager.setMode(1);
        vm.prank(BOB);
        manager.requestDeposit(10e6, BOB, 0, 0);
        manager.setSubscriptionPolicy(true, 0);
        manager.setPaused(true);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.crystallize(keccak256("PENDING DEPOSIT"));
        assertEq(manager.totalEscrowAssets(), 10e6);
        assertEq(asset.balanceOf(FEE), 0);
    }

    function testFeesRejectPendingRedemptionsBeforeSupplyIsBurned() public {
        FeeManager fees = _fees(200, 2000);
        manager.setPaused(false);
        manager.setMode(1);
        vm.prank(ALICE);
        manager.requestRedeem(10e18, ALICE, 0, 0);
        manager.setPaused(true);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        fees.crystallize(keccak256("PENDING REDEMPTION"));
        assertEq(manager.totalEscrowShares(), 10e18);
        assertEq(share.totalSupply(), 100e18);
    }

    function testFeesInsufficientLiquidityRevertsPaymentAndAllFeeCheckpoints() public {
        FeeManager fees = _fees(200, 2000);
        _ready();
        (uint256 managementFee, uint256 performanceFee,,) = fees.quote();
        asset.burn(address(manager), 100e6);
        vm.expectRevert(
            abi.encodeWithSelector(
                FundManager.FundManager_InsufficientLiquidity.selector, managementFee + performanceFee, 0
            )
        );
        fees.crystallize(keccak256("NO CASH"));
        assertEq(fees.lastEpoch(), 1);
        assertEq(fees.highWaterNav(), 1e18);
        assertFalse(manager.periodicFeesPaid());
        assertEq(asset.balanceOf(FEE), 0);
    }

    function testFeesCannotChargeSamePeriodTwiceEvenAfterFreshNavPublication() public {
        FeeManager fees = _fees(200, 2000);
        _ready();
        (uint256 m, uint256 p, uint256 net,) = fees.quote();
        fees.crystallize(keccak256("FIRST"));
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        fees.crystallize(keccak256("REPLAY"));
        _nav(net);
        vm.expectRevert(FeeManager.InvalidPeriod.selector);
        fees.crystallize(keccak256("SAME ASOF"));
        assertEq(asset.balanceOf(FEE), m + p);
    }

    function testFeesZeroFeePeriodStillAdvancesOnceWithoutBlockingNav() public {
        FeeManager fees = _fees(0, 0);
        _ready();
        fees.crystallize(keccak256("ZERO FEES"));
        assertEq(fees.lastEpoch(), 2);
        assertEq(asset.balanceOf(FEE), 0);
        assertFalse(manager.periodicFeesPaid());
        vm.expectRevert(FeeManager.InvalidPeriod.selector);
        fees.crystallize(keccak256("REPLAY"));
    }

    function testFeesRejectStaleOracleAndExcessivelyLongInterval() public {
        FeeManager fees = _fees(200, 2000);
        manager.setNavFreshness(1 days);
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        fees.quote();
        vm.warp(vm.getBlockTimestamp() + 365 days);
        _nav(12e17);
        vm.expectRevert(FeeManager.InvalidPeriod.selector);
        fees.quote();
        assertEq(fees.lastEpoch(), 1);
    }

    function testFeesQuantizationRoundsNavReductionUpForSixDecimalCash() public {
        _deposit(3e6);
        FeeManager fees = new FeeManager(address(manager), address(this), 1, 0);
        manager.setPaused(true);
        manager.setSubscriptionPolicy(true, 0);
        manager.setFeeManager(address(fees));
        fees.initializeFees(keccak256("START"));
        vm.warp(vm.getBlockTimestamp() + 2 days);
        _nav(1e18);
        (uint256 managementFee, uint256 performanceFee, uint256 net,) = fees.quote();
        assertEq(managementFee, 1);
        assertEq(performanceFee, 0);
        assertEq(1e18 - net, 333333333334);
        fees.crystallize(keccak256("PAY ONE MICRO UNIT"));
        assertEq(asset.balanceOf(FEE), 1);
        assertEq(asset.balanceOf(address(manager)), 3e6 - 1);
    }

    function testFeeConstructorRejectsUnboundedRatesOrInvalidAuthority() public {
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        new FeeManager(address(manager), address(this), 1001, 0);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        new FeeManager(address(manager), address(this), 0, 5001);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        new FeeManager(address(manager), address(0), 0, 0);
        vm.expectRevert(FeeManager.InvalidConfiguration.selector);
        new FeeManager(BOB, address(this), 0, 0);
    }
}

contract JurisdictionProfileBoundaryTest is InstitutionalBoundaryFixture {
    JurisdictionProfiles private profiles;
    ComplianceModule private compliance;

    function setUp() public override {
        super.setUp();
        profiles = new JurisdictionProfiles(address(this));
        compliance = new ComplianceModule(address(this), address(share));
        compliance.setOperator(address(profiles), true);
    }

    function _publish(uint32 version, uint16 jurisdiction, uint8 tier) private returns (bytes32) {
        uint16[] memory blocked = new uint16[](1);
        blocked[0] = jurisdiction;
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](1);
        tiers[0] = JurisdictionProfiles.Tier(tier, 100e18, 10e18);
        return profiles.publish(188, version, 7, keccak256("MEMO"), keccak256("DOC"), blocked, tiers);
    }

    function testProfileReplacementClearsPreviousCapsAndPreservesIndividualOverrides() public {
        bytes32 first = _publish(1, 999, 1);
        bytes32 second = _publish(2, 998, 2);
        compliance.setAccountHoldingCap(ALICE, 500e18);
        compliance.setAccountDailyOutCap(ALICE, 50e18);
        manager.setPaused(true);
        profiles.applyProfile(address(compliance), first);
        assertTrue(compliance.jurisdictionBlocked(999));
        assertEq(compliance.tierHoldingCap(1), 100e18);
        assertEq(compliance.tierDailyOutCap(1), 10e18);
        profiles.applyProfile(address(compliance), second);
        assertFalse(compliance.jurisdictionBlocked(999));
        assertEq(compliance.tierHoldingCap(1), 0);
        assertEq(compliance.tierDailyOutCap(1), 0);
        assertTrue(compliance.jurisdictionBlocked(998));
        assertEq(compliance.tierHoldingCap(2), 100e18);
        assertEq(compliance.tierDailyOutCap(2), 10e18);
        assertEq(compliance.accountHoldingCap(ALICE), 500e18);
        assertEq(compliance.accountDailyOutCap(ALICE), 50e18);
        assertEq(profiles.appliedProfile(address(compliance)), second);
    }

    function testProfilePublicationRejectsUnsortedOrDuplicateJurisdictionsAtomically() public {
        uint16[] memory blocked = new uint16[](2);
        blocked[0] = 20;
        blocked[1] = 10;
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](0);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        bytes32 id = keccak256(abi.encode(uint16(188), uint32(1)));
        (,,,,, bool exists) = profiles.profiles(id);
        assertFalse(exists);
        assertEq(profiles.blockedJurisdictions(id).length, 0);
        blocked[1] = 20;
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        blocked[0] = 0;
        blocked[1] = 20;
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
    }

    function testProfilePublicationRejectsUnsortedDuplicateAndReservedTiersAtomically() public {
        uint16[] memory blocked = new uint16[](0);
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](2);
        tiers[0] = JurisdictionProfiles.Tier(2, 100, 10);
        tiers[1] = JurisdictionProfiles.Tier(1, 100, 10);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        bytes32 id = keccak256(abi.encode(uint16(188), uint32(1)));
        assertEq(profiles.tierCaps(id).length, 0);
        tiers[1].tier = 2;
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        tiers[1].tier = 255;
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
    }

    function testProfilesRequireDocumentedVersionedAndBoundedPolicy() public {
        uint16[] memory blocked = new uint16[](0);
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](0);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(0, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 0, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, bytes32(0), keccak256("D"), blocked, tiers);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), bytes32(0), blocked, tiers);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, uint256(1) << 137, keccak256("M"), keccak256("D"), blocked, tiers);
        blocked = new uint16[](65);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        blocked = new uint16[](0);
        tiers = new JurisdictionProfiles.Tier[](65);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
    }

    function testProfileCannotApplyUnpausedUnknownOrWithoutModuleAuthority() public {
        bytes32 id = _publish(1, 999, 1);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.applyProfile(address(compliance), id);
        assertEq(profiles.appliedProfile(address(compliance)), bytes32(0));
        assertFalse(compliance.jurisdictionBlocked(999));
        manager.setPaused(true);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.applyProfile(address(compliance), keccak256("UNKNOWN"));
        compliance.setOperator(address(profiles), false);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.applyProfile(address(compliance), id);
        compliance.setOperator(address(profiles), true);
        profiles.applyProfile(address(compliance), id);
        assertTrue(compliance.jurisdictionBlocked(999));
    }

    function testProfileCannotControlAnotherGovernanceModule() public {
        bytes32 id = _publish(1, 999, 1);
        ComplianceModule other = new ComplianceModule(BOB, address(share));
        vm.prank(BOB);
        other.setOperator(address(profiles), true);
        manager.setPaused(true);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.applyProfile(address(other), id);
        assertFalse(other.jurisdictionBlocked(999));
    }

    function testProfilePublishingAndApplyingCannotBeInitiatedByStranger() public {
        uint16[] memory blocked = new uint16[](0);
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](0);
        vm.prank(BOB);
        vm.expectRevert(JurisdictionProfiles.Unauthorized.selector);
        profiles.publish(188, 1, 7, keccak256("M"), keccak256("D"), blocked, tiers);
        bytes32 id = _publish(1, 999, 1);
        manager.setPaused(true);
        vm.prank(BOB);
        vm.expectRevert(JurisdictionProfiles.Unauthorized.selector);
        profiles.applyProfile(address(compliance), id);
        assertEq(profiles.appliedProfile(address(compliance)), bytes32(0));
    }
}

contract CorporateActionBoundaryTest is InstitutionalBoundaryFixture {
    function _actions(address rewardToken, bool authorize)
        private
        returns (CorporateActions actions, YieldAccumulator rewards)
    {
        actions = new CorporateActions(address(manager), address(this));
        rewards = new YieldAccumulator(address(share), address(this), rewardToken);
        share.setYieldModule(address(rewards));
        if (authorize) rewards.setOperator(address(actions), true);
        _deposit(100e6);
        manager.setPaused(true);
        asset.approve(address(actions), 100e6);
    }

    function _announce(CorporateActions actions, CorporateActions.Kind kind, uint256 amount)
        private
        returns (uint256)
    {
        return actions.announce(kind, uint64(vm.getBlockTimestamp()), amount, keccak256("RESOLUTION"));
    }

    function _status(CorporateActions actions, uint256 id)
        private
        view
        returns (CorporateActions.Status status)
    {
        (, status,,,,,) = actions.actions(id);
    }

    function testCorporateCanceledActionCannotExecuteAndCancellationIsFinal() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        actions.cancel(id, keccak256("CANCELED BY BOARD"));
        _nav(9e17);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, keccak256("EXECUTE"));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.cancel(id, keccak256("TWICE"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Canceled));
        assertEq(asset.balanceOf(address(actions)), 0);
    }

    function testCorporateCancelRequiresKnownActionAndReference() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.cancel(999, keccak256("UNKNOWN"));
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.cancel(id, bytes32(0));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
    }

    function testCorporateMaturityNoticeRequiresDueDateAndClosedSubscriptions() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint64 effective = uint64(vm.getBlockTimestamp() + 1 hours);
        uint256 id =
            actions.announce(CorporateActions.Kind.MaturityNotice, effective, 0, keccak256("MATURITY"));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.recordNotice(id, keccak256("EARLY"));
        vm.warp(effective);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.recordNotice(id, keccak256("OPEN SUBSCRIPTIONS"));
        manager.setSubscriptionPolicy(true, 0);
        actions.recordNotice(id, keccak256("CLOSED"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Executed));
        assertEq(share.totalSupply(), 100e18);
        assertEq(asset.balanceOf(address(actions)), 0);
    }

    function testCorporateMaturityCanFollowConfiguredMaturityWithoutManualClosure() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint64 maturity = uint64(vm.getBlockTimestamp() + 1 hours);
        manager.setSubscriptionPolicy(false, maturity);
        uint256 id =
            actions.announce(CorporateActions.Kind.MaturityNotice, maturity, 0, keccak256("MATURITY"));
        vm.warp(maturity);
        actions.recordNotice(id, keccak256("TIME MATURITY"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Executed));
        assertFalse(manager.subscriptionsOpen());
    }

    function testCorporateCashActionsCannotBeRecordedAsUnfundedNotices() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint256 dividend = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.recordNotice(dividend, keccak256("NO FUNDING"));
        uint256 notice = _announce(actions, CorporateActions.Kind.OtherNotice, 0);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(notice, 1, keccak256("NOT CASH"));
        actions.recordNotice(notice, keccak256("NOTICE"));
        assertEq(uint8(_status(actions, dividend)), uint8(CorporateActions.Status.Announced));
        assertEq(uint8(_status(actions, notice)), uint8(CorporateActions.Status.Executed));
    }

    function testCorporateWrongRewardTokenCannotRedirectSettlementFunding() public {
        AccountingAsset other = new AccountingAsset(18);
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(other), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        uint256 before = asset.balanceOf(address(this));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, keccak256("WRONG TOKEN"));
        assertEq(asset.balanceOf(address(this)), before);
        assertEq(asset.balanceOf(address(rewards)), 0);
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
    }

    function testCorporateExactNavEpochPreventsExecutionAfterPriceMoves() public {
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        _nav(8e17);
        uint256 before = asset.balanceOf(address(this));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, keccak256("STALE EXPECTATION"));
        assertEq(asset.balanceOf(address(this)), before);
        assertEq(rewards.pending(ALICE), 0);
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
        actions.executeDistribution(id, 3, keccak256("REVIEWED NEW PRICE"));
        assertEq(rewards.pending(ALICE), 10e6);
    }

    function testCorporateYieldAuthorizationFailureRollsBackFundingApprovalsAndActionState() public {
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(asset), false);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        uint256 before = asset.balanceOf(address(this));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        actions.executeDistribution(id, 2, keccak256("NO OPERATOR"));
        assertEq(asset.balanceOf(address(this)), before);
        assertEq(asset.balanceOf(address(actions)), 0);
        assertEq(asset.allowance(address(actions), address(rewards)), 0);
        assertEq(asset.allowance(address(this), address(actions)), 100e6);
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
        rewards.setOperator(address(actions), true);
        actions.executeDistribution(id, 2, keccak256("AUTHORIZED RETRY"));
        assertEq(rewards.pending(ALICE), 10e6);
        assertEq(asset.allowance(address(actions), address(rewards)), 0);
    }

    function testCorporateTaxedFundingRollsBackExecutionStatus() public {
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        asset.setTax(100);
        uint256 before = asset.balanceOf(address(this));
        vm.expectRevert(CorporateActions.TransferFailed.selector);
        actions.executeDistribution(id, 2, keccak256("TAX"));
        assertEq(asset.balanceOf(address(this)), before);
        assertEq(asset.balanceOf(address(actions)), 0);
        assertEq(rewards.pending(ALICE), 0);
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
    }

    function testCorporateInsufficientFundingDoesNotConsumeAnnouncedAction() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        asset.burn(address(this), asset.balanceOf(address(this)));
        vm.expectRevert(CorporateActions.TransferFailed.selector);
        actions.executeDistribution(id, 2, keccak256("UNFUNDED"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
        assertEq(asset.balanceOf(address(actions)), 0);
    }

    function testCorporatePausedYieldRollsBackThenCanRetryAfterUnpause() public {
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        rewards.setPaused(true);
        vm.expectRevert(YieldAccumulator.YieldAccumulator_Paused.selector);
        actions.executeDistribution(id, 2, keccak256("PAUSED YIELD"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
        rewards.setPaused(false);
        actions.executeDistribution(id, 2, keccak256("RETRY"));
        assertEq(rewards.pending(ALICE), 10e6);
    }

    function testCorporateCashExecutionRequiresPausedManager() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.Dividend, 10e6);
        _nav(9e17);
        manager.setPaused(false);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, keccak256("TRADING STILL OPEN"));
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
    }

    function testCorporatePrincipalDistributionPaysCashWithoutPretendingToBurnLegalPrincipal() public {
        (CorporateActions actions, YieldAccumulator rewards) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.PrincipalDistribution, 10e6);
        _nav(9e17);
        actions.executeDistribution(id, 2, keccak256("PRINCIPAL DISTRIBUTION"));
        assertEq(share.totalSupply(), 100e18);
        vm.prank(ALICE);
        assertEq(rewards.claim(ALICE), 10e6);
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Executed));
    }

    function testCorporateUnprivilegedActorCannotAnnounceCancelExecuteOrRecord() public {
        (CorporateActions actions,) = _actions(address(asset), true);
        uint256 id = _announce(actions, CorporateActions.Kind.OtherNotice, 0);
        uint64 nowTimestamp = uint64(vm.getBlockTimestamp());
        vm.startPrank(BOB);
        vm.expectRevert(CorporateActions.Unauthorized.selector);
        actions.announce(CorporateActions.Kind.OtherNotice, nowTimestamp, 0, keccak256("BAD"));
        vm.expectRevert(CorporateActions.Unauthorized.selector);
        actions.cancel(id, keccak256("BAD"));
        vm.expectRevert(CorporateActions.Unauthorized.selector);
        actions.recordNotice(id, keccak256("BAD"));
        vm.expectRevert(CorporateActions.Unauthorized.selector);
        actions.executeDistribution(id, 1, keccak256("BAD"));
        vm.stopPrank();
        assertEq(uint8(_status(actions, id)), uint8(CorporateActions.Status.Announced));
    }

    function testCorporateAnnouncementsRejectInconsistentAmountsMissingDocumentsAndPastDate() public {
        CorporateActions actions = new CorporateActions(address(manager), address(this));
        uint64 nowTimestamp = uint64(vm.getBlockTimestamp());
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.announce(CorporateActions.Kind.Dividend, nowTimestamp, 0, keccak256("ZERO CASH"));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.announce(CorporateActions.Kind.MaturityNotice, nowTimestamp, 1, keccak256("CASH NOTICE"));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.announce(CorporateActions.Kind.OtherNotice, nowTimestamp, 0, bytes32(0));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.announce(CorporateActions.Kind.OtherNotice, nowTimestamp - 1, 0, keccak256("PAST"));
        assertEq(actions.nextId(), 1);
    }
}
