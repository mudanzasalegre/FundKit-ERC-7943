// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTestBase} from "../utils/FundKitTestBase.t.sol";
import {ForcedTransferController} from "src/control/ForcedTransferController.sol";
import {MultisigGuardian} from "src/governance/MultisigGuardian.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";

contract ForcedTransferFinalHardeningTest is FundKitTestBase {
    address private constant SIGNER_A = address(0xA012);
    address private constant SIGNER_B = address(0xB012);
    MultisigGuardian private first;
    MultisigGuardian private second;
    ForcedTransferController private controller;

    function setUp() public {
        _deployCore();
        address[] memory signers = new address[](2);
        signers[0] = SIGNER_A;
        signers[1] = SIGNER_B;
        first = new MultisigGuardian(signers, 2);
        second = new MultisigGuardian(signers, 2);
        controller = new ForcedTransferController(address(token), address(this), address(first), true);
        token.setForcedTransferModule(address(controller));
        _authorize(first);
        _authorize(second);
    }

    function _approve(MultisigGuardian g, bytes32 op) private {
        vm.prank(SIGNER_A);
        g.approve(op);
        vm.prank(SIGNER_B);
        g.approve(op);
    }

    function _authorize(MultisigGuardian g) private {
        bytes memory data = abi.encodeCall(g.setConsumer, (address(controller), true));
        bytes32 salt = keccak256("CONSUMER");
        _approve(g, g.hashCall(address(g), 0, data, 0, salt));
        g.execute(address(g), 0, data, 0, salt);
    }

    function test_guardianRoundTripCannotResurrectApprovedForcedTransfer() public {
        bytes32 stale = controller.operationHash(ALICE, BOB, 10);
        _approve(first, stale);
        controller.setGuardian(address(second));
        controller.setGuardian(address(first));
        assertEq(controller.nonce(), 2);
        assertTrue(first.isApproved(stale));
        assertNotEq(controller.operationHash(ALICE, BOB, 10), stale);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.forcedTransfer(ALICE, BOB, 10);
        assertEq(controller.nonce(), 2);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(BOB), 0);
        _approve(first, controller.operationHash(ALICE, BOB, 10));
        assertTrue(token.forcedTransfer(ALICE, BOB, 10));
        assertEq(token.balanceOf(ALICE), 90);
        assertEq(token.balanceOf(BOB), 10);
        assertEq(controller.nonce(), 3);
    }

    function test_dualControlToggleCannotResurrectApproval() public {
        bytes32 stale = controller.operationHash(ALICE, BOB, 10);
        _approve(first, stale);
        controller.setRequireGuardianApproval(false);
        controller.setRequireGuardianApproval(true);
        assertEq(controller.nonce(), 2);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.forcedTransfer(ALICE, BOB, 10);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(controller.nonce(), 2);
        _approve(first, controller.operationHash(ALICE, BOB, 10));
        assertTrue(token.forcedTransfer(ALICE, BOB, 10));
    }

    function test_noopConfigurationPreservesAuthorizationAndUnauthorizedChangesFail() public {
        bytes32 op = controller.operationHash(ALICE, BOB, 10);
        _approve(first, op);
        controller.setGuardian(address(first));
        controller.setRequireGuardianApproval(true);
        assertEq(controller.nonce(), 0);
        assertEq(controller.operationHash(ALICE, BOB, 10), op);
        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        controller.setGuardian(address(second));
        vm.prank(BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        controller.setRequireGuardianApproval(false);
        assertTrue(token.forcedTransfer(ALICE, BOB, 10));
        assertFalse(first.isApproved(op));
    }

    function test_zeroGuardianFailsClosedWhenDualApprovalRequired() public {
        controller.setGuardian(address(0));
        assertEq(controller.nonce(), 1);
        vm.expectRevert(FundKitErrors.FundKit_InvalidModule.selector);
        token.forcedTransfer(ALICE, BOB, 10);
        assertEq(controller.nonce(), 1);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(BOB), 0);
        controller.setRequireGuardianApproval(false);
        assertTrue(token.forcedTransfer(ALICE, BOB, 10));
        assertEq(controller.nonce(), 3);
        assertEq(token.balanceOf(ALICE), 90);
        assertEq(token.balanceOf(BOB), 10);
    }

    function testFuzz_rotationPreservesSupplyAndFailedAttemptIsAtomic(uint96 rawAmount) public {
        uint256 amount = bound(rawAmount, 1, 100);
        bytes32 stale = controller.operationHash(ALICE, BOB, amount);
        _approve(first, stale);
        controller.setGuardian(address(second));
        _approve(second, stale);
        uint256 supply = token.totalSupply();
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.forcedTransfer(ALICE, BOB, amount);
        assertEq(controller.nonce(), 1);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(BOB), 0);
        assertEq(token.totalSupply(), supply);
        bytes32 current = controller.operationHash(ALICE, BOB, amount);
        _approve(second, current);
        assertTrue(token.forcedTransfer(ALICE, BOB, amount));
        assertEq(token.totalSupply(), supply);
        assertEq(token.balanceOf(ALICE), 100 - amount);
        assertEq(token.balanceOf(BOB), amount);
        assertFalse(second.isApproved(current));
    }
}
