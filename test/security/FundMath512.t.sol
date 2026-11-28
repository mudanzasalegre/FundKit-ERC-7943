// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;
import {Test} from "forge-std/Test.sol";
import {Math512} from "src/libraries/Math512.sol";

contract FundMath512Harness {
    function mulDiv(uint256 x, uint256 y, uint256 d) external pure returns (uint256) {
        return Math512.mulDiv(x, y, d);
    }
}

/// @notice Independent 128-bit schoolbook product checks the full-width floor inequality.
contract FundMath512Test is Test {
    FundMath512Harness harness = new FundMath512Harness();

    function testFuzz_fullWidthQuotientIsExactFloor(uint256 x, uint256 y, uint256 denominator) public view {
        (uint256 hi, uint256 lo) = _multiply128(x, y);
        uint256 d = denominator;
        // Choosing d>high(product) is precisely the condition that the quotient fits uint256.
        if (d <= hi) d = hi + 1;
        uint256 q = harness.mulDiv(x, y, d);
        (uint256 lowerHi, uint256 lowerLo) = _multiply128(q, d);
        assertTrue(lowerHi < hi || (lowerHi == hi && lowerLo <= lo), "q*d exceeds x*y");
        uint256 upperHi;
        uint256 upperLo;
        if (q == type(uint256).max) {
            upperHi = d;
            upperLo = 0;
        } else {
            (upperHi, upperLo) = _multiply128(q + 1, d);
        }
        assertTrue(upperHi > hi || (upperHi == hi && upperLo > lo), "(q+1)*d is not above x*y");
    }

    function testFuzz_smallProductMatchesNativeDivision(uint128 x, uint128 y, uint256 d) public view {
        if (d == 0) d = 1;
        assertEq(harness.mulDiv(x, y, d), uint256(x) * uint256(y) / d);
    }

    function test_maximumOperandsAndPowerOfTwoDenominator() public view {
        uint256 maximum = type(uint256).max;
        assertEq(harness.mulDiv(maximum, maximum, maximum), maximum);
        assertEq(harness.mulDiv(maximum, 1 << 128, 1 << 128), maximum);
        assertEq(harness.mulDiv(1 << 200, 1 << 100, 1 << 80), 1 << 220);
    }

    function test_zeroDenominatorAndOverflowRevert() public {
        vm.expectRevert(Math512.Math512_Overflow.selector);
        harness.mulDiv(1, 1, 0);
        vm.expectRevert(Math512.Math512_Overflow.selector);
        harness.mulDiv(type(uint256).max, type(uint256).max, 1);
    }

    function _multiply128(uint256 x, uint256 y) internal pure returns (uint256 hi, uint256 lo) {
        uint256 mask = type(uint128).max;
        uint256 xlo = x & mask;
        uint256 xhi = x >> 128;
        uint256 ylo = y & mask;
        uint256 yhi = y >> 128;
        unchecked {
            lo = xlo * ylo;
            uint256 crossA = xhi * ylo;
            uint256 crossB = xlo * yhi;
            hi = xhi * yhi + (crossA >> 128) + (crossB >> 128);
            uint256 old = lo;
            lo += crossA << 128;
            if (lo < old) ++hi;
            old = lo;
            lo += crossB << 128;
            if (lo < old) ++hi;
        }
    }
}
