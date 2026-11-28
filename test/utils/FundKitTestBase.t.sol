// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";

import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {FreezeManager} from "src/control/FreezeManager.sol";

abstract contract FundKitTestBase is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    CompliantFundShare internal token;
    ComplianceAllowAll internal complianceAllow;
    FreezeManager internal freezeManager;

    function _deployCore() internal {
        complianceAllow = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share";
        p.symbol = "FSH";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0); // owner bypass
        p.fundManager = address(this); // this contract can mint/burn
        p.compliance = address(complianceAllow);
        p.freeze = address(0); // set after deploying freezeManager with core = token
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

        freezeManager = new FreezeManager(address(token), address(this));
        token.setFreezeModule(address(freezeManager));

        // pre-mint some balances for transfer/freeze tests
        token.mint(ALICE, 100);
    }
}
