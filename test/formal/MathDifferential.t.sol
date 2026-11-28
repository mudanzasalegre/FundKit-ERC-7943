// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FundMath512Harness} from "../security/FundMath512.t.sol";
import {Math512} from "src/libraries/Math512.sol";

/// @notice Compare actual 512-bit assembly with independent Python integer division.
contract MathDifferentialTest is Test {
    FundMath512Harness private harness = new FundMath512Harness();

    function test_pythonReferenceFullWidthVectors() public {
        bytes memory data = vm.parseBytes(vm.readFile("test/formal/math512.hex"));
        assertEq(data.length, 425 * 160, "reference fixture count");
        uint256 successes;
        uint256 reverts;
        for (uint256 i; i < data.length; i += 160) {
            uint256 x;
            uint256 y;
            uint256 d;
            uint256 ok;
            uint256 q;
            assembly ("memory-safe") {
                let p := add(add(data, 32), i)
                x := mload(p)
                y := mload(add(p, 32))
                d := mload(add(p, 64))
                ok := mload(add(p, 96))
                q := mload(add(p, 128))
            }
            if (ok == 1) {
                assertEq(harness.mulDiv(x, y, d), q, "Python quotient mismatch");
                ++successes;
            } else {
                assertEq(ok, 0);
                vm.expectRevert(Math512.Math512_Overflow.selector);
                harness.mulDiv(x, y, d);
                ++reverts;
            }
        }
        assertGt(successes, 100);
        assertGt(reverts, 100);
        assertEq(successes + reverts, 425);
    }
}
