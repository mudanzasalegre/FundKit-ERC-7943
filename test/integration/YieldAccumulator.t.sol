// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
test/integration/YieldAccumulator.t.sol

Audit-grade integration tests for YieldAccumulator:
- notifyReward() distribution via accRewardPerShare (exact arithmetic cases)
- claim() / pending() correctness
- syncRewards() (direct transfer + accounting of deltas)
- edge cases:
  - totalSupply == 0 (undistributed carry)
  - 0 shares / 0 pending
  - transfer in-between reward epochs (realize sender, set receiver debt)
  - burn in-between (realize on old balance)
  - paused behavior
  - insufficient rewards safety check

We wire:
- CompliantFundShare (owner = this, fundManager = this) so this test can mint/burn
- ComplianceAllowAll
- YieldAccumulator as yield module (hooks from token)
- Reward token = MockERC20 (18 decimals)

Notes:
- YieldAccumulator assumes hooks are called AFTER balances/supply updates. CompliantFundShare does that.
- Amounts use 18 decimals. We pick values that avoid rounding ambiguity.
*/

import {Test} from "forge-std/Test.sol";

import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";

import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract YieldAccumulatorIntegrationTest is Test {
    function mode() external pure returns (uint8) {
        return 0;
    }

    // Mirror events for expectEmit
    event RewardsNotified(
        address indexed caller,
        uint256 added,
        uint256 undistributedCarried,
        uint256 newAccRewardPerShare,
        uint256 totalSupply,
        bytes32 ref
    );

    event RewardsSynced(
        address indexed caller, uint256 added, uint256 newAccRewardPerShare, uint256 totalSupply, bytes32 ref
    );

    event Claimed(address indexed account, address indexed to, uint256 amount);

    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    uint256 internal constant ONE = 1e36;

    ComplianceAllowAll internal compliance;
    CompliantFundShare internal share;

    MockERC20 internal reward;
    YieldAccumulator internal yield;

    function setUp() public {
        vm.label(ALICE, "ALICE");
        vm.label(BOB, "BOB");

        compliance = new ComplianceAllowAll();

        // Deploy share token with this contract as owner/admin and fundManager so we can mint/burn in tests.
        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share";
        p.symbol = "FSH";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0); // owner bypass
        p.fundManager = address(this); // test harness can mint/burn
        p.compliance = address(compliance);
        p.freeze = address(0);
        p.forced = address(0);
        p.navOracle = address(0);
        p.custodyOracle = address(0);
        p.yieldModule = address(0);
        p.settlementQueue = address(0);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        share = new CompliantFundShare(p);
        vm.label(address(share), "CompliantFundShare");

        // Reward token (18 decimals)
        reward = new MockERC20("Reward", "RWD");
        vm.label(address(reward), "RewardToken");

        // Yield module (owner=this, shareToken immutable = share, rewardToken = reward)
        yield = new YieldAccumulator(address(share), address(this), address(reward));
        vm.label(address(yield), "YieldAccumulator");

        // Wire yield module into share so hooks fire.
        share.setYieldModule(address(yield));

        // Fund & approvals for notifyReward() (pulls via transferFrom(msg.sender))
        reward.mint(address(this), 1_000_000 ether);
        reward.approve(address(yield), type(uint256).max);

        // Optional: label balances
        vm.label(address(this), "TEST_OWNER");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Core: notifyReward -> accRewardPerShare -> claim
    // ─────────────────────────────────────────────────────────────────────────────

    function test_notifyReward_singleHolder_claim_fullAmount() public {
        // Mint 100 shares to ALICE
        share.mint(ALICE, 100 ether);

        // Notify 50 rewards; supply=100 => acc += (50 * 1e18)/100 = 0.5e18
        vm.expectEmit(true, false, false, true, address(yield));
        emit RewardsNotified(
            address(this), 50 ether, 0, (50 ether * ONE) / (100 ether), 100 ether, bytes32("R1")
        );

        uint256 added = yield.notifyReward(50 ether, bytes32("R1"));
        assertEq(added, 50 ether, "added mismatch");

        // pending must be 50
        assertEq(yield.pending(ALICE), 50 ether, "pending mismatch");

        uint256 aliceBefore = reward.balanceOf(ALICE);

        vm.prank(ALICE);
        vm.expectEmit(true, true, false, true, address(yield));
        emit Claimed(ALICE, ALICE, 50 ether);
        uint256 claimed = yield.claim(ALICE);

        assertEq(claimed, 50 ether, "claimed mismatch");
        assertEq(reward.balanceOf(ALICE), aliceBefore + 50 ether, "reward not transferred");
        assertEq(yield.pending(ALICE), 0, "pending must be zero after claim");
    }

    function test_pending_is_zero_when_no_rewards_or_no_shares() public {
        assertEq(share.totalSupply(), 0, "supply must be 0");
        assertEq(yield.pending(ALICE), 0, "pending must be 0 with no shares");

        vm.prank(ALICE);
        uint256 claimed = yield.claim(ALICE);
        assertEq(claimed, 0, "claim with no shares should be 0");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Edge: totalSupply == 0 -> undistributed carry + later drip
    // ─────────────────────────────────────────────────────────────────────────────

    function test_notifyReward_withZeroSupply_goesToUndistributed_then_firstSupplyReceivesCarry() public {
        // No shares exist
        assertEq(share.totalSupply(), 0, "setup: supply must be 0");

        // Notify 100 rewards; should stay in undistributed, acc stays unchanged
        vm.expectEmit(true, false, false, true, address(yield));
        emit RewardsNotified(address(this), 100 ether, 0, 0, 0, bytes32("U1"));
        yield.notifyReward(100 ether, bytes32("U1"));

        assertEq(yield.undistributed(), 100 ether, "undistributed not recorded");
        assertEq(yield.accRewardPerShare(), 0, "acc should not change with zero supply");

        // Claim still returns 0 (no shares)
        vm.prank(ALICE);
        assertEq(yield.claim(ALICE), 0, "claim with no shares must be 0");

        // Explicit policy: zero-supply carry belongs to the first subsequently issued shares
        share.mint(ALICE, 100 ether);

        assertEq(yield.undistributed(), 0, "undistributed must be cleared after drip");
        assertEq(yield.accRewardPerShare(), (100 ether * ONE) / (100 ether), "acc must include dripped carry");
        assertEq(yield.pending(ALICE), 100 ether, "carry must remain claimable by first supply");

        // New rewards after supply exists should be claimable
        yield.notifyReward(50 ether, bytes32("U2"));
        assertEq(yield.pending(ALICE), 150 ether, "carry plus new rewards must be claimable");

        vm.prank(ALICE);
        assertEq(yield.claim(ALICE), 150 ether, "claim mismatch");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Transfers: realize sender, set receiver debt; pro-rata across epochs
    // ─────────────────────────────────────────────────────────────────────────────

    function test_transfer_between_epochs_realizes_sender_and_updates_receiver_debt() public {
        // ALICE: 100 shares
        share.mint(ALICE, 100 ether);

        // Reward epoch 1: 100
        yield.notifyReward(100 ether, bytes32("E1"));
        assertEq(yield.pending(ALICE), 100 ether, "pending after E1");

        // Transfer 40 shares from ALICE -> BOB
        vm.prank(ALICE);
        share.transfer(BOB, 40 ether);

        // After transfer:
        // - ALICE accrued realized: 100
        // - ALICE now has 60 shares, but debt updated; pending should still be 100 (no new rewards)
        // - BOB should have 0 pending (debt set to current acc)
        assertEq(yield.pending(ALICE), 100 ether, "ALICE pending after transfer");
        assertEq(yield.pending(BOB), 0, "BOB pending after transfer");

        // ALICE claims 100
        uint256 aliceBefore = reward.balanceOf(ALICE);
        vm.prank(ALICE);
        uint256 claimedA = yield.claim(ALICE);
        assertEq(claimedA, 100 ether, "ALICE claimed mismatch");
        assertEq(reward.balanceOf(ALICE), aliceBefore + 100 ether, "ALICE reward mismatch");

        // BOB still 0
        vm.prank(BOB);
        assertEq(yield.claim(BOB), 0, "BOB claim must be 0");
    }

    function test_twoHolders_proRata_across_twoRewardEpochs_with_midTransfer() public {
        // Mint 100 to ALICE
        share.mint(ALICE, 100 ether);

        // Epoch 1: reward 100 -> acc = 1e18; ALICE pending = 100
        yield.notifyReward(100 ether, bytes32("R1"));

        // Transfer 40 to BOB (realizes ALICE 100, sets BOB debt at acc=1e18)
        vm.prank(ALICE);
        share.transfer(BOB, 40 ether);

        // Epoch 2: reward 100 -> supply=100 => acc increases by 1e18 (now 2e18)
        yield.notifyReward(100 ether, bytes32("R2"));

        // Expectations:
        // - ALICE: realized 100 + (60 shares * 1e18) = 60 => 160 total
        // - BOB: (40 shares * 1e18) = 40
        assertEq(yield.pending(ALICE), 160 ether, "ALICE pending mismatch");
        assertEq(yield.pending(BOB), 40 ether, "BOB pending mismatch");

        uint256 aliceBefore = reward.balanceOf(ALICE);
        uint256 bobBefore = reward.balanceOf(BOB);

        vm.prank(ALICE);
        assertEq(yield.claim(ALICE), 160 ether, "ALICE claim mismatch");
        vm.prank(BOB);
        assertEq(yield.claim(BOB), 40 ether, "BOB claim mismatch");

        assertEq(reward.balanceOf(ALICE), aliceBefore + 160 ether, "ALICE reward balance mismatch");
        assertEq(reward.balanceOf(BOB), bobBefore + 40 ether, "BOB reward balance mismatch");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Burn: realize on old balance even if shares are burned
    // ─────────────────────────────────────────────────────────────────────────────

    function test_burn_realizes_rewards_for_burned_shares_before_updating_debt() public {
        share.mint(ALICE, 100 ether);

        // Reward 100 -> ALICE pending 100
        yield.notifyReward(100 ether, bytes32("B1"));
        assertEq(yield.pending(ALICE), 100 ether, "pending before burn");

        // Burn 40 shares from ALICE (called by fundManager = this contract)
        share.burn(ALICE, 40 ether);

        // ALICE should still be able to claim the full 100 earned before burn.
        assertEq(yield.pending(ALICE), 100 ether, "pending after burn must include pre-burn rewards");

        vm.prank(ALICE);
        assertEq(yield.claim(ALICE), 100 ether, "claim mismatch after burn");

        // After claim, pending should be zero
        assertEq(yield.pending(ALICE), 0, "pending must be zero after claim");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // syncRewards: account direct transfers (delta from lastRewardBalance)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_syncRewards_accounts_directTransfer_deltas() public {
        share.mint(ALICE, 100 ether);

        // Direct transfer 50 reward tokens to module (bypasses notifyReward)
        reward.transfer(address(yield), 50 ether);

        vm.expectEmit(true, false, false, true, address(yield));
        emit RewardsSynced(address(this), 50 ether, (50 ether * ONE) / (100 ether), 100 ether, bytes32("S1"));

        uint256 added = yield.syncRewards(bytes32("S1"));
        assertEq(added, 50 ether, "sync added mismatch");
        assertEq(yield.pending(ALICE), 50 ether, "pending mismatch after sync");

        vm.prank(ALICE);
        assertEq(yield.claim(ALICE), 50 ether, "claim mismatch");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Paused behavior
    // ─────────────────────────────────────────────────────────────────────────────

    function test_paused_reverts_claim_notify_sync() public {
        share.mint(ALICE, 100 ether);
        yield.notifyReward(10 ether, bytes32("P0"));

        yield.setPaused(true);

        vm.prank(ALICE);
        vm.expectRevert(YieldAccumulator.YieldAccumulator_Paused.selector);
        yield.claim(ALICE);

        vm.expectRevert(YieldAccumulator.YieldAccumulator_Paused.selector);
        yield.notifyReward(1 ether, bytes32("P1"));

        vm.expectRevert(YieldAccumulator.YieldAccumulator_Paused.selector);
        yield.syncRewards(bytes32("P2"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Safety: insufficient rewards guard
    // ─────────────────────────────────────────────────────────────────────────────

    function test_claim_reverts_if_reward_balance_insufficient() public {
        share.mint(ALICE, 100 ether);

        // Create claimable rewards
        yield.notifyReward(100 ether, bytes32("I1"));
        assertEq(yield.pending(ALICE), 100 ether, "pending mismatch");

        // Drain reward token from module (owner-only sweep)
        uint256 moduleBal = reward.balanceOf(address(yield));
        vm.expectRevert(YieldAccumulator.YieldAccumulator_InvalidParam.selector);
        yield.sweepERC20(address(reward), address(this), moduleBal);
        reward.burn(address(yield), moduleBal);
        assertEq(reward.balanceOf(address(yield)), 0, "module should be drained");

        vm.prank(ALICE);
        vm.expectRevert(
            abi.encodeWithSelector(
                YieldAccumulator.YieldAccumulator_InsufficientRewards.selector, 100 ether, 0
            )
        );
        yield.claim(ALICE);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Input validation / authorization basics
    // ─────────────────────────────────────────────────────────────────────────────

    function test_notifyReward_reverts_on_zero_amount() public {
        vm.expectRevert(YieldAccumulator.YieldAccumulator_InvalidParam.selector);
        yield.notifyReward(0, bytes32("Z"));
    }

    function test_hooks_cannot_be_called_by_nonShareToken() public {
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        yield.onTransfer(ALICE, BOB, 1);

        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        yield.onMint(ALICE, 1);

        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        yield.onBurn(ALICE, 1);
    }
}
