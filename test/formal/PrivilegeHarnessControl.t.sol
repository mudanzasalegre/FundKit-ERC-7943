// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {NoPrivilegeEscalationHandler} from "../invariant/NoPrivilegeEscalation.t.sol";

contract DeliberatelyPermissiveTarget {
    uint256 public writes;
    function restricted() external { ++writes; }
    function denied() external pure { revert("denied"); }
}

contract PrivilegeHarnessControl is NoPrivilegeEscalationHandler {
    constructor(Init memory init) NoPrivilegeEscalationHandler(init) {}
    function probe(address caller, address target, bytes memory data) external {
        _callMustRevert(caller, target, "negative-control", data);
    }
}

/// @notice Ensure a test harness detects a known violation rather than reverting it away.
contract PrivilegeHarnessControlTest is Test {
    function test_deliberatelyPermissiveTargetLeavesViolationEvidence() public {
        NoPrivilegeEscalationHandler.Init memory init;
        init.attackers = new address[](1);
        init.attackers[0] = address(0xA11CE);
        PrivilegeHarnessControl control = new PrivilegeHarnessControl(init);
        DeliberatelyPermissiveTarget target = new DeliberatelyPermissiveTarget();
        control.probe(init.attackers[0], address(target), abi.encodeCall(target.denied, ()));
        assertEq(control.attempts(), 1);
        assertEq(control.violations(), 0);
        control.probe(init.attackers[0], address(target), abi.encodeCall(target.restricted, ()));
        assertEq(control.attempts(), 2);
        assertEq(target.writes(), 1);
        assertEq(control.violations(), 1);
        assertEq(control.lastViolator(), init.attackers[0]);
    }
}
