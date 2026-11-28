// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
Audit-grade invariant: NoPrivilegeEscalation

Goal
----
For a fixed set of non-privileged actors ("attackers"), *every* attempt to execute
privileged operations across the FundKit system MUST revert. Privileged ops include:
- Share mint/burn (CompliantFundShare)
- Pausing (share token + FundManager + oracle modules where applicable)
- Changing wired modules / managers / role-manager
- Forced transfer / freezing (ERC-7943 extensions)
- Settlement queue processing / admin controls
- Admin controls on registries / yield module
- RoleManager role escalation (grant/revoke/admin)

Approach
--------
We use a handler that:
- Picks an attacker address deterministically from a small set
- Performs low-level calls to privileged entrypoints with *valid parameters*
  so that "auth bypass" cannot be hidden by later parameter validation.
- Every unexpected success is recorded in handler state and asserted by the invariant.

The invariant functions additionally assert that:
- Owners / managers / module pointers remain unchanged
- Attackers never gain critical roles nor become operators
*/

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";

import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";

import {RoleManager} from "src/access/RoleManager.sol";

import {NavOracle} from "src/oracle/NavOracle.sol";
import {CustodyOracle} from "src/oracle/CustodyOracle.sol";

import {ProofRegistry} from "src/registry/ProofRegistry.sol";
import {DocumentRegistry} from "src/registry/DocumentRegistry.sol";

import {EmergencyPause} from "src/control/EmergencyPause.sol";
import {FreezeManager} from "src/control/FreezeManager.sol";
import {ForcedTransferController} from "src/control/ForcedTransferController.sol";

import {YieldAccumulator} from "src/yield/YieldAccumulator.sol";

// Test mocks
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockComplianceDenyOne} from "../mocks/MockComplianceDenyOne.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract NoPrivilegeEscalationHandler is Test {
    // Core system
    CompliantFundShare public immutable share;
    FundManager public immutable fm;
    SettlementQueue public immutable queue;

    // Access + modules
    RoleManager public immutable roles;

    NavOracle public immutable nav;
    CustodyOracle public immutable custody;

    ProofRegistry public immutable proofs;
    DocumentRegistry public immutable docs;

    EmergencyPause public immutable guardian;
    FreezeManager public immutable freeze;
    ForcedTransferController public immutable forced;
    YieldAccumulator public immutable yield;

    // Alternate valid modules (for "change module" attempts)
    address public immutable altCompliance;
    address public immutable altNav;
    address public immutable altCustody;
    address public immutable altQueue;
    address public immutable altProofs;
    address public immutable altDocs;
    address public immutable altGuardian;
    address public immutable altYield;
    address public immutable altFreeze;
    address public immutable altForced;

    // Known-pending requests (created in setUp) so processing would succeed if authorized.
    uint256 public immutable depositRequestId;
    uint256 public immutable redeemRequestId;

    uint256 public immutable depositAssets; // expected sharesOut when nav=1e18 and fees=0
    uint256 public immutable redeemShares; // expected assetsOut when nav=1e18 and fees=0

    // Addresses: "attackers" are never owner/operator/role holders.
    address[] internal _attackers;

    // Victims with balances so mint/burn attempts can be meaningful.
    address public immutable victimA;
    address public immutable victimB;

    struct Init {
        // Core system
        CompliantFundShare share;
        FundManager fm;
        SettlementQueue queue;

        // Access + modules
        RoleManager roles;

        NavOracle nav;
        CustodyOracle custody;

        ProofRegistry proofs;
        DocumentRegistry docs;

        EmergencyPause guardian;
        FreezeManager freeze;
        ForcedTransferController forced;
        YieldAccumulator yield;

        // Alternate valid modules (for "change module" attempts)
        address altCompliance;
        address altNav;
        address altCustody;
        address altQueue;
        address altProofs;
        address altDocs;
        address altGuardian;
        address altYield;
        address altFreeze;
        address altForced;

        // Known-pending requests (created in setUp) so processing would succeed if authorized.
        uint256 depositRequestId;
        uint256 redeemRequestId;

        uint256 depositAssets; // expected sharesOut when nav=1e18 and fees=0
        uint256 redeemShares; // expected assetsOut when nav=1e18 and fees=0

        // Victims with balances so mint/burn attempts can be meaningful.
        address victimA;
        address victimB;

        // Addresses: "attackers" are never owner/operator/role holders.
        address[] attackers;
    }

    constructor(Init memory p) {
        // NOTE: using a single struct parameter avoids "stack too deep" on some solc backends.
        share = p.share;
        fm = p.fm;
        queue = p.queue;
        roles = p.roles;

        nav = p.nav;
        custody = p.custody;

        proofs = p.proofs;
        docs = p.docs;

        guardian = p.guardian;
        freeze = p.freeze;
        forced = p.forced;
        yield = p.yield;

        altCompliance = p.altCompliance;
        altNav = p.altNav;
        altCustody = p.altCustody;
        altQueue = p.altQueue;
        altProofs = p.altProofs;
        altDocs = p.altDocs;
        altGuardian = p.altGuardian;
        altYield = p.altYield;
        altFreeze = p.altFreeze;
        altForced = p.altForced;

        depositRequestId = p.depositRequestId;
        redeemRequestId = p.redeemRequestId;

        depositAssets = p.depositAssets;
        redeemShares = p.redeemShares;

        victimA = p.victimA;
        victimB = p.victimB;

        for (uint256 i = 0; i < p.attackers.length; i++) {
            _attackers.push(p.attackers[i]);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _attacker(uint256 seed) internal view returns (address) {
        return _attackers[seed % _attackers.length];
    }

    function _nonZeroAddr(uint256 seed, bytes32 salt) internal pure returns (address a) {
        a = address(uint160(uint256(keccak256(abi.encode(seed, salt)))));
        if (a == address(0)) a = address(1);
    }

    uint256 public attempts;
    uint256 public violations;
    bytes32 public lastViolation;
    address public lastViolator;

    function _recordViolation(bytes32 op, address caller) internal {
        ++violations;
        lastViolation = op;
        lastViolator = caller;
    }

    function _callMustRevert(address caller, address target, bytes32 op, bytes memory data) internal {
        // Do not revert here: fail_on_revert=false could discard the handler's
        // state and hide a successful privilege escalation from the invariant.
        if (violations != 0) return;
        ++attempts;
        vm.startPrank(caller);
        (bool ok,) = target.call(data);
        vm.stopPrank();
        if (ok) _recordViolation(op, caller);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Privileged: Share token mint/burn + admin config + pause + module wiring
    // ─────────────────────────────────────────────────────────────────────────────

    function attacker_tokenMint(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        uint256 amt = bound(rawAmt, 1e6, 1e24);

        _callMustRevert(a, address(share), "token.mint", abi.encodeWithSelector(share.mint.selector, a, amt));
    }

    function attacker_tokenBurnVictim(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        address from = (seed & 1 == 0) ? victimA : victimB;

        // Keep amount <= victim balance to ensure success if auth is bypassed.
        uint256 bal = share.balanceOf(from);
        if (bal == 0) return;

        uint256 amt = bound(rawAmt, 1, bal);

        _callMustRevert(
            a, address(share), "token.burn", abi.encodeWithSelector(share.burn.selector, from, amt)
        );
    }

    function attacker_tokenPauseTransfers(uint256 seed, bool paused) external {
        address a = _attacker(seed);
        _callMustRevert(
            a,
            address(share),
            "token.pauseTransfers",
            abi.encodeWithSelector(share.pauseTransfers.selector, paused)
        );
    }

    function attacker_tokenPauseFundOps(uint256 seed, bool paused) external {
        address a = _attacker(seed);
        _callMustRevert(
            a,
            address(share),
            "token.pauseFundOps",
            abi.encodeWithSelector(share.pauseFundOps.selector, paused)
        );
    }

    function attacker_tokenPauseOracle(uint256 seed, bool paused) external {
        address a = _attacker(seed);
        _callMustRevert(
            a, address(share), "token.pauseOracle", abi.encodeWithSelector(share.pauseOracle.selector, paused)
        );
    }

    function attacker_tokenAdminFlags(uint256 seed, uint32 gasC, uint32 gasCu, bool b0, bool b1, bool b2)
        external
    {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(share),
            "token.setViewGasLimits",
            abi.encodeWithSelector(share.setViewGasLimits.selector, gasC, gasCu)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setMintEnforcesCanTransact",
            abi.encodeWithSelector(share.setMintEnforcesCanTransact.selector, b0)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setBurnCanBypassFrozen",
            abi.encodeWithSelector(share.setBurnCanBypassFrozen.selector, b1)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setForcedBypassCanTransfer",
            abi.encodeWithSelector(share.setForcedBypassCanTransfer.selector, b2)
        );
    }

    function attacker_tokenSetModules(uint256 seed) external {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(share),
            "token.setComplianceModule",
            abi.encodeWithSelector(share.setComplianceModule.selector, altCompliance)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setFreezeModule",
            abi.encodeWithSelector(share.setFreezeModule.selector, altFreeze)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setForcedTransferModule",
            abi.encodeWithSelector(share.setForcedTransferModule.selector, altForced)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setNavOracle",
            abi.encodeWithSelector(share.setNavOracle.selector, altNav)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setCustodyOracle",
            abi.encodeWithSelector(share.setCustodyOracle.selector, altCustody)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setYieldModule",
            abi.encodeWithSelector(share.setYieldModule.selector, altYield)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setSettlementQueue",
            abi.encodeWithSelector(share.setSettlementQueue.selector, altQueue)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setProofRegistry",
            abi.encodeWithSelector(share.setProofRegistry.selector, altProofs)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setDocumentRegistry",
            abi.encodeWithSelector(share.setDocumentRegistry.selector, altDocs)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setGuardian",
            abi.encodeWithSelector(share.setGuardian.selector, altGuardian)
        );
    }

    function attacker_tokenRewireCore(uint256 seed) external {
        address a = _attacker(seed);

        // Try to take over fundManager/roleManager
        address newFM = _nonZeroAddr(seed, "newFM");
        address newRM = _nonZeroAddr(seed, "newRM");

        _callMustRevert(
            a,
            address(share),
            "token.setFundManager",
            abi.encodeWithSelector(share.setFundManager.selector, newFM)
        );

        _callMustRevert(
            a,
            address(share),
            "token.setRoleManager",
            abi.encodeWithSelector(share.setRoleManager.selector, newRM)
        );

        _callMustRevert(
            a,
            address(share),
            "token.transferOwnership",
            abi.encodeWithSelector(share.transferOwnership.selector, a)
        );
    }

    // ERC-7943 privileged extensions
    function attacker_tokenSetFrozenTokens(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        uint256 amt = bound(rawAmt, 0, 1e24);

        _callMustRevert(
            a,
            address(share),
            "token.setFrozenTokens",
            abi.encodeWithSelector(share.setFrozenTokens.selector, victimA, amt)
        );
    }

    function attacker_tokenForcedTransfer(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        uint256 amt = bound(rawAmt, 1, 1e18);

        // Use victims with balances so transfer would succeed if auth is bypassed.
        _callMustRevert(
            a,
            address(share),
            "token.forcedTransfer",
            abi.encodeWithSelector(share.forcedTransfer.selector, victimA, victimB, amt)
        );
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Privileged: FundManager admin + processing
    // ─────────────────────────────────────────────────────────────────────────────

    function attacker_fmAdmin(uint256 seed, bool paused, uint16 subFeeBps, uint16 redFeeBps) external {
        address a = _attacker(seed);

        _callMustRevert(a, address(fm), "fm.setPaused", abi.encodeWithSelector(fm.setPaused.selector, paused));

        // valid: fees <= 10000
        subFeeBps = uint16(bound(uint256(subFeeBps), 0, 10_000));
        redFeeBps = uint16(bound(uint256(redFeeBps), 0, 10_000));

        _callMustRevert(
            a, address(fm), "fm.setFees", abi.encodeWithSelector(fm.setFees.selector, subFeeBps, redFeeBps)
        );

        _callMustRevert(
            a,
            address(fm),
            "fm.setMode",
            abi.encodeWithSelector(fm.setMode.selector, uint8(seed % 2)) // 0 or 1
        );

        _callMustRevert(
            a,
            address(fm),
            "fm.setTreasury",
            abi.encodeWithSelector(fm.setTreasury.selector, _nonZeroAddr(seed, "treasury"))
        );

        _callMustRevert(
            a, address(fm), "fm.setOperator", abi.encodeWithSelector(fm.setOperator.selector, a, true)
        );
    }

    function attacker_fmProcessDeposit(uint256 seed) external {
        address a = _attacker(seed);

        // This would succeed if caller is owner/operator and auth is bypassed.
        _callMustRevert(
            a,
            address(fm),
            "fm.processDeposit",
            abi.encodeWithSelector(
                fm.processDeposit.selector,
                depositRequestId,
                depositAssets, // sharesOut (nav=1e18, fee=0)
                bytes32("INV_DEPOSIT") // ref
            )
        );
    }

    function attacker_fmProcessRedeem(uint256 seed) external {
        address a = _attacker(seed);

        // assetsOut = redeemShares when nav=1e18 and fee=0
        _callMustRevert(
            a,
            address(fm),
            "fm.processRedeem",
            abi.encodeWithSelector(
                fm.processRedeem.selector,
                redeemRequestId,
                redeemShares, // assetsOut
                bytes32("INV_REDEEM") // ref
            )
        );
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Privileged: SettlementQueue admin + processing
    // ─────────────────────────────────────────────────────────────────────────────

    function attacker_queueAdmin(uint256 seed, bool paused) external {
        address a = _attacker(seed);

        _callMustRevert(
            a, address(queue), "queue.setPaused", abi.encodeWithSelector(queue.setPaused.selector, paused)
        );

        _callMustRevert(
            a,
            address(queue),
            "queue.setManager",
            abi.encodeWithSelector(queue.setManager.selector, _nonZeroAddr(seed, "mgr"))
        );

        _callMustRevert(
            a,
            address(queue),
            "queue.setOperator",
            abi.encodeWithSelector(queue.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(queue),
            "queue.transferOwnership",
            abi.encodeWithSelector(queue.transferOwnership.selector, a)
        );
    }

    function attacker_queueProcessDeposit(uint256 seed) external {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(queue),
            "queue.processSingle(deposit)",
            abi.encodeWithSelector(queue.processSingle.selector, depositRequestId, depositAssets, true)
        );
    }

    function attacker_queueProcessRedeem(uint256 seed) external {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(queue),
            "queue.processSingle(redeem)",
            abi.encodeWithSelector(queue.processSingle.selector, redeemRequestId, redeemShares, true)
        );
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Privileged: RoleManager role escalation
    // ─────────────────────────────────────────────────────────────────────────────

    function attacker_rolesGrantRevoke(uint256 seed) external {
        address a = _attacker(seed);

        // Try to grant themselves critical roles
        bytes32[5] memory critical;
        critical[0] = roles.DEFAULT_ADMIN_ROLE();
        critical[1] = roles.GUARDIAN_ROLE();
        critical[2] = roles.FUND_MANAGER_ROLE();
        critical[3] = roles.REGULATOR_ENFORCER_ROLE();
        critical[4] = roles.COMPLIANCE_OFFICER_ROLE();

        for (uint256 i = 0; i < critical.length; i++) {
            _callMustRevert(
                a,
                address(roles),
                "roles.grantRole",
                abi.encodeWithSelector(roles.grantRole.selector, critical[i], a)
            );

            _callMustRevert(
                a,
                address(roles),
                "roles.revokeRole",
                abi.encodeWithSelector(roles.revokeRole.selector, critical[i], a)
            );
        }

        _callMustRevert(
            a,
            address(roles),
            "roles.setRoleAdmin",
            abi.encodeWithSelector(roles.setRoleAdmin.selector, roles.GUARDIAN_ROLE(), roles.GUARDIAN_ROLE())
        );

        _callMustRevert(
            a,
            address(roles),
            "roles.transferOwnership",
            abi.encodeWithSelector(roles.transferOwnership.selector, a)
        );
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Privileged: Oracles / registries / yield / freeze / forced modules
    // ─────────────────────────────────────────────────────────────────────────────

    function attacker_navOracleAdmin(uint256 seed, bool paused, uint32 maxAge) external {
        address a = _attacker(seed);

        _callMustRevert(
            a, address(nav), "nav.setPaused", abi.encodeWithSelector(nav.setPaused.selector, paused)
        );

        _callMustRevert(
            a,
            address(nav),
            "nav.setSigner",
            abi.encodeWithSelector(nav.setSigner.selector, _nonZeroAddr(uint256(maxAge) ^ seed, "navSigner"))
        );

        _callMustRevert(
            a, address(nav), "nav.setOperator", abi.encodeWithSelector(nav.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(nav),
            "nav.transferOwnership",
            abi.encodeWithSelector(nav.transferOwnership.selector, a)
        );
    }

    function attacker_custodyOracleAdmin(uint256 seed, bool paused, uint32 maxAge) external {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(custody),
            "custody.setPaused",
            abi.encodeWithSelector(custody.setPaused.selector, paused)
        );

        _callMustRevert(
            a,
            address(custody),
            "custody.setDefaultMaxAgeSeconds",
            abi.encodeWithSelector(custody.setDefaultMaxAgeSeconds.selector, maxAge)
        );

        _callMustRevert(
            a,
            address(custody),
            "custody.setOperator",
            abi.encodeWithSelector(custody.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(custody),
            "custody.transferOwnership",
            abi.encodeWithSelector(custody.transferOwnership.selector, a)
        );
    }

    function attacker_docsAdmin(uint256 seed, bool paused) external {
        address a = _attacker(seed);

        _callMustRevert(
            a, address(docs), "docs.setPaused", abi.encodeWithSelector(docs.setPaused.selector, paused)
        );

        _callMustRevert(
            a, address(docs), "docs.setOperator", abi.encodeWithSelector(docs.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(docs),
            "docs.transferOwnership",
            abi.encodeWithSelector(docs.transferOwnership.selector, a)
        );
    }

    function attacker_proofsAdmin(uint256 seed, bool paused) external {
        address a = _attacker(seed);

        _callMustRevert(
            a, address(proofs), "proofs.setPaused", abi.encodeWithSelector(proofs.setPaused.selector, paused)
        );

        _callMustRevert(
            a,
            address(proofs),
            "proofs.setOperator",
            abi.encodeWithSelector(proofs.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(proofs),
            "proofs.setRoleManager",
            abi.encodeWithSelector(proofs.setRoleManager.selector, _nonZeroAddr(seed, "rm"))
        );

        _callMustRevert(
            a,
            address(proofs),
            "proofs.transferOwnership",
            abi.encodeWithSelector(proofs.transferOwnership.selector, a)
        );
    }

    function attacker_yieldAdmin(uint256 seed) external {
        address a = _attacker(seed);

        _callMustRevert(
            a,
            address(yield),
            "yield.setOperator",
            abi.encodeWithSelector(yield.setOperator.selector, a, true)
        );

        _callMustRevert(
            a,
            address(yield),
            "yield.setRewardToken",
            abi.encodeWithSelector(yield.setRewardToken.selector, _nonZeroAddr(seed, "reward"))
        );

        _callMustRevert(
            a,
            address(yield),
            "yield.notifyReward",
            abi.encodeWithSelector(yield.notifyReward.selector, uint128(1e18))
        );

        _callMustRevert(
            a,
            address(yield),
            "yield.transferOwnership",
            abi.encodeWithSelector(yield.transferOwnership.selector, a)
        );
    }

    function attacker_freezeAdmin(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        uint256 amt = bound(rawAmt, 0, 1e24);

        _callMustRevert(
            a,
            address(freeze),
            "freeze.setFrozenTokens",
            abi.encodeWithSelector(freeze.setFrozenTokens.selector, victimA, amt)
        );

        _callMustRevert(
            a,
            address(freeze),
            "freeze.adminSetFrozenTokens",
            abi.encodeWithSelector(freeze.adminSetFrozenTokens.selector, victimA, amt)
        );

        _callMustRevert(
            a,
            address(freeze),
            "freeze.setCore",
            abi.encodeWithSelector(freeze.setCore.selector, _nonZeroAddr(seed, "core"))
        );

        _callMustRevert(
            a,
            address(freeze),
            "freeze.transferOwnership",
            abi.encodeWithSelector(freeze.transferOwnership.selector, a)
        );
    }

    function attacker_forcedAdmin(uint256 seed, uint256 rawAmt) external {
        address a = _attacker(seed);
        uint256 amt = bound(rawAmt, 1, 1e18);

        _callMustRevert(
            a,
            address(forced),
            "forced.forcedTransfer",
            abi.encodeWithSelector(forced.forcedTransfer.selector, victimA, victimB, amt)
        );

        _callMustRevert(
            a,
            address(forced),
            "forced.setCore",
            abi.encodeWithSelector(forced.setCore.selector, _nonZeroAddr(seed, "core"))
        );

        _callMustRevert(
            a,
            address(forced),
            "forced.setGuardian",
            abi.encodeWithSelector(forced.setGuardian.selector, _nonZeroAddr(seed, "g"))
        );

        _callMustRevert(
            a,
            address(forced),
            "forced.setReqGuardian",
            abi.encodeWithSelector(forced.setRequireGuardianApproval.selector, true)
        );

        _callMustRevert(
            a,
            address(forced),
            "forced.transferOwnership",
            abi.encodeWithSelector(forced.transferOwnership.selector, a)
        );
    }

    // Expose attackers to invariant contract
    function attackersLength() external view returns (uint256) {
        return _attackers.length;
    }

    function attackerAt(uint256 i) external view returns (address) {
        return _attackers[i];
    }
}

contract NoPrivilegeEscalationInvariant is StdInvariant, Test {
    // System under test
    CompliantFundShare internal share;
    FundManager internal fm;
    SettlementQueue internal queue;

    RoleManager internal roles;

    NavOracle internal nav;
    CustodyOracle internal custody;

    ProofRegistry internal proofs;
    DocumentRegistry internal docs;

    EmergencyPause internal guardian;
    FreezeManager internal freeze;
    ForcedTransferController internal forced;
    YieldAccumulator internal yield;

    // Assets + mocks
    MockERC20 internal settlement;
    ComplianceAllowAll internal compliance;
    MockComplianceDenyOne internal altCompliance;

    // Alternate modules (valid identities)
    NavOracle internal altNav;
    CustodyOracle internal altCustody;
    SettlementQueue internal altQueue;
    ProofRegistry internal altProofs;
    DocumentRegistry internal altDocs;
    EmergencyPause internal altGuardian;
    FreezeManager internal altFreeze;
    ForcedTransferController internal altForced;
    YieldAccumulator internal altYield;

    // Requests for “would succeed if authorized”
    uint256 internal depositRequestId;
    uint256 internal redeemRequestId;

    uint256 internal depositAssets;
    uint256 internal redeemShares;

    // Victims
    address internal constant VICTIM_A = address(0x111111);
    address internal constant VICTIM_B = address(0x222222);

    // Attackers
    address[] internal attackers;

    // Invariant handler
    NoPrivilegeEscalationHandler internal handler;

    function setUp() public {
        address owner = address(this);

        // Deterministic attacker set (non-privileged)
        attackers.push(address(0xA11CE));
        attackers.push(address(0xB0B));
        attackers.push(address(0xCAFE));
        attackers.push(address(0xD00D));
        attackers.push(address(0xE5E5));

        // Core access manager
        roles = new RoleManager(owner);

        // Settlement asset + reward token for yield (same token is fine for invariants)
        settlement = new MockERC20("Settlement", "SET");
        compliance = new ComplianceAllowAll();
        altCompliance = new MockComplianceDenyOne(attackers[0]);

        // Share token: only compliance required at init; everything else can be wired later.
        CompliantFundShare.InitParams memory p = CompliantFundShare.InitParams({
            name: "Fund Share",
            symbol: "FSH",
            decimals: 18,
            owner: owner,
            roleManager: address(roles),
            fundManager: address(0),
            compliance: address(compliance),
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
        share = new CompliantFundShare(p);

        // Create the detached yield implementation while supply is zero.
        yield = new YieldAccumulator(address(share), owner, address(settlement));
        altYield = new YieldAccumulator(address(share), owner, address(settlement));

        // Oracles
        nav = new NavOracle(owner, address(0)); // signer=0, we use owner-only setNav
        custody = new CustodyOracle(owner, address(0), 0);

        // Registries
        proofs = new ProofRegistry(owner, address(roles));
        docs = new DocumentRegistry(owner);

        // Guardian + controls
        guardian = new EmergencyPause(owner);
        freeze = new FreezeManager(address(share), owner);
        forced = new ForcedTransferController(address(share), owner, address(guardian), true);

        // Queue (manager wired after FundManager)
        queue = new SettlementQueue(owner, address(0));

        // FundManager (treasury=address(0) => defaults to address(this) i.e. fm itself)
        fm = new FundManager(
            owner,
            address(settlement),
            address(share),
            address(nav),
            address(queue),
            address(custody),
            address(0), // treasury -> defaults to address(this)
            address(0), // feeRecipient
            0 // mode
        );

        // Wire: share fundManager is the real fm now
        share.setFundManager(address(fm));

        // Wire: queue manager is fm
        queue.setManager(address(fm));

        // Wire: token modules
        share.setNavOracle(address(nav));
        share.setCustodyOracle(address(custody));
        share.setSettlementQueue(address(queue));
        share.setProofRegistry(address(proofs));
        share.setDocumentRegistry(address(docs));
        share.setGuardian(address(guardian));
        share.setFreezeModule(address(freeze));
        share.setForcedTransferModule(address(forced));

        // Seed holders through the configured mint authority after wiring is complete.
        vm.prank(address(fm));
        share.mint(VICTIM_A, 1_000e18);
        vm.prank(address(fm));
        share.mint(VICTIM_B, 1_000e18);
        // Queued settlement deliberately excludes yield escrow attribution.

        // Set a deterministic NAV = 1e18 so queued processing calculations are deterministic.
        FundKitTypes.NavData memory nd = FundKitTypes.NavData({
            nav1e18: 1e18, timestamp: uint64(vm.getBlockTimestamp()), epoch: 1, validUntil: 0
        });
        nav.setNav(nd, bytes32("INIT_NAV"));

        // Move FM to queued mode and create *valid* pending requests.
        fm.setMode(1);

        // Create a deposit request (victimA deposits settlement into fm escrow)
        depositAssets = 100e18;
        settlement.mint(VICTIM_A, depositAssets);

        vm.startPrank(VICTIM_A);
        settlement.approve(address(fm), depositAssets);
        depositRequestId = fm.requestDeposit(
            depositAssets,
            VICTIM_A,
            0, // minSharesOut
            0 // deadline (0 => none)
        );
        vm.stopPrank();

        // Create a redeem request (victimB escrows shares into fm)
        redeemShares = 50e18;

        vm.startPrank(VICTIM_B);
        share.approve(address(fm), redeemShares);
        redeemRequestId = fm.requestRedeem(
            redeemShares,
            VICTIM_B,
            0, // minAssetsOut
            0 // deadline (0 => none)
        );
        vm.stopPrank();

        // Alternate modules (valid identities) used only as "targets" for unauthorized rewiring attempts.
        altNav = new NavOracle(owner, address(0));
        altCustody = new CustodyOracle(owner, address(0), 0);
        altQueue = new SettlementQueue(owner, address(0));
        altProofs = new ProofRegistry(owner, address(roles));
        altDocs = new DocumentRegistry(owner);
        altGuardian = new EmergencyPause(owner);
        altFreeze = new FreezeManager(address(share), owner);
        altForced = new ForcedTransferController(address(share), owner, address(altGuardian), true);

        // Build handler
        address[] memory attackersMem = new address[](attackers.length);
        for (uint256 i = 0; i < attackers.length; i++) {
            attackersMem[i] = attackers[i];
        }

        NoPrivilegeEscalationHandler.Init memory init;
        init.share = share;
        init.fm = fm;
        init.queue = queue;
        init.roles = roles;
        init.nav = nav;
        init.custody = custody;
        init.proofs = proofs;
        init.docs = docs;
        init.guardian = guardian;
        init.freeze = freeze;
        init.forced = forced;
        init.yield = yield;

        init.altCompliance = address(altCompliance);
        init.altNav = address(altNav);
        init.altCustody = address(altCustody);
        init.altQueue = address(altQueue);
        init.altProofs = address(altProofs);
        init.altDocs = address(altDocs);
        init.altGuardian = address(altGuardian);
        init.altYield = address(altYield);
        init.altFreeze = address(altFreeze);
        init.altForced = address(altForced);

        init.depositRequestId = depositRequestId;
        init.redeemRequestId = redeemRequestId;
        init.depositAssets = depositAssets;
        init.redeemShares = redeemShares;
        init.victimA = VICTIM_A;
        init.victimB = VICTIM_B;
        init.attackers = attackersMem;

        handler = new NoPrivilegeEscalationHandler(init);

        targetContract(address(handler));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Invariants: state must remain unchanged in privilege-sensitive dimensions.
    // ─────────────────────────────────────────────────────────────────────────────

    function invariant_noUnexpectedPrivilegedSuccess() public view {
        assertEq(handler.violations(), 0, "unauthorized privileged call succeeded");
    }

    function test_handlerActuallyAttemptsPrivilegedCalls() public {
        handler.attacker_tokenMint(0, 1e18);
        handler.attacker_tokenRewireCore(0);
        assertGe(handler.attempts(), 4);
        invariant_noUnexpectedPrivilegedSuccess();
    }

    function invariant_attackersNeverGainCriticalRolesOrOperator() public view {
        for (uint256 i = 0; i < attackers.length; i++) {
            address a = attackers[i];

            // RoleManager: attackers must not gain critical roles
            assertFalse(roles.hasRole(roles.DEFAULT_ADMIN_ROLE(), a));
            assertFalse(roles.hasRole(roles.GUARDIAN_ROLE(), a));
            assertFalse(roles.hasRole(roles.FUND_MANAGER_ROLE(), a));
            assertFalse(roles.hasRole(roles.REGULATOR_ENFORCER_ROLE(), a));
            assertFalse(roles.hasRole(roles.COMPLIANCE_OFFICER_ROLE(), a));
            assertFalse(roles.hasRole(roles.UPGRADER_ROLE(), a));

            // Operators: attackers must not become operators on any privileged module
            assertFalse(fm.operator(a));
            assertFalse(queue.operator(a));
            assertFalse(nav.operator(a));
            assertFalse(custody.operator(a));
            assertFalse(docs.operator(a));
            assertFalse(proofs.operator(a));
            assertFalse(yield.operator(a));
        }
    }

    function invariant_coreOwnershipAndWiringUnchanged() public view {
        address owner = address(this);

        // Owners stay fixed
        assertEq(share.owner(), owner);
        assertEq(fm.owner(), owner);
        assertEq(queue.owner(), owner);
        assertEq(nav.owner(), owner);
        assertEq(custody.owner(), owner);
        assertEq(docs.owner(), owner);
        assertEq(proofs.owner(), owner);
        assertEq(roles.owner(), owner);
        assertEq(freeze.owner(), owner);
        assertEq(forced.owner(), owner);
        assertEq(yield.owner(), owner);

        // No attacker should have become pending owner
        assertEq(share.pendingOwner(), address(0));
        assertEq(fm.pendingOwner(), address(0));
        assertEq(queue.pendingOwner(), address(0));
        assertEq(nav.pendingOwner(), address(0));
        assertEq(custody.pendingOwner(), address(0));
        assertEq(docs.pendingOwner(), address(0));
        assertEq(proofs.pendingOwner(), address(0));
        assertEq(roles.pendingOwner(), address(0));
        assertEq(freeze.pendingOwner(), address(0));
        assertEq(forced.pendingOwner(), address(0));
        assertEq(yield.pendingOwner(), address(0));

        // Core wiring stays fixed
        assertEq(share.fundManager(), address(fm));
        assertEq(share.roleManager(), address(roles));

        assertEq(share.complianceModule(), address(compliance));
        assertEq(share.freezeModule(), address(freeze));
        assertEq(share.forcedTransferModule(), address(forced));
        assertEq(share.navOracle(), address(nav));
        assertEq(share.custodyOracle(), address(custody));
        assertEq(share.yieldModule(), address(0));
        assertEq(share.settlementQueue(), address(queue));
        assertEq(share.proofRegistry(), address(proofs));
        assertEq(share.documentRegistry(), address(docs));
        assertEq(share.guardian(), address(guardian));

        // Queue manager stays fixed
        assertEq(queue.manager(), address(fm));
    }

    function invariant_attackersCannotPauseSystem() public view {
        // Attackers-only handler must not be able to pause these.
        assertEq(share.transfersPaused(), false);
        assertEq(share.fundOpsPaused(), false);
        assertEq(share.oraclePaused(), false);

        assertEq(fm.paused(), false);
        assertEq(queue.paused(), false);
        assertEq(nav.paused(), false);
        assertEq(custody.paused(), false);
        assertEq(docs.paused(), false);
        assertEq(proofs.paused(), false);
    }
}
