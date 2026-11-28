// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {AccountingAsset} from "../security/FundAccountingSecurity.t.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";

/// @notice Independent reference holds each investor's entire earned scaled numerator.
/// It never uses production indices, debt, account carry or Math512.
contract YieldDifferentialTest is Test {
    uint256 private constant SCALE = 1e36;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    function mode() external pure returns (uint8) { return 0; }

    function testFuzz_exactRewardFractionsThroughTransferAndClaim(uint96 aSeed, uint96 bSeed, uint64 rSeed, uint64 secondSeed, uint96 moveSeed) public {
        CompliantFundShare.InitParams memory p;
        p.name = "Yield reference";
        p.symbol = "YREF";
        p.decimals = 18;
        p.owner = address(this);
        p.fundManager = address(this);
        p.compliance = address(new ComplianceAllowAll());
        CompliantFundShare share = new CompliantFundShare(p);
        AccountingAsset reward = new AccountingAsset(6);
        YieldAccumulator y = new YieldAccumulator(address(share), address(this), address(reward));
        share.setYieldModule(address(y));
        uint256 a = bound(uint256(aSeed), 1, 1e24);
        uint256 b = bound(uint256(bSeed), 1, 1e24);
        uint256 r = bound(uint256(rSeed), 1, 1e12);
        uint256 r2 = bound(uint256(secondSeed), 1, 1e12);
        uint256 move = bound(uint256(moveSeed), 0, a);
        share.mint(ALICE, a);
        share.mint(BOB, b);
        reward.mint(address(this), r + r2);
        reward.approve(address(y), type(uint256).max);
        y.notifyReward(r, keccak256("FIRST"));
        uint256 inc = r * SCALE / (a + b);
        uint256 carry = r * SCALE % (a + b);
        uint256 numA = a * inc;
        uint256 numB = b * inc;
        assertEq(y.pending(ALICE), numA / SCALE);
        assertEq(y.pending(BOB), numB / SCALE);
        vm.prank(ALICE);
        uint256 paidA = y.claim(ALICE);
        assertEq(paidA, numA / SCALE);
        numA %= SCALE;
        vm.prank(ALICE);
        share.transfer(BOB, move);
        assertEq(y.pending(ALICE), numA / SCALE);
        assertEq(y.pending(BOB), numB / SCALE);
        y.notifyReward(r2, keccak256("SECOND"));
        uint256 numerator = r2 * SCALE + carry;
        inc = numerator / (a + b);
        carry = numerator % (a + b);
        numA += (a - move) * inc;
        numB += (b + move) * inc;
        assertEq(y.globalRewardRemainder(), carry);
        assertEq(y.pending(ALICE), numA / SCALE);
        assertEq(y.pending(BOB), numB / SCALE);
        vm.prank(ALICE);
        uint256 paidA2 = y.claim(ALICE);
        vm.prank(BOB);
        uint256 paidB = y.claim(BOB);
        assertEq(paidA2, numA / SCALE);
        assertEq(paidB, numB / SCALE);
        assertEq(y.rewardRemainder(ALICE), numA % SCALE);
        assertEq(y.rewardRemainder(BOB), numB % SCALE);
        uint256 remaining = r + r2 - paidA - paidA2 - paidB;
        assertEq(reward.balanceOf(address(y)), remaining);
        assertEq(y.lastRewardBalance(), remaining);
        assertEq(remaining * SCALE, numA % SCALE + numB % SCALE + carry);
    }
}
