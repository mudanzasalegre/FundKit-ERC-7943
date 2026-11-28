// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {ComplianceReverter} from "../mocks/ComplianceMocks.sol";
import {FreezeReverter} from "../mocks/FreezeMocks.sol";

contract NoRevertViewsInvariantTest is Test {
    CompliantFundShare internal token;

    function setUp() public {
        ComplianceReverter cr = new ComplianceReverter();

        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share";
        p.symbol = "FSH";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0);
        p.fundManager = address(this);
        p.compliance = address(cr); // hostile: reverts
        p.freeze = address(0); // set after deploy
        p.forced = address(0);
        p.navOracle = address(0);
        p.custodyOracle = address(0);
        p.yieldModule = address(0);
        p.settlementQueue = address(0);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        // CompliantFundShare constructor currently takes 16 args (not InitParams).
        token = new CompliantFundShare(p);

        FreezeReverter fr = new FreezeReverter();
        token.setFreezeModule(address(fr));
    }

    function testFuzz_viewsNeverRevert(address a, address b, uint256 amount) public view {
        // If any of these revert, the fuzz test fails.
        token.canTransact(a);
        token.canSend(a);
        token.canReceive(a);
        token.getFrozenTokens(a);

        // amount==0 forces compliance staticcall path in canTransfer.
        token.canTransfer(a, b, 0);
        token.canTransfer(a, b, amount);
    }
}
