// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @notice Full-precision multiplication followed by floor division.
library Math512 {
    error Math512_Overflow();

    function mulDiv(uint256 x, uint256 y, uint256 d) internal pure returns (uint256 z) {
        if (d == 0) revert Math512_Overflow();
        unchecked {
            uint256 p0;
            uint256 p1;
            assembly ("memory-safe") {
                let mm := mulmod(x, y, not(0))
                p0 := mul(x, y)
                p1 := sub(sub(mm, p0), lt(mm, p0))
            }

            if (p1 == 0) {
                return p0 / d;
            }

            // require p1 < d to fit in 256 after division
            if (p1 >= d) revert Math512_Overflow();

            // make division exact
            uint256 r = mulmod(x, y, d);
            assembly ("memory-safe") {
                p1 := sub(p1, gt(r, p0))
                p0 := sub(p0, r)
            }

            // factor powers of two out of d
            uint256 twos = d & (~d + 1);
            assembly ("memory-safe") {
                d := div(d, twos)
                p0 := div(p0, twos)
                twos := add(div(sub(0, twos), twos), 1)
            }

            p0 |= p1 * twos;

            // Inverse of odd d mod 2^256 via Newton-Raphson. XOR 2 is the intentional four-bit seed, NOT exponentiation.
            uint256 inv = (3 * d) ^ 2;
            inv *= 2 - d * inv;
            inv *= 2 - d * inv;
            inv *= 2 - d * inv;
            inv *= 2 - d * inv;
            inv *= 2 - d * inv;
            inv *= 2 - d * inv;

            z = p0 * inv;
        }
    }
}
