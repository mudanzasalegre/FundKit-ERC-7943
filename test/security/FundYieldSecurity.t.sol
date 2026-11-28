// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";
import {SnapshotModule} from "src/yield/SnapshotModule.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockComplianceDenyOne} from "../mocks/MockComplianceDenyOne.sol";
import {AccountingAsset} from "./FundAccountingSecurity.t.sol";

contract FundYieldSecurityTest is Test {
    function mode() external pure returns (uint8) {
        return 0;
    }

    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    CompliantFundShare share;
    AccountingAsset reward;

    function setUp() public {
        CompliantFundShare.InitParams memory p;
        p.name = "FundKit Yield Security";
        p.symbol = "FKY";
        p.decimals = 18;
        p.owner = address(this);
        p.fundManager = address(this);
        p.compliance = address(new ComplianceAllowAll());
        share = new CompliantFundShare(p);
        reward = new AccountingAsset(6);
        reward.mint(address(this), 1e30);
    }

    function _accumulator() internal returns (YieldAccumulator accumulator) {
        accumulator = new YieldAccumulator(address(share), address(this), address(reward));
        share.setYieldModule(address(accumulator));
        reward.approve(address(accumulator), type(uint256).max);
    }

    function _snapshot() internal returns (SnapshotModule snapshot) {
        snapshot = new SnapshotModule(address(share), address(this), address(reward));
        share.setYieldModule(address(snapshot));
        reward.approve(address(snapshot), type(uint256).max);
    }

    function test_accumulatorTransfersCannotManufactureRoundingRewards() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 2);
        share.mint(BOB, 1);
        accumulator.notifyReward(2, keccak256("REWARD"));
        uint256 initial = accumulator.pending(ALICE) + accumulator.pending(BOB);
        for (uint256 i = 0; i < 100; ++i) {
            vm.prank(ALICE);
            share.transfer(BOB, 1);
            vm.prank(BOB);
            share.transfer(ALICE, 1);
        }
        assertEq(accumulator.pending(ALICE) + accumulator.pending(BOB), initial);
        vm.prank(ALICE);
        uint256 a = accumulator.claim(ALICE);
        vm.prank(BOB);
        uint256 b = accumulator.claim(BOB);
        assertLe(a + b, 2);
    }

    function testFuzz_accumulatorLiabilitiesNeverExceedFunding(
        uint96 balanceA,
        uint96 balanceB,
        uint96 first,
        uint96 second
    ) public {
        YieldAccumulator accumulator = _accumulator();
        uint256 a = bound(uint256(balanceA), 1, 1e24);
        uint256 b = bound(uint256(balanceB), 1, 1e24);
        uint256 r1 = bound(uint256(first), 1, 1e20);
        uint256 r2 = bound(uint256(second), 1, 1e20);
        share.mint(ALICE, a);
        share.mint(BOB, b);
        accumulator.notifyReward(r1, keccak256("R1"));
        vm.prank(ALICE);
        uint256 c1 = accumulator.claim(ALICE);
        vm.prank(ALICE);
        share.transfer(BOB, a);
        accumulator.notifyReward(r2, keccak256("R2"));
        vm.prank(BOB);
        share.transfer(ALICE, b);
        vm.prank(ALICE);
        uint256 c2 = accumulator.claim(ALICE);
        vm.prank(BOB);
        uint256 c3 = accumulator.claim(BOB);
        assertLe(c1 + c2 + c3 + accumulator.pending(ALICE) + accumulator.pending(BOB), r1 + r2);
        assertEq(accumulator.lastRewardBalance(), r1 + r2 - c1 - c2 - c3);
        assertEq(reward.balanceOf(address(accumulator)), accumulator.lastRewardBalance());
    }

    function test_accumulatorNotifyAndClaimCallbacksCannotReenter() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        reward.setCallback(address(accumulator), abi.encodeCall(accumulator.claim, (ALICE)));
        accumulator.notifyReward(100, keccak256("R"));
        assertFalse(reward.reentrySucceeded());
        vm.prank(ALICE);
        assertEq(accumulator.claim(ALICE), 100);
        assertFalse(reward.reentrySucceeded());
        assertEq(accumulator.lastRewardBalance(), 0);
    }

    function test_snapshotNotifyAndClaimCallbacksCannotReenter() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 1e18);
        reward.setCallback(address(snapshot), abi.encodeCall(snapshot.claim, (ALICE)));
        snapshot.notifyReward(100, keccak256("R"));
        assertFalse(reward.reentrySucceeded());
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE"));
        vm.prank(ALICE);
        assertEq(snapshot.claim(ALICE), 100);
        assertFalse(reward.reentrySucceeded());
        assertEq(snapshot.lastRewardBalance(), 0);
    }

    function test_accumulatorDonationIsNotLostWhenEarlierRewardClaimed() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        accumulator.notifyReward(50e6, keccak256("R1"));
        reward.transfer(address(accumulator), 30e6);
        vm.prank(ALICE);
        assertEq(accumulator.claim(ALICE), 50e6);
        assertEq(accumulator.lastRewardBalance(), 0);
        assertEq(accumulator.syncRewards(keccak256("DONATION")), 30e6);
        assertEq(accumulator.pending(ALICE), 30e6);
    }

    function test_accumulatorDonationIsNotLostWhenNotifyFollows() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        accumulator.notifyReward(20e6, keccak256("R1"));
        reward.transfer(address(accumulator), 30e6);
        accumulator.notifyReward(50e6, keccak256("R2"));
        assertEq(accumulator.pending(ALICE), 100e6);
    }

    function test_accumulatorRewardReserveCannotBeSwept() public {
        YieldAccumulator accumulator = _accumulator();
        accumulator.notifyReward(10, keccak256("R"));
        vm.expectRevert(YieldAccumulator.YieldAccumulator_InvalidParam.selector);
        accumulator.sweepERC20(address(reward), BOB, 10);
    }

    function test_accumulatorDeficitCannotBeResyncedAsNewRewards() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        accumulator.notifyReward(100, keccak256("R1"));
        reward.burn(address(accumulator), 50);
        vm.expectRevert(
            abi.encodeWithSelector(YieldAccumulator.YieldAccumulator_InsufficientRewards.selector, 100, 50)
        );
        accumulator.syncRewards(keccak256("DEFICIT"));
        reward.transfer(address(accumulator), 50);
        assertEq(accumulator.syncRewards(keccak256("RECAP")), 0);
        assertEq(accumulator.pending(ALICE), 100);
    }

    function test_accumulatorRejectsDeflationaryRewardPayments() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        reward.setTax(100);
        vm.expectRevert(YieldAccumulator.YieldAccumulator_InvalidParam.selector);
        accumulator.notifyReward(100, keccak256("R"));
        assertEq(accumulator.pending(ALICE), 0);
    }

    function test_accumulatorRewardClaimsRespectCurrentAccountEligibility() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e18);
        accumulator.notifyReward(100, keccak256("R"));
        share.setComplianceModule(address(new MockComplianceDenyOne(BOB)));
        vm.prank(ALICE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        accumulator.claim(BOB);
        assertEq(accumulator.pending(ALICE), 100);
    }

    function test_accumulatorZeroSupplyCarryActuallyRemainsClaimable() public {
        YieldAccumulator accumulator = _accumulator();
        accumulator.notifyReward(100, keccak256("R"));
        share.mint(ALICE, 1e18);
        vm.prank(ALICE);
        assertEq(accumulator.claim(ALICE), 100);
        assertEq(accumulator.undistributed(), 0);
    }

    function test_accumulatorHighPrecisionHandlesOneMicroUnitAcrossLargeSupply() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 1e24); // One million shares.
        accumulator.notifyReward(1, keccak256("MICRO"));
        assertEq(accumulator.pending(ALICE), 1);
    }

    function test_accumulatorGlobalScaledDustIsCarriedAcrossNotifications() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 2e36);
        accumulator.notifyReward(1, keccak256("FIRST"));
        assertEq(accumulator.pending(ALICE), 0);
        assertEq(accumulator.globalRewardRemainder(), 1e36);
        accumulator.notifyReward(1, keccak256("SECOND"));
        assertEq(accumulator.globalRewardRemainder(), 0);
        assertEq(accumulator.pending(ALICE), 2);
        vm.prank(ALICE);
        assertEq(accumulator.claim(ALICE), 2);
    }

    function test_accumulatorUnallocatedDustRemainsSolventWhenSupplyChanges() public {
        YieldAccumulator accumulator = _accumulator();
        share.mint(ALICE, 2e36);
        accumulator.notifyReward(1, keccak256("FIRST"));
        share.burn(ALICE, 1e36);
        assertEq(accumulator.pending(ALICE), 1);
        vm.prank(ALICE);
        assertEq(accumulator.claim(ALICE), 1);
        assertEq(accumulator.globalRewardRemainder(), 0);
        assertEq(accumulator.lastRewardBalance(), 0);
    }

    function testFuzz_accumulatorLargeSupplyDustConservation(uint160 supplySeed, uint64 rewardSeed) public {
        YieldAccumulator accumulator = _accumulator();
        uint256 supply = bound(uint256(supplySeed), 1e36, 1e45);
        uint256 amount = bound(uint256(rewardSeed), 1, 1e8);
        share.mint(ALICE, supply);
        accumulator.notifyReward(amount, keccak256("ONE"));
        accumulator.notifyReward(amount, keccak256("TWO"));
        vm.prank(ALICE);
        uint256 claimed = accumulator.claim(ALICE);
        assertLe(claimed, amount * 2);
        assertEq(reward.balanceOf(address(accumulator)), amount * 2 - claimed);
        assertLt(accumulator.globalRewardRemainder(), supply);
        // Burning to a smaller supply releases previously unallocated global precision dust.
        share.burn(ALICE, supply - 1);
        vm.prank(ALICE);
        claimed += accumulator.claim(ALICE);
        assertLe(claimed, amount * 2);
        assertEq(claimed, amount * 2);
    }

    function test_snapshotFinalizationFreezesEntitlementsAcrossTransfers() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 100e18);
        snapshot.notifyReward(100e6, keccak256("R1"));
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE1"));
        assertEq(snapshot.currentEpoch(), 2);
        vm.prank(ALICE);
        share.transfer(BOB, 100e18);
        assertEq(snapshot.pending(ALICE), 100e6);
        assertEq(snapshot.pending(BOB), 0);
        snapshot.notifyReward(50e6, keccak256("R2"));
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE2"));
        assertEq(snapshot.pending(ALICE), 100e6);
        assertEq(snapshot.pending(BOB), 50e6);
        vm.prank(ALICE);
        assertEq(snapshot.claim(ALICE), 100e6);
        vm.prank(BOB);
        assertEq(snapshot.claim(BOB), 50e6);
    }

    function test_snapshotUsesSingleDivisionAvoidingDoubleRoundingLoss() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 3);
        snapshot.notifyReward(1, keccak256("ONE"));
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE"));
        // floor(3 * floor(1e18/3) / 1e18) would incorrectly give zero.
        assertEq(snapshot.pending(ALICE), 1);
        vm.prank(ALICE);
        assertEq(snapshot.claim(ALICE), 1);
    }

    function test_snapshotZeroSupplyCarryDistributedOnceAtNextNonemptyEpoch() public {
        SnapshotModule snapshot = _snapshot();
        snapshot.notifyReward(100, keccak256("R"));
        snapshot.rollEpoch(2, keccak256("EMPTY"));
        assertEq(snapshot.carryRewards(), 100);
        share.mint(ALICE, 1e18);
        snapshot.rollEpoch(3, keccak256("NONEMPTY"));
        assertEq(snapshot.pending(ALICE), 100);
        assertEq(snapshot.carryRewards(), 0);
        snapshot.finalizeCurrentEpoch(keccak256("NOTWICE"));
        assertEq(snapshot.pending(ALICE), 100);
    }

    function test_snapshotCannotSkipEpochsOrMutateFinalizedEpoch() public {
        SnapshotModule snapshot = _snapshot();
        vm.expectRevert(SnapshotModule.SnapshotModule_EpochNotMonotonic.selector);
        snapshot.rollEpoch(5, keccak256("SKIP"));
        snapshot.finalizeCurrentEpoch(keccak256("ONE"));
        vm.expectRevert(SnapshotModule.SnapshotModule_EpochNotMonotonic.selector);
        snapshot.rollEpoch(2, keccak256("PAST"));
    }

    function test_snapshotDonationSurvivesClaimAndJoinsNextEpoch() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 1e18);
        snapshot.notifyReward(100, keccak256("R1"));
        snapshot.finalizeCurrentEpoch(keccak256("C1"));
        reward.transfer(address(snapshot), 50);
        vm.prank(ALICE);
        assertEq(snapshot.claim(ALICE), 100);
        assertEq(snapshot.lastRewardBalance(), 0);
        snapshot.finalizeCurrentEpoch(keccak256("C2"));
        assertEq(snapshot.pending(ALICE), 50);
    }

    function test_snapshotBoundedClaimsAndPendingPagination() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 1e18);
        for (uint256 i = 0; i < 3; ++i) {
            snapshot.notifyReward(10, bytes32(i + 1));
            snapshot.finalizeCurrentEpoch(bytes32(i + 1));
        }
        (uint256 first, uint32 last) = snapshot.pendingRange(ALICE, 1, 2);
        assertEq(first, 20);
        assertEq(last, 2);
        vm.prank(ALICE);
        assertEq(snapshot.claimMax(ALICE, 2), 20);
        assertEq(snapshot.pending(ALICE), 10);
        vm.prank(ALICE);
        assertEq(snapshot.claim(ALICE), 10);
        vm.expectRevert(SnapshotModule.SnapshotModule_InvalidParam.selector);
        snapshot.claimMax(ALICE, 513);
    }

    function test_snapshotRewardReserveCannotBeSwept() public {
        SnapshotModule snapshot = _snapshot();
        snapshot.notifyReward(100, keccak256("R"));
        vm.expectRevert(SnapshotModule.SnapshotModule_InvalidParam.selector);
        snapshot.sweepERC20(address(reward), BOB, 100);
    }

    function test_snapshotDeficitCannotBecomePhantomRewards() public {
        SnapshotModule snapshot = _snapshot();
        share.mint(ALICE, 1e18);
        snapshot.notifyReward(100, keccak256("R"));
        reward.burn(address(snapshot), 50);
        vm.expectRevert(
            abi.encodeWithSelector(SnapshotModule.SnapshotModule_InsufficientRewards.selector, 100, 50)
        );
        snapshot.syncRewards(keccak256("DEFICIT"));
        reward.transfer(address(snapshot), 50);
        assertEq(snapshot.syncRewards(keccak256("RECAP")), 0);
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE"));
        assertEq(snapshot.pending(ALICE), 100);
    }

    function test_snapshotRejectsDeploymentAfterIssuance() public {
        share.mint(ALICE, 1e18);
        vm.expectRevert(SnapshotModule.SnapshotModule_InvalidParam.selector);
        new SnapshotModule(address(share), address(this), address(reward));
    }

    function test_accumulatorRejectsDeploymentAfterIssuance() public {
        share.mint(ALICE, 1e18);
        vm.expectRevert(YieldAccumulator.YieldAccumulator_InvalidParam.selector);
        new YieldAccumulator(address(share), address(this), address(reward));
    }

    function testFuzz_snapshotTotalClaimsNeverExceedEpochRewards(
        uint96 sharesA,
        uint96 sharesB,
        uint96 rewardSeed
    ) public {
        SnapshotModule snapshot = _snapshot();
        uint256 a = bound(uint256(sharesA), 1, 1e28);
        uint256 b = bound(uint256(sharesB), 1, 1e28);
        uint256 r = bound(uint256(rewardSeed), 1, 1e20);
        share.mint(ALICE, a);
        share.mint(BOB, b);
        snapshot.notifyReward(r, keccak256("REWARD"));
        snapshot.finalizeCurrentEpoch(keccak256("CLOSE"));
        vm.prank(ALICE);
        uint256 claimA = snapshot.claim(ALICE);
        vm.prank(BOB);
        uint256 claimB = snapshot.claim(BOB);
        assertLe(claimA + claimB, r);
        assertLe(r - claimA - claimB, 1);
    }
}
