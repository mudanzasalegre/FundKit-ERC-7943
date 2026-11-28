// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";

contract FailedManagerProbe {
    function shareToken() external pure returns (address) {
        revert();
    }
}

contract QueuedManagerProbe {
    function mode() external pure returns (uint8) {
        return 1;
    }
}

contract CanonicalManagerProbe {
    address public shareToken;

    function bind(address share) external {
        shareToken = share;
    }
}

contract GlamsterdamSafetyTest is Test {
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function _token(address initialManager) private returns (CompliantFundShare token) {
        CompliantFundShare.InitParams memory p;
        p.name = "Fork regression";
        p.symbol = "FORK";
        p.decimals = 18;
        p.owner = address(this);
        p.fundManager = initialManager;
        p.compliance = address(new ComplianceAllowAll());
        token = new CompliantFundShare(p);
    }

    function testFailedManagerProbeCannotAuthorizeReplacement() public {
        address old = address(new FailedManagerProbe());
        CompliantFundShare token = _token(old);
        vm.expectRevert(FundKitErrors.FundKit_InvalidMode.selector);
        token.setFundManager(BOB);
        assertEq(token.fundManager(), old);
    }

    function testCanonicalManagerBindingCannotBeBypassedWithLowGas() public {
        CanonicalManagerProbe old = new CanonicalManagerProbe();
        CompliantFundShare token = _token(address(old));
        old.bind(address(token));
        for (uint256 g = 30_000; g <= 250_000; g += 10_000) {
            (bool ok,) = address(token).call{gas: g}(abi.encodeCall(token.setFundManager, (BOB)));
            assertFalse(ok);
            assertEq(token.fundManager(), address(old));
        }
        vm.expectRevert(FundKitErrors.FundKit_InvalidMode.selector);
        token.setFundManager(BOB);
    }

    function testYieldCannotAttachWhenManagerModeProbeFails() public {
        CompliantFundShare token = _token(address(new FailedManagerProbe()));
        MockERC20 reward = new MockERC20("Reward", "RWD");
        YieldAccumulator yield = new YieldAccumulator(address(token), address(this), address(reward));
        vm.expectRevert(FundKitErrors.FundKit_InvalidMode.selector);
        token.setYieldModule(address(yield));
        assertEq(token.yieldModule(), address(0));
    }

    function testQueuedManagerCannotAttachYieldEvenUnderfunded() public {
        CompliantFundShare token = _token(address(new QueuedManagerProbe()));
        MockERC20 reward = new MockERC20("Reward", "RWD");
        YieldAccumulator yield = new YieldAccumulator(address(token), address(this), address(reward));
        for (uint256 g = 30_000; g <= 250_000; g += 10_000) {
            (bool ok,) =
                address(token).call{gas: g}(abi.encodeCall(token.setYieldModule, (address(yield))));
            assertFalse(ok);
            assertEq(token.yieldModule(), address(0));
        }
        vm.expectRevert(FundKitErrors.FundKit_InvalidMode.selector);
        token.setYieldModule(address(yield));
    }

    function testUnboundBootstrapAndSequentialCallsInSameTransaction() public {
        CompliantFundShare token = _token(address(0));
        token.setFundManager(address(this));
        token.mint(ALICE, 100);
        vm.prank(ALICE);
        token.transfer(BOB, 10);
        vm.prank(ALICE);
        token.transfer(BOB, 20);
        assertEq(token.balanceOf(BOB), 30);
        assertEq(token.totalSupply(), 100);
    }

    function testViewBudgetZeroFailsClosedAndCanBeRestored() public {
        CompliantFundShare token = _token(address(this));
        assertTrue(token.canSend(ALICE));
        token.setViewGasLimits(0, 0);
        assertFalse(token.canSend(ALICE));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
        token.setViewGasLimits(200_000, 160_000);
        assertTrue(token.canSend(ALICE));
    }

    function testReadOnlyProbeFailsClosedUnderLowGas() public {
        CompliantFundShare token = _token(address(this));
        for (uint256 g = 40_000; g <= 180_000; g += 20_000) {
            (bool ok, bytes memory data) =
                address(token).staticcall{gas: g}(abi.encodeCall(token.canSend, (ALICE)));
            assertTrue(ok);
            assertFalse(abi.decode(data, (bool)));
        }
        assertTrue(token.canSend(ALICE));
    }
}
