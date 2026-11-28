// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FundFactory} from "../../src/factory/FundFactory.sol";
import {FundRegistry} from "../../src/factory/FundRegistry.sol";
import {FundManager} from "../../src/fund/FundManager.sol";
import {CompliantFundShare} from "../../src/core/CompliantFundShare.sol";
import {RoleManager} from "../../src/access/RoleManager.sol";
import {IdentityAttestation} from "../../src/compliance/IdentityAttestation.sol";
import {ComplianceModule} from "../../src/compliance/ComplianceModule.sol";
import {NavOracle} from "../../src/oracle/NavOracle.sol";
import {CustodyOracle} from "../../src/oracle/CustodyOracle.sol";
import {MultisigGuardian} from "../../src/governance/MultisigGuardian.sol";
import {TimelockController} from "../../src/governance/TimelockController.sol";
import {FundKitTypes} from "../../src/interfaces/fundkit/FundKitTypes.sol";
import {FeeManager} from "../../src/fees/FeeManager.sol";
import {CustodyVault} from "../../src/custody/CustodyVault.sol";
import {FundLens} from "../../src/reporting/FundLens.sol";
import {CorporateActions} from "../../src/corporate/CorporateActions.sol";
import {JurisdictionProfiles} from "../../src/policy/JurisdictionProfiles.sol";
import {YieldAccumulator} from "../../src/yield/YieldAccumulator.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

interface IOwned {
    function owner() external view returns (address);
}

contract InstitutionalTest is Test {
    address private constant LOCK = address(1);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant FEE = address(0xFEE);
    address private constant G1 = address(0x1001);
    address private constant G2 = address(0x1002);
    MockERC20 private asset;
    FundFactory private factory;
    FundRegistry private registry;
    FundRegistry.Fund private f;
    FundManager private manager;
    CompliantFundShare private share;
    bytes32 private fundId;

    function setUp() public {
        vm.warp(1_800_000_000);
        asset = new MockERC20("Cash", "CASH");
        FundFactory.Templates memory t;
        t.compliance = deployCode("ComplianceModule.sol:ComplianceModule", abi.encode(LOCK, address(0)));
        CompliantFundShare.InitParams memory p;
        p.name = "Locked implementation";
        p.symbol = "LOCK";
        p.decimals = 18;
        p.owner = LOCK;
        p.compliance = t.compliance;
        t.share = deployCode("CompliantFundShare.sol:CompliantFundShare", abi.encode(p));
        t.manager = deployCode(
            "FundManager.sol:FundManager",
            abi.encode(
                LOCK, address(asset), t.share, address(0), address(0), address(0), address(0), LOCK, uint8(0)
            )
        );
        t.identity = deployCode("IdentityAttestation.sol:IdentityAttestation", abi.encode(LOCK));
        t.nav = deployCode("NavOracle.sol:NavOracle", abi.encode(LOCK, LOCK));
        t.custody = deployCode("CustodyOracle.sol:CustodyOracle", abi.encode(LOCK, LOCK, uint64(1 days)));
        t.queue = deployCode("SettlementQueue.sol:SettlementQueue", abi.encode(LOCK, LOCK));
        t.freeze = deployCode("FreezeManager.sol:FreezeManager", abi.encode(LOCK, LOCK));
        t.forced = deployCode(
            "ForcedTransferController.sol:ForcedTransferController", abi.encode(LOCK, LOCK, LOCK, true)
        );
        t.roles = deployCode("RoleManager.sol:RoleManager", abi.encode(LOCK));
        address[] memory lockedSigners = new address[](2);
        lockedSigners[0] = LOCK;
        lockedSigners[1] = address(2);
        t.guardian = deployCode("MultisigGuardian.sol:MultisigGuardian", abi.encode(lockedSigners, uint16(2)));
        address[] memory lockedAdmin = new address[](1);
        lockedAdmin[0] = LOCK;
        t.timelock = deployCode(
            "TimelockController.sol:TimelockController",
            abi.encode(uint64(1 days), lockedAdmin, lockedAdmin, LOCK)
        );
        t.documents = deployCode("DocumentRegistry.sol:DocumentRegistry", abi.encode(LOCK));
        t.proofs = deployCode("ProofRegistry.sol:ProofRegistry", abi.encode(LOCK, t.roles));
        factory = FundFactory(deployCode("FundFactory.sol:FundFactory", abi.encode(t, address(this))));
        registry = factory.registry();
        fundId = factory.createFund(keccak256("first"), _config(0));
        f = registry.getFund(fundId);
        manager = FundManager(f.manager);
        share = CompliantFundShare(f.share);
    }

    function _config(uint8 mode) private view returns (FundFactory.Config memory c) {
        address[] memory guardians = new address[](2);
        guardians[0] = G1;
        guardians[1] = G2;
        c = FundFactory.Config(
            "FundKit Test",
            "FKT",
            address(asset),
            address(0x111),
            address(0x222),
            address(0x333),
            FEE,
            guardians,
            2,
            1 days,
            2 days,
            2 days,
            mode,
            0,
            0,
            0,
            keccak256("offering")
        );
    }

    function _nav(uint256 value, uint32 epoch) private {
        vm.prank(f.timelock);
        NavOracle(f.navOracle)
            .setNav(
                FundKitTypes.NavData(value, uint64(vm.getBlockTimestamp()), epoch, 0), bytes32("NAV report")
            );
        vm.prank(f.timelock);
        CustodyOracle(f.custodyOracle)
            .setCustody(
                FundKitTypes.CustodyData(
                    1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256(abi.encode(epoch))
                ),
                bytes32("custody report")
            );
    }

    function _identity(address account) private {
        vm.prank(f.timelock);
        IdentityAttestation(f.identity)
            .adminSetIdentity(
                account, FundKitTypes.PackedIdentity((uint256(1) << 24) | (uint256(type(uint40).max) << 56))
            );
    }

    function _activate() private {
        _nav(1 ether, 1);
        _identity(ALICE);
        _identity(BOB);
        vm.prank(f.timelock);
        manager.setPaused(false);
    }

    function _deposit(uint256 amount) private {
        asset.mint(ALICE, amount);
        vm.startPrank(ALICE);
        asset.approve(f.manager, amount);
        manager.deposit(amount, ALICE, amount);
        vm.stopPrank();
    }

    function testFactoryHandoverLeavesNoBootstrapAuthority() public view {
        address[12] memory modules = [
            f.share,
            f.manager,
            f.compliance,
            f.identity,
            f.navOracle,
            f.custodyOracle,
            f.queue,
            f.freeze,
            f.forced,
            f.roles,
            f.documents,
            f.proofs
        ];
        for (uint256 i; i < modules.length; ++i) assertEq(IOwned(modules[i]).owner(), f.timelock);
        TimelockController timelock = TimelockController(payable(f.timelock));
        assertFalse(timelock.hasRole(timelock.TIMELOCK_ADMIN_ROLE(), address(factory)));
        assertFalse(timelock.hasRole(timelock.PROPOSER_ROLE(), address(factory)));
        assertFalse(timelock.hasRole(timelock.CANCELLER_ROLE(), address(factory)));
        assertFalse(RoleManager(f.roles).hasRole(bytes32(0), address(factory)));
        assertTrue(RoleManager(f.roles).hasRole(bytes32(0), f.timelock));
        assertEq(timelock.getMinDelay(), 1 days);
        assertTrue(manager.paused());
        assertTrue(MultisigGuardian(payable(f.guardian)).authorizedConsumer(f.forced));
        assertEq(share.fundManager(), f.manager);
        assertEq(f.share.code.length, 45);
    }

    function testFactoryRejectsUnauthorizedDuplicateAndWeakGovernance() public {
        vm.prank(ALICE);
        vm.expectRevert(FundFactory.Unauthorized.selector);
        factory.createFund(bytes32("bad"), _config(0));
        vm.expectRevert(FundFactory.InvalidConfiguration.selector);
        factory.createFund(keccak256("first"), _config(0));
        FundFactory.Config memory bad = _config(0);
        bad.threshold = 1;
        vm.expectRevert(FundFactory.InvalidConfiguration.selector);
        factory.createFund(bytes32("bad"), bad);
        assertEq(registry.count(), 1);
    }

    function testFactoryCreatesIndependentStorageAndInitializersLocked() public {
        bytes32 second = factory.createFund(keccak256("second"), _config(1));
        FundRegistry.Fund memory other = registry.getFund(second);
        assertTrue(other.share != f.share);
        assertTrue(other.manager != f.manager);
        assertEq(FundManager(other.manager).mode(), 1);
        assertEq(manager.mode(), 0);
        vm.expectRevert();
        IdentityAttestation(f.identity).initialize(ALICE);
        _identity(ALICE);
        assertTrue(share.canReceive(ALICE));
        assertFalse(CompliantFundShare(other.share).canReceive(ALICE));
    }

    function testMultisigSchedulesAndTimelockEnforcesDelay() public {
        TimelockController timelock = TimelockController(payable(f.timelock));
        MultisigGuardian guardian = MultisigGuardian(payable(f.guardian));
        bytes memory action = abi.encodeCall(FundManager.setSubscriptionPolicy, (true, uint64(0)));
        bytes32 salt = keccak256("close subscriptions");
        bytes memory scheduling = abi.encodeCall(
            TimelockController.schedule, (f.manager, 0, action, bytes32(0), salt, uint64(1 days))
        );
        bytes32 op = guardian.hashCall(f.timelock, 0, scheduling, 0, salt);
        vm.prank(G1);
        guardian.approve(op);
        vm.expectRevert();
        guardian.execute(f.timelock, 0, scheduling, 0, salt);
        vm.prank(G2);
        guardian.approve(op);
        guardian.execute(f.timelock, 0, scheduling, 0, salt);
        vm.expectRevert();
        timelock.execute(f.manager, 0, action, bytes32(0), salt);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        timelock.execute(f.manager, 0, action, bytes32(0), salt);
        assertTrue(manager.subscriptionsClosed());
        vm.expectRevert();
        timelock.execute(f.manager, 0, action, bytes32(0), salt);
    }

    function testFactoryFundEndToEndDepositRedeemAndLens() public {
        _activate();
        _deposit(100 ether);
        FundLens lens = new FundLens();
        FundLens.State memory state = lens.snapshot(f.manager);
        assertEq(state.supply, 100 ether);
        assertEq(state.availableLiquidity, 100 ether);
        assertEq(state.navImpliedAssets, 100 ether);
        assertTrue(state.navUsable && state.custodyFresh);
        vm.startPrank(ALICE);
        share.approve(f.manager, 25 ether);
        manager.redeem(25 ether, ALICE, ALICE, 25 ether);
        vm.stopPrank();
        assertEq(asset.balanceOf(ALICE), 25 ether);
        assertEq(share.balanceOf(ALICE), 75 ether);
    }

    function testRegistryLifecycleRequiresClosedSubscriptionsAndExtinguishedClaims() public {
        _activate();
        vm.prank(f.timelock);
        registry.setStatus(fundId, FundRegistry.Status.Active, bytes32("activate"));
        _deposit(100 ether);
        vm.startPrank(f.timelock);
        vm.expectRevert(FundRegistry.InvalidTransition.selector);
        registry.setStatus(fundId, FundRegistry.Status.WindDown, bytes32("wind down"));
        manager.setSubscriptionPolicy(true, 0);
        registry.setStatus(fundId, FundRegistry.Status.WindDown, bytes32("wind down"));
        manager.setPaused(true);
        vm.expectRevert(FundRegistry.InvalidTransition.selector);
        registry.setStatus(fundId, FundRegistry.Status.Closed, bytes32("close"));
        manager.setPaused(false);
        vm.stopPrank();
        vm.startPrank(ALICE);
        share.approve(f.manager, 100 ether);
        manager.redeem(100 ether, ALICE, ALICE, 100 ether);
        vm.stopPrank();
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        registry.setStatus(fundId, FundRegistry.Status.Closed, bytes32("close"));
        vm.stopPrank();
        assertEq(uint8(registry.getFund(fundId).status), uint8(FundRegistry.Status.Closed));
    }

    function _fees() private returns (FeeManager fees) {
        _activate();
        _deposit(100 ether);
        fees = new FeeManager(f.manager, f.timelock, 200, 2000);
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        manager.setSubscriptionPolicy(true, 0);
        manager.setFeeManager(address(fees));
        fees.initializeFees(bytes32("fees start"));
        vm.stopPrank();
    }

    function testFeesHighWaterCashPaymentAndNavInvalidation() public {
        FeeManager fees = _fees();
        vm.warp(vm.getBlockTimestamp() + 365 days);
        _nav(12e17, 2);
        (uint256 managementFee, uint256 performanceFee, uint256 netNav, uint32 epoch) = fees.quote();
        assertEq(managementFee, 24e17);
        assertEq(performanceFee, 352e16);
        assertEq(netNav, 11408e14);
        assertEq(epoch, 2);
        vm.prank(f.timelock);
        fees.crystallize(bytes32("year one"));
        assertEq(asset.balanceOf(FEE), 592e16);
        vm.expectRevert();
        manager.previewRedeem(1 ether);
        _nav(netNav, 3);
        assertEq(manager.previewRedeem(1 ether), netNav);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _nav(1 ether, 4);
        (, uint256 belowHighWater,,) = fees.quote();
        assertEq(belowHighWater, 0);
    }

    function testFeesRejectSupplyChangesAndCheckpointWaivesPastPeriod() public {
        FeeManager fees = _fees();
        vm.prank(f.timelock);
        manager.setPaused(false);
        vm.startPrank(ALICE);
        share.approve(f.manager, 10 ether);
        manager.redeem(10 ether, ALICE, ALICE, 10 ether);
        vm.stopPrank();
        vm.warp(vm.getBlockTimestamp() + 10 days);
        _nav(1 ether, 2);
        vm.expectRevert(FeeManager.SupplyChanged.selector);
        fees.quote();
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        fees.checkpointAfterFlows(bytes32("waive and reset"));
        vm.stopPrank();
        assertEq(fees.checkpointSupplyNonce(), share.supplyNonce());
        assertEq(asset.balanceOf(FEE), 0);
    }

    function testFeesCannotBackdateCheckpointBeforeNewSupply() public {
        FeeManager fees = _fees();
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(f.timelock);
        manager.setPaused(false);
        vm.startPrank(ALICE);
        share.approve(f.manager, 10 ether);
        manager.redeem(10 ether, ALICE, ALICE, 10 ether);
        vm.stopPrank();
        vm.prank(f.timelock);
        manager.setPaused(true);
        vm.prank(f.timelock);
        vm.expectRevert(FeeManager.InvalidPeriod.selector);
        fees.checkpointAfterFlows(bytes32("old price"));
        _nav(1 ether, 2);
        vm.prank(f.timelock);
        fees.checkpointAfterFlows(bytes32("new price"));
        assertEq(fees.lastCrystallized(), share.lastSupplyChangeTimestamp());
    }

    function testFuzzFeeQuoteNeverExceedsIntervalAssets(uint16 elapsedDays, uint16 gainBps) public {
        elapsedDays = uint16(bound(elapsedDays, 1, 365));
        gainBps = uint16(bound(gainBps, 0, 10_000));
        FeeManager fees = _fees();
        vm.warp(vm.getBlockTimestamp() + uint256(elapsedDays) * 1 days);
        uint256 nav = 1 ether + uint256(gainBps) * 1e14;
        _nav(nav, 2);
        (uint256 managementFee, uint256 performanceFee, uint256 netNav,) = fees.quote();
        uint256 grossAssets = 100 * nav;
        assertLt(managementFee + performanceFee, grossAssets);
        assertLe(netNav, nav);
        assertGt(netNav, 0);
        uint256 feeValueAtSupply = (nav - netNav) * 100;
        assertGe(feeValueAtSupply, managementFee + performanceFee);
        assertLt(feeValueAtSupply - managementFee - performanceFee, 100);
    }

    function testCustodyVaultMigrationReleaseAndRealRedemption() public {
        _activate();
        _deposit(100 ether);
        CustodyVault vault = new CustodyVault(f.manager, f.timelock, BOB);
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        manager.migrateInternalTreasury(address(vault), bytes32("migrate"));
        vault.authorizeManager(true);
        vault.releaseToCustodian(10 ether, bytes32("custodian receipt"));
        manager.setPaused(false);
        vm.stopPrank();
        assertEq(asset.balanceOf(BOB), 10 ether);
        vm.startPrank(ALICE);
        share.approve(f.manager, 30 ether);
        manager.redeem(30 ether, ALICE, ALICE, 30 ether);
        vm.stopPrank();
        assertEq(asset.balanceOf(address(vault)), 60 ether);
        assertEq(asset.balanceOf(ALICE), 30 ether);
        vm.prank(ALICE);
        vm.expectRevert(CustodyVault.Unauthorized.selector);
        vault.releaseToCustodian(1 ether, bytes32("no"));
    }

    function testPolicyProfilesAreImmutableAndApplyWhilePaused() public {
        JurisdictionProfiles profiles = new JurisdictionProfiles(f.timelock);
        uint16[] memory blocked = new uint16[](1);
        blocked[0] = 999;
        JurisdictionProfiles.Tier[] memory tiers = new JurisdictionProfiles.Tier[](1);
        tiers[0] = JurisdictionProfiles.Tier(1, 100 ether, 10 ether);
        uint256 policy = 7 | (uint256(1) << 136);
        vm.startPrank(f.timelock);
        ComplianceModule(f.compliance).setOperator(address(profiles), true);
        bytes32 id = profiles.publish(188, 1, policy, bytes32("memo"), bytes32("docs"), blocked, tiers);
        profiles.applyProfile(f.compliance, id);
        vm.expectRevert(JurisdictionProfiles.InvalidProfile.selector);
        profiles.publish(188, 1, policy, bytes32("memo"), bytes32("docs"), blocked, tiers);
        vm.stopPrank();
        assertTrue(ComplianceModule(f.compliance).jurisdictionBlocked(999));
        assertEq(ComplianceModule(f.compliance).tierHoldingCap(1), 100 ether);
    }

    function testCorporateDistributionIsFundedOnceAndNeedsNewNav() public {
        YieldAccumulator yield = new YieldAccumulator(f.share, f.timelock, address(asset));
        CorporateActions actions = new CorporateActions(f.manager, f.timelock);
        vm.startPrank(f.timelock);
        share.setYieldModule(address(yield));
        yield.setOperator(address(actions), true);
        vm.stopPrank();
        _activate();
        _deposit(100 ether);
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        uint256 id = actions.announce(
            CorporateActions.Kind.Dividend, uint64(vm.getBlockTimestamp()), 10 ether, bytes32("resolution")
        );
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 1, bytes32("payment"));
        vm.stopPrank();
        _nav(9e17, 2);
        asset.mint(f.timelock, 10 ether);
        vm.startPrank(f.timelock);
        asset.approve(address(actions), 10 ether);
        actions.executeDistribution(id, 2, bytes32("payment"));
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, bytes32("duplicate"));
        vm.stopPrank();
        vm.prank(ALICE);
        yield.claim(ALICE);
        assertEq(asset.balanceOf(ALICE), 10 ether);
        assertEq(asset.balanceOf(address(actions)), 0);
    }

    function testCorporateNewEpochCannotUsePriceBeforeEffectiveDate() public {
        YieldAccumulator yield = new YieldAccumulator(f.share, f.timelock, address(asset));
        CorporateActions actions = new CorporateActions(f.manager, f.timelock);
        vm.startPrank(f.timelock);
        share.setYieldModule(address(yield));
        yield.setOperator(address(actions), true);
        vm.stopPrank();
        _activate();
        _deposit(100 ether);
        uint64 effective = uint64(vm.getBlockTimestamp() + 1 hours);
        vm.startPrank(f.timelock);
        manager.setPaused(true);
        uint256 id = actions.announce(
            CorporateActions.Kind.PrincipalDistribution, effective, 10 ether, bytes32("resolution")
        );
        vm.stopPrank();
        _nav(9e17, 2);
        vm.warp(effective);
        vm.prank(f.timelock);
        vm.expectRevert(CorporateActions.InvalidAction.selector);
        actions.executeDistribution(id, 2, bytes32("pre-dated price"));
    }
}
