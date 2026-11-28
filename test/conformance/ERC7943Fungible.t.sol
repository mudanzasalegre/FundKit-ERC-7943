// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTestBase} from "../utils/FundKitTestBase.t.sol";
import {CompliantFundShare, IERC7943Fungible, IERC165} from "src/core/CompliantFundShare.sol";

import {ComplianceReverter, ComplianceGasBomb} from "../mocks/ComplianceMocks.sol";
import {FreezeReverter, FreezeGasBomb} from "../mocks/FreezeMocks.sol";

contract ERC7943FungibleConformanceTest is FundKitTestBase {
    function setUp() public {
        _deployCore();
    }

    function test_supportsInterface() public view {
        // ERC-165 + ERC-7943 fungible
        assertTrue(token.supportsInterface(type(IERC165).interfaceId));
        assertEq(type(IERC7943Fungible).interfaceId, bytes4(0x3edbb4c4));
        assertTrue(token.supportsInterface(type(IERC7943Fungible).interfaceId));
        assertTrue(token.supportsInterface(0x29388973));
        assertFalse(token.supportsInterface(0xffffffff));
    }

    function test_pauseTransfers_views_failClosed() public {
        token.pauseTransfers(true);

        // MUST: canTransfer returns false when paused (no revert).
        assertFalse(token.canTransfer(ALICE, BOB, 0));
        assertFalse(token.canTransfer(ALICE, BOB, 1));

        // SHOULD: canTransact returns false when transfers paused (recommended; implemented here).
        assertFalse(token.canTransact(ALICE));
        assertTrue(token.canSend(ALICE));
        assertTrue(token.canReceive(BOB));
    }

    function test_views_neverRevert_whenComplianceReverts() public {
        ComplianceReverter cr = new ComplianceReverter();
        token.setComplianceModule(address(cr));

        assertFalse(token.canTransact(ALICE));
        assertFalse(token.canTransfer(ALICE, BOB, 0));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
    }

    function test_views_neverRevert_whenComplianceOOG() public {
        ComplianceGasBomb cb = new ComplianceGasBomb();
        token.setComplianceModule(address(cb));

        // Even if the compliance consumes all stipend gas, token views must not revert.
        assertFalse(token.canTransact(ALICE));
        assertFalse(token.canTransfer(ALICE, BOB, 0));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
    }

    function test_getFrozenTokens_neverRevert_whenFreezeReverts() public {
        FreezeReverter fr = new FreezeReverter();
        token.setFreezeModule(address(fr));

        assertEq(token.getFrozenTokens(ALICE), token.balanceOf(ALICE));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
    }

    function test_getFrozenTokens_neverRevert_whenFreezeOOG() public {
        FreezeGasBomb fg = new FreezeGasBomb();
        token.setFreezeModule(address(fg));

        assertEq(token.getFrozenTokens(ALICE), token.balanceOf(ALICE));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
    }

    function test_amountGtUnfrozen_mustFailTransferAndcanTransfer() public {
        token.setFrozenTokens(ALICE, 90); // ALICE has 100, so unfrozen = 10

        assertFalse(token.canTransfer(ALICE, BOB, 20));

        vm.startPrank(ALICE);
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC7943Fungible.ERC7943InsufficientUnfrozenBalance.selector, ALICE, 20, 10
            )
        );
        token.transfer(BOB, 20);
        vm.stopPrank();
    }

    function test_setFrozenTokens_emitsFrozen_andUpdatesView() public {
        vm.expectEmit(true, false, false, true, address(token));
        emit IERC7943Fungible.Frozen(ALICE, 42);
        token.setFrozenTokens(ALICE, 42);

        assertEq(token.getFrozenTokens(ALICE), 42);
    }

    function test_forcedTransfer_emits_events_and_unfreezes_if_needed() public {
        token.setFrozenTokens(ALICE, 90); // unfrozen=10, force 20 => unfreeze 10 => newFrozen=80

        // expect Frozen(from,newFrozen) BEFORE Transfer, per implementation.
        vm.expectEmit(true, false, false, true, address(token));
        emit IERC7943Fungible.Frozen(ALICE, 80);

        vm.expectEmit(true, true, false, true, address(token));
        emit CompliantFundShare.Transfer(ALICE, BOB, 20);

        vm.expectEmit(true, true, false, true, address(token));
        emit IERC7943Fungible.ForcedTransfer(ALICE, BOB, 20);

        token.forcedTransfer(ALICE, BOB, 20);

        assertEq(token.balanceOf(ALICE), 80);
        assertEq(token.balanceOf(BOB), 20);
        assertEq(token.getFrozenTokens(ALICE), 80);
    }
}
