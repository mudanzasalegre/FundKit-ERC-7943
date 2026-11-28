// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {ComplianceModule} from "src/compliance/ComplianceModule.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

import {ComplianceAllowAll} from "test/mocks/ComplianceMocks.sol";

contract PolicyEngineConformanceTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA12);

    // Identity flags (MUST match ComplianceModule.sol)
    uint32 internal constant FLAG_ALLOWLISTED = 1 << 0;
    uint32 internal constant FLAG_BLOCKLISTED = 1 << 1;
    uint32 internal constant FLAG_SANCTIONED = 1 << 2;

    // NOTE: In some Solidity versions/scopes, custom errors declared in inherited
    // interfaces are not addressable as `CompliantFundShare.ErrorName.selector`.
    // Using the canonical ABI signature keeps this test stable and portable.
    bytes4 internal constant ERR_ERC7943_CANNOT_TRANSFER =
        bytes4(keccak256("ERC7943CannotTransfer(address,address,uint256)"));

    CompliantFundShare internal token;
    ComplianceModule internal compliance;

    function setUp() public {
        // 1) Token needs a non-zero compliance at deploy time (required module),
        //    so we boot with an allow-all mock and swap afterwards.
        ComplianceAllowAll allowAll = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p = CompliantFundShare.InitParams({
            name: "Fund Share",
            symbol: "FSH",
            decimals: 18,
            owner: address(this),
            roleManager: address(0),
            fundManager: address(this),
            compliance: address(allowAll),
            freeze: address(0),
            forced: address(0),
            navOracle: address(0),
            custodyOracle: address(0),
            yieldModule: address(0),
            settlementQueue: address(0),
            proofRegistry: address(0),
            documentRegistry: address(0),
            guardian: address(0)
        });

        token = new CompliantFundShare(p);

        // 2) Give some balances for transfer-based tests.
        //    We mint while AllowAll compliance is still wired, then swap in the
        //    policy engine. This avoids setUp reverting when policy defaults deny
        //    canTransact() for unconfigured identities.
        token.mint(ALICE, 1_000 ether);
        token.mint(BOB, 0);
        token.mint(CAROL, 0);

        // 3) Deploy the real compliance module wired to the token and swap it in.
        compliance = new ComplianceModule(address(this), address(token));
        token.setComplianceModule(address(compliance));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _packIdentity(uint16 jurisdiction, uint8 tier, uint32 flags, uint40 expiry)
        internal
        pure
        returns (uint256)
    {
        // Layout must match ComplianceModule._decodeIdentity():
        // bits 0..15   jurisdiction (uint16)
        // bits 16..23  tier (uint8)
        // bits 24..55  flags (uint32)
        // bits 56..95  expiry (uint40)
        return
            uint256(jurisdiction) | (uint256(tier) << 16) | (uint256(flags) << 24) | (uint256(expiry) << 56);
    }

    function _setId(address a, uint16 j, uint8 tier, uint32 flags, uint40 expiry) internal {
        compliance.setIdentityPacked(a, _packIdentity(j, tier, flags, expiry));
    }

    function _policy(
        bool enforceAllowlist,
        bool enforceExpiry,
        bool enforceJurisdictionBlocklist,
        bool enforceHoldingCaps,
        bool enforceDailyOutCaps,
        bool enforceLockupOnboard,
        bool enforceLockupMint,
        bool countForcedInDailyCap,
        uint64 lockupFromOnboardSeconds,
        uint64 lockupFromMintSeconds
    ) internal pure returns (uint256 p) {
        // Must match ComplianceModule.setPolicy packing:
        // bit0 allowlist
        // bit1 expiry
        // bit2 jurisdiction blocklist
        // bit3 holding caps
        // bit4 daily out caps
        // bit5 lockup onboard
        // bit6 lockup mint
        // bit7 count forced in daily cap
        if (enforceAllowlist) p |= (uint256(1) << 0);
        if (enforceExpiry) p |= (uint256(1) << 1);
        if (enforceJurisdictionBlocklist) p |= (uint256(1) << 2);
        if (enforceHoldingCaps) p |= (uint256(1) << 3);
        if (enforceDailyOutCaps) p |= (uint256(1) << 4);
        if (enforceLockupOnboard) p |= (uint256(1) << 5);
        if (enforceLockupMint) p |= (uint256(1) << 6);
        if (countForcedInDailyCap) p |= (uint256(1) << 7);

        // bits 8..71   lockupFromOnboardSeconds (uint64)
        // bits 72..135 lockupFromMintSeconds    (uint64)
        p |= (uint256(lockupFromOnboardSeconds) << 8);
        p |= (uint256(lockupFromMintSeconds) << 72);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Tests
    // ─────────────────────────────────────────────────────────────────────────────

    function test_policy_allowlist_required_semantics() public {
        compliance.setPolicy(
            _policy(
                true, // allowlist
                false, // expiry
                false, // jurisdiction blocklist
                false, // holding
                false, // daily
                false, // lockup onboard
                false, // lockup mint
                false, // count forced
                0,
                0
            )
        );

        _setId(ALICE, 1, 1, 0, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        assertEq(compliance.canTransact(ALICE), false, "ALICE must be blocked (not allowlisted)");
        assertEq(compliance.canTransact(BOB), true, "BOB must be allowed (allowlisted)");
    }

    function test_policy_expiry_required_blocks_expired() public {
        // Forge starts with vm.getBlockTimestamp() == 1 by default. The compliance module
        // treats expiry==0 as "no expiry", so we warp to ensure our "past" value
        // is non-zero and therefore actually considered expired.
        vm.warp(1 days + 1);

        compliance.setPolicy(
            _policy(
                false, // allowlist
                true, // expiry
                false, // jurisdiction
                false, // holding
                false, // daily
                false, // lockup onboard
                false, // lockup mint
                false,
                0,
                0
            )
        );

        uint40 past = uint40(vm.getBlockTimestamp() - 1);
        uint40 future = uint40(vm.getBlockTimestamp() + 1 days);

        _setId(ALICE, 1, 1, 0, past);
        _setId(BOB, 1, 1, 0, future);

        assertEq(compliance.canTransact(ALICE), false, "expired identity must fail");
        assertEq(compliance.canTransact(BOB), true, "non-expired identity must pass");
    }

    function test_policy_blocked_jurisdiction_blocks_canTransact() public {
        compliance.setPolicy(
            _policy(
                false,
                false,
                true, // jurisdiction blocklist
                false,
                false,
                false,
                false,
                false,
                0,
                0
            )
        );

        // Block jurisdiction 777
        compliance.setJurisdictionBlocked(777, true);

        _setId(ALICE, 777, 1, 0, uint40(vm.getBlockTimestamp() + 1 days));
        _setId(BOB, 1, 1, 0, uint40(vm.getBlockTimestamp() + 1 days));

        assertEq(compliance.canTransact(ALICE), false, "blocked jurisdiction must fail");
        assertEq(compliance.canTransact(BOB), true, "unblocked jurisdiction must pass");
    }

    function test_policy_blocklisted_or_sanctioned_denies_and_reason_codes() public {
        // No need to enable allowlist/expiry/juris: blocklisted/sanctioned are hard-deny.
        compliance.setPolicy(_policy(false, false, false, false, false, false, false, false, 0, 0));

        _setId(ALICE, 1, 1, FLAG_BLOCKLISTED, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        assertEq(compliance.canTransact(ALICE), false, "blocklisted must fail canTransact");

        (bool ok, FundKitTypes.BlockReason r) = compliance.transferStatus(ALICE, BOB, 1 ether);
        assertEq(ok, false, "transferStatus must fail for blocked sender");
        assertEq(
            uint8(r),
            uint8(FundKitTypes.BlockReason.FROM_CANNOT_TRANSACT),
            "reason must be FROM_CANNOT_TRANSACT"
        );

        // Sanctioned also denied
        _setId(ALICE, 1, 1, FLAG_SANCTIONED, uint40(vm.getBlockTimestamp() + 30 days));
        assertEq(compliance.canTransact(ALICE), false, "sanctioned must fail canTransact");
    }

    function test_policy_holding_cap_per_tier_blocks_receiver_over_cap() public {
        compliance.setPolicy(
            _policy(
                true, // require allowlist (keeps semantics strict)
                false,
                false,
                true, // holding caps
                false,
                false,
                false,
                false,
                0,
                0
            )
        );

        // Tier 1 cap = 100 ether
        compliance.setTierHoldingCap(1, 100 ether);

        _setId(ALICE, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        // Set BOB balance close to cap via a regular transfer.
        // (We keep this test focused on transfer-time cap checks.)
        vm.prank(ALICE);
        token.transfer(BOB, 90 ether);

        // 10 ether -> exactly cap, should allow
        assertEq(compliance.canTransfer(ALICE, BOB, 10 ether), true, "should allow reaching cap exactly");
        // 11 ether -> exceeds cap, must block
        assertEq(compliance.canTransfer(ALICE, BOB, 11 ether), false, "should block exceeding cap");

        (bool ok, FundKitTypes.BlockReason r) = compliance.transferStatus(ALICE, BOB, 11 ether);
        assertEq(ok, false);
        assertEq(
            uint8(r), uint8(FundKitTypes.BlockReason.COMPLIANCE_RULE), "cap violations map to COMPLIANCE_RULE"
        );
    }

    function test_policy_daily_out_cap_enforced_via_onTransfer_and_resets_next_day() public {
        // Make the day index non-zero for clearer assertions.
        vm.warp(3 days);

        compliance.setPolicy(
            _policy(
                true, // allowlist
                false,
                false,
                false,
                true, // daily out caps
                false,
                false,
                false, // do NOT count forced in daily cap here
                0,
                0
            )
        );

        // From-tier 2 daily out cap = 50 ether
        compliance.setTierDailyOutCap(2, 50 ether);

        _setId(ALICE, 1, 2, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        // Start day baseline
        (, uint224 spent0) = compliance.dailyOutState(ALICE);
        assertEq(spent0, 0, "initial spent must be 0");

        // 1) First transfer 30 -> ok, spent becomes 30 via token -> compliance.onTransfer hook.
        vm.prank(ALICE);
        token.transfer(BOB, 30 ether);

        (uint32 day1, uint224 spent1) = compliance.dailyOutState(ALICE);
        assertTrue(day1 != 0, "day should be set");
        assertEq(uint256(spent1), 30 ether, "spent must be 30 ether after first transfer");

        // 2) Second transfer 25 -> would exceed cap (30+25=55) -> must revert at token layer.
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERR_ERC7943_CANNOT_TRANSFER, ALICE, BOB, 25 ether));
        token.transfer(BOB, 25 ether);

        // 3) After next day, cap window resets.
        vm.warp(vm.getBlockTimestamp() + 1 days + 1);

        vm.prank(ALICE);
        token.transfer(BOB, 25 ether);

        (uint32 day2, uint224 spent2) = compliance.dailyOutState(ALICE);
        assertTrue(day2 != day1, "day must advance after warp");
        assertEq(uint256(spent2), 25 ether, "spent must reset and be 25 ether for new day");
    }

    function test_policy_lockup_from_onboard_blocks_transfers_until_unlock() public {
        // Enable allowlist + lockupOnboard; set lockupFromOnboardSeconds = 3 days.
        uint64 lockup = 3 days;

        compliance.setPolicy(
            _policy(
                true, // allowlist
                false,
                false,
                false,
                false,
                true, // lockup onboard
                false,
                false,
                lockup,
                0
            )
        );

        _setId(ALICE, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        // Simulate onboarding (sets lockupUntil based on policy)
        compliance.notifyOnboard(ALICE);

        // While locked, compliance must block canTransfer
        assertEq(compliance.canTransfer(ALICE, BOB, 1 ether), false, "lockup must block canTransfer");

        (bool ok, FundKitTypes.BlockReason r) = compliance.transferStatus(ALICE, BOB, 1 ether);
        assertEq(ok, false);
        assertEq(
            uint8(r),
            uint8(FundKitTypes.BlockReason.COMPLIANCE_RULE),
            "lockup violations map to COMPLIANCE_RULE"
        );

        // Token transfer must revert with ERC7943CannotTransfer (since compliance.canTransfer returns false)
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERR_ERC7943_CANNOT_TRANSFER, ALICE, BOB, 1 ether));
        token.transfer(BOB, 1 ether);

        // After unlock, it should pass.
        vm.warp(vm.getBlockTimestamp() + lockup + 1);

        assertEq(compliance.canTransfer(ALICE, BOB, 1 ether), true, "after lockup, canTransfer must pass");

        vm.prank(ALICE);
        token.transfer(BOB, 1 ether);
    }

    function test_policy_daily_cap_does_not_count_forced_transfer_by_default() public {
        // daily out caps enabled; countForcedInDailyCap disabled (bit7 = false)
        compliance.setPolicy(
            _policy(
                true, // allowlist
                false,
                false,
                false,
                true, // daily out cap
                false,
                false,
                false, // do NOT count forced
                0,
                0
            )
        );

        compliance.setTierDailyOutCap(1, 10 ether);

        _setId(ALICE, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));
        _setId(BOB, 1, 1, FLAG_ALLOWLISTED, uint40(vm.getBlockTimestamp() + 30 days));

        // Give ALICE funds and do a forced transfer 9 ether.
        // Owner can forcedTransfer (owner bypass in _isOwnerOrRole).
        token.forcedTransfer(ALICE, BOB, 9 ether);

        (, uint224 spent) = compliance.dailyOutState(ALICE);
        assertEq(uint256(spent), 0, "forced transfer should NOT count in daily cap by default");
    }
}
