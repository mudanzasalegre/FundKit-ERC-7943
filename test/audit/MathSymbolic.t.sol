// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math512} from "src/libraries/Math512.sol";
interface AuditVm { function assume(bool) external; }

/// @dev Symbolic tests exercise the actual compiled Math512 code, not a copy.
/// Expected normal returns are checked through STATICCALL so an unexpected revert is a failure.
contract MathSymbolicTest {
    function evaluate(uint256 x, uint256 y, uint256 d) external pure returns (uint256) {
        return Math512.mulDiv(x, y, d);
    }
    function _expect(uint256 x, uint256 y, uint256 d, uint256 expected) internal view {
        (bool ok, bytes memory result) = address(this).staticcall(abi.encodeCall(this.evaluate, (x,y,d)));
        assert(ok && result.length == 32);
        assert(abi.decode(result,(uint256)) == expected);
    }
    function check_zeroProduct(uint256 x, uint128 denominator) public view {
        // Fixed nonzero denominator by construction, so the assumption cannot be vacuous.
        _expect(x, 0, uint256(denominator) + 1, 0);
    }
    function check_exactPowerOfTwo(uint128 x) public view {
        // Full-width intermediate for x >= 2^64; division result always fits.
        _expect(uint256(x), uint256(1) << 192, uint256(1) << 192, uint256(x));
    }
    function check_feeQuarter(uint32 assets) public view {
        // Bytecode equivalence; FIN-05 proves this expression equals floor(assets/4).
        _expect(assets,2500,10_000,uint256(assets)*2500/10_000);
    }
    function check_feeFullRate(uint32 assets) public view {
        // FIN-06 separately proves this expression equals assets without overflow.
        _expect(assets,10_000,10_000,uint256(assets)*10_000/10_000);
    }
    function check_zeroDenominator(uint64 x, uint64 y) public view {
        (bool ok,) = address(this).staticcall(abi.encodeCall(this.evaluate,(uint256(x),uint256(y),0)));
        assert(!ok);
    }
    function check_fullWidthIdentity(uint256 x) public view {
        _expect(x,1,1,x);
    }
    function check_highLimbFloor(uint64 tail) public view {
        uint256 x = (uint256(1)<<255) | uint256(tail);
        // x*2 needs a high limb; division by four must round down exactly.
        _expect(x,2,4,x>>1);
    }
    function check_highLimbOverflow(uint64 tail) public view {
        uint256 x = (uint256(1)<<255) | uint256(tail);
        (bool ok,) = address(this).staticcall(abi.encodeCall(this.evaluate,(x,2,1)));
        assert(!ok);
    }
    function check_highLimbExactThree(uint8 tail) public view {
        uint256 x = (uint256(1)<<255) | uint256(tail);
        _expect(x,3,3,x);
    }
    function check_highLimbFloorThree(uint8 tail) public view {
        uint256 x = (uint256(1)<<255) | uint256(tail);
        // 2^256 = 3 * (MAX / 3) + 1. The tail expression is bounded.
        _expect(x,2,3,type(uint256).max/3 + (2*uint256(tail)+1)/3);
    }
    // Concrete endpoints ensure the positive harness exercises nonempty input domains.
    function test_symbolicHarnessConcreteWitnesses() public view {
        check_fullWidthIdentity(type(uint256).max);
        check_highLimbFloor(1);
        check_highLimbFloor(type(uint64).max);
        check_highLimbOverflow(0);
        check_highLimbOverflow(type(uint64).max);
        check_highLimbExactThree(0); check_highLimbExactThree(255);
        check_highLimbFloorThree(0); check_highLimbFloorThree(255);
        _expect(type(uint128).max,uint256(1)<<192,uint256(1)<<192,type(uint128).max);
        _expect(type(uint256).max,0,1,0);
        _expect(100,2500,10_000,25);
        uint32[6] memory assets = [uint32(0),1,3,4,100,type(uint32).max];
        for (uint256 i; i < assets.length; ++i) {
            _expect(assets[i],2500,10_000,uint256(assets[i])/4);
            _expect(assets[i],10_000,10_000,assets[i]);
        }
        (bool ok,) = address(this).staticcall(abi.encodeCall(this.evaluate,(1,1,0)));
        assert(!ok);
    }
}

/// @dev Original direct identities remain available for solver investigation.
/// They timed out in rc.2; required certification composes bytecode equivalence
/// above with FIN-05/FIN-06 instead of treating these timeouts as proofs.
contract MathSymbolicFixedFeeExploratory {
    function evaluate(uint256 x, uint256 y, uint256 d) external pure returns (uint256) {
        return Math512.mulDiv(x,y,d);
    }
    function _expect(uint256 x,uint256 y,uint256 d,uint256 expected) internal view {
        (bool ok,bytes memory result)=address(this).staticcall(abi.encodeCall(this.evaluate,(x,y,d)));
        assert(ok && result.length == 32);
        assert(abi.decode(result,(uint256)) == expected);
    }
    function check_feeQuarterIdentity(uint32 assets) public view {
        _expect(assets,2500,10_000,uint256(assets)/4);
    }
    function check_feeFullRateIdentity(uint32 assets) public view {
        _expect(assets,10_000,10_000,uint256(assets));
    }
}
contract MathSymbolicNegativeControl {
    // Deliberately false, only executed by the separate symbolic negative-control command.
    function check_falseClaim(uint8 x) public pure { assert(x == 0); }
}

/// @dev Exploratory wider domain; retained separately because the assertion solver
/// timed out on both symbolic operands in the initial 2.6 run (46166832913).
/// This property is not certified by the required bounded symbolic campaign.
contract MathSymbolicBroadFee {
    AuditVm private constant vm = AuditVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    function evaluate(uint256 x, uint256 y, uint256 d) external pure returns (uint256) {
        return Math512.mulDiv(x,y,d);
    }
    function _expect(uint256 x,uint256 y,uint256 d,uint256 expected) internal view {
        (bool ok,bytes memory result)=address(this).staticcall(abi.encodeCall(this.evaluate,(x,y,d)));
        assert(ok && result.length == 32);
        assert(abi.decode(result,(uint256)) == expected);
    }
    // Bytecode equivalence over the original domain. The inequality is discharged by
    // FIN-01-fee-bounded using exact integer multiplication and Euclidean division.
    function check_feeEquivalence(uint32 assets, uint16 bps) public {
        vm.assume(bps <= 10_000);
        _expect(assets,bps,10_000,uint256(assets)*uint256(bps)/10_000);
    }
    function test_feeEquivalenceWitnesses() public {
        check_feeEquivalence(0,0);
        check_feeEquivalence(type(uint32).max,10_000);
        check_feeEquivalence(type(uint32).max,9_999);
    }
    // Retained monolithic exploratory check, including its expensive nonlinear inequality.
    function check_boundedFee(uint32 assets, uint16 bps) public {
        vm.assume(bps <= 10_000);
        uint256 expected = uint256(assets)*uint256(bps)/10_000;
        _expect(assets,bps,10_000,expected);
        assert(expected <= uint256(assets));
    }
}
