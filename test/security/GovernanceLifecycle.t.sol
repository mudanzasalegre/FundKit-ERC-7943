// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {EmergencyPause} from "src/control/EmergencyPause.sol";
import {MultisigGuardian} from "src/governance/MultisigGuardian.sol";
import {TimelockController} from "src/governance/TimelockController.sol";
import {RoleManager} from "src/access/RoleManager.sol";
import {DocumentRegistry} from "src/registry/DocumentRegistry.sol";
import {ProofRegistry} from "src/registry/ProofRegistry.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract GovernanceLifecycleProbe {
    uint256 public count;
    bool public fail;
    bool public callbackSucceeded;
    bytes4 public callbackError;
    error ActionFailed();

    function setFail(bool value) external {
        fail = value;
    }

    function step() external {
        if (fail) revert ActionFailed();
        ++count;
    }

    function callback(address target, bytes calldata data) external {
        (bool ok, bytes memory reason) = target.call(data);
        callbackSucceeded = ok;
        if (!ok && reason.length >= 4) callbackError = bytes4(reason);
        ++count;
    }

    receive() external payable {
        ++count;
    }
}

contract EmergencyPauseLifecycleTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant OPERATOR = address(0xABCD);
    address internal constant STRANGER = address(0xBAD);
    EmergencyPause internal emergency;
    RoleManager internal roles;
    CompliantFundShare internal share;
    FundManager internal manager;
    MockERC20 internal asset;

    function setUp() public {
        vm.warp(1_000_000);
        roles = new RoleManager(address(this));
        ComplianceAllowAll compliance = new ComplianceAllowAll();
        CompliantFundShare.InitParams memory p;
        p.name = "Pause test";
        p.symbol = "PAUSE";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(roles);
        p.compliance = address(compliance);
        share = new CompliantFundShare(p);
        asset = new MockERC20("Settlement", "SET");
        NavOracle nav = new NavOracle(address(this), address(0));
        nav.setNav(FundKitTypes.NavData(1e18, uint64(vm.getBlockTimestamp()), 1, 0), bytes32("NAV"));
        manager = new FundManager(
            address(this),
            address(asset),
            address(share),
            address(nav),
            address(0),
            address(0),
            address(0),
            address(0),
            0
        );
        share.setFundManager(address(manager));
        emergency = new EmergencyPause(address(this));
        emergency.bindCore(address(share));
        bytes32 guardianRole = roles.GUARDIAN_ROLE();
        roles.setRoleAcceptanceRequired(guardianRole, false);
        roles.grantRole(guardianRole, address(emergency));
        emergency.setOperator(OPERATOR, true);
        asset.mint(ALICE, 1000 ether);
        vm.startPrank(ALICE);
        asset.approve(address(manager), type(uint256).max);
        manager.deposit(100 ether, ALICE, 0);
        vm.stopPrank();
    }

    function test_boundForwarderActuallyBlocksTransfersFundFlowsAndOracleUse() public {
        vm.prank(OPERATOR);
        emergency.pauseTransfers(true);
        assertTrue(emergency.transfersPaused());
        assertFalse(emergency.fundOpsPaused());
        vm.expectRevert(FundKitErrors.FundKit_Paused.selector);
        vm.prank(ALICE);
        share.transfer(STRANGER, 1 ether);
        vm.prank(OPERATOR);
        emergency.pauseFundOps(true);
        vm.expectRevert(FundManager.FundManager_Paused.selector);
        vm.prank(ALICE);
        manager.deposit(1 ether, ALICE, 0);
        vm.prank(OPERATOR);
        emergency.pauseOracle(true);
        share.pauseTransfers(false);
        share.pauseFundOps(false);
        assertFalse(emergency.transfersPaused());
        assertFalse(emergency.fundOpsPaused());
        assertTrue(emergency.oraclePaused());
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        vm.prank(ALICE);
        manager.deposit(1 ether, ALICE, 0);
        share.pauseOracle(false);
        assertFalse(emergency.oraclePaused());
        vm.prank(ALICE);
        manager.deposit(1 ether, ALICE, 0);
        assertEq(share.balanceOf(ALICE), 101 ether);
    }

    function test_adapterCannotResumeEvenIfItsOwnerRequestsIt() public {
        emergency.pauseTransfers(true);
        emergency.pauseFundOps(true);
        emergency.pauseOracle(true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.pauseTransfers(false);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.pauseFundOps(false);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.pauseOracle(false);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        emergency.pauseTransfers(false);
        assertFalse(roles.hasRole(bytes32(0), address(emergency)));
        assertTrue(share.transfersPaused() && share.fundOpsPaused() && share.oraclePaused());
    }

    function test_unboundAdapterFailsClosedAndBindingDoesNotGrantAuthority() public {
        EmergencyPause unbound = new EmergencyPause(address(this));
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.pauseTransfers(true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.pauseFundOps(true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.pauseOracle(true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.transfersPaused();
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.fundOpsPaused();
        vm.expectRevert(EmergencyPause.EmergencyPause_NotBound.selector);
        unbound.oraclePaused();
        vm.expectRevert(EmergencyPause.EmergencyPause_InvalidAddress.selector);
        unbound.bindCore(ALICE);
        GovernanceLifecycleProbe incompatible = new GovernanceLifecycleProbe();
        vm.expectRevert(EmergencyPause.EmergencyPause_InvalidAddress.selector);
        unbound.bindCore(address(incompatible));
        unbound.bindCore(address(share));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        unbound.pauseTransfers(true);
        assertFalse(share.transfersPaused());
    }

    function test_bindingAndOperatorAuthorityCannotBeHijacked() public {
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.bindCore(address(share));
        vm.expectRevert(EmergencyPause.EmergencyPause_AlreadyBound.selector);
        emergency.bindCore(address(share));
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(STRANGER);
        emergency.pauseFundOps(true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.setOperator(STRANGER, true);
        emergency.setOperator(OPERATOR, false);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.pauseOracle(true);
    }

    function test_approvalRegistryWorksUnboundButConsumedApprovalIsPermanent() public {
        EmergencyPause registry = new EmergencyPause(address(this));
        registry.setOperator(OPERATOR, true);
        bytes32 operation = keccak256("CASE");
        vm.prank(OPERATOR);
        registry.setApproval(operation, true);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(STRANGER);
        registry.consumeApproval(operation);
        registry.adminClearApproval(operation);
        assertFalse(registry.isApproved(operation));
        registry.setApproval(operation, true);
        registry.setApproval(operation, false);
        vm.expectRevert(abi.encodeWithSelector(EmergencyPause.EmergencyPause_NotApproved.selector, operation));
        registry.consumeApproval(operation);
        registry.setApproval(operation, true);
        vm.prank(OPERATOR);
        registry.consumeApproval(operation);
        assertFalse(registry.isApproved(operation));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        registry.adminClearApproval(operation);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        registry.setApproval(operation, true);
        vm.expectRevert(abi.encodeWithSelector(EmergencyPause.EmergencyPause_NotApproved.selector, operation));
        registry.consumeApproval(operation);
    }

    function test_twoStepOwnershipPreventsPrematureTakeoverAndReinitialization() public {
        emergency.transferOwnership(STRANGER);
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(OPERATOR);
        emergency.acceptOwnership();
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        vm.prank(STRANGER);
        emergency.setOperator(STRANGER, true);
        vm.prank(STRANGER);
        emergency.acceptOwnership();
        vm.expectRevert(EmergencyPause.EmergencyPause_NotAuthorized.selector);
        emergency.setOperator(OPERATOR, true);
        vm.prank(STRANGER);
        emergency.setOperator(OPERATOR, false);
        vm.expectRevert(EmergencyPause.EmergencyPause_AlreadyInitialized.selector);
        emergency.initialize(address(this));
        assertEq(emergency.owner(), STRANGER);
    }
}

contract MultisigLifecycleTest is Test {
    uint256 internal constant KEY_A = 0xA123;
    uint256 internal constant KEY_B = 0xB123;
    uint256 internal constant KEY_C = 0xC123;
    MultisigGuardian internal guardian;
    GovernanceLifecycleProbe internal probe;
    address internal signerA;
    address internal signerB;
    address internal signerC;
    uint256 internal sequence;

    function setUp() public {
        vm.warp(1_000_000);
        signerA = vm.addr(KEY_A);
        signerB = vm.addr(KEY_B);
        signerC = vm.addr(KEY_C);
        address[] memory signers = new address[](3);
        signers[0] = signerA;
        signers[1] = signerB;
        signers[2] = signerC;
        guardian = new MultisigGuardian(signers, 2);
        probe = new GovernanceLifecycleProbe();
    }

    function _digest(bytes32 operation, uint64 deadline) internal view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256("ERC7943-FundKit MultisigGuardian"),
                keccak256("1"),
                block.chainid,
                address(guardian)
            )
        );
        bytes32 body = keccak256(
            abi.encode(
                keccak256("Approve(bytes32 opHash,uint64 sigDeadline,uint64 configEpoch)"),
                operation,
                deadline,
                guardian.configEpoch()
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, body));
    }

    function _signature(uint256 key, bytes32 operation, uint64 deadline)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, _digest(operation, deadline));
        return abi.encodePacked(r, s, v);
    }

    function _bundle(bytes32 operation, uint64 deadline) internal view returns (bytes[] memory signatures) {
        signatures = new bytes[](2);
        signatures[0] = _signature(KEY_A, operation, deadline);
        signatures[1] = _signature(KEY_B, operation, deadline);
    }

    function _approve(bytes32 operation) internal {
        address[] memory signers = guardian.getSigners();
        uint16 threshold = guardian.threshold();
        for (uint256 i; i < threshold; ++i) {
            vm.prank(signers[i]);
            guardian.approve(operation);
        }
    }

    function _self(bytes memory data) internal {
        bytes32 salt = bytes32(++sequence);
        bytes32 operation = guardian.hashCall(address(guardian), 0, data, 0, salt);
        _approve(operation);
        guardian.execute(address(guardian), 0, data, 0, salt);
    }

    function _selfFailure(bytes memory data, bytes memory reason) internal {
        bytes32 salt = bytes32(++sequence);
        bytes32 operation = guardian.hashCall(address(guardian), 0, data, 0, salt);
        _approve(operation);
        uint64 oldEpoch = guardian.configEpoch();
        vm.expectRevert(abi.encodeWithSelector(MultisigGuardian.MultisigGuardian_CallFailed.selector, reason));
        guardian.execute(address(guardian), 0, data, 0, salt);
        assertTrue(guardian.isApproved(operation));
        assertEq(guardian.configEpoch(), oldEpoch);
    }

    /// @notice Real EIP-712 relay, direct voting, revocation, execution and epoch rotation.
    /// Independent three-bit model; 24 transitions per fuzz case, including rejected calls.
    function testFuzz_statefulApprovalEpochs(uint256 seed) public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 salt = keccak256("STATEFUL_APPROVAL");
        bytes32 operation = guardian.hashCall(address(probe),0,data,0,salt);
        address[3] memory signers = [signerA,signerB,signerC];
        uint256[3] memory keys = [KEY_A,KEY_B,KEY_C];
        uint256 votes; uint256 veto; uint256 executions; bool consumed;
        uint16 threshold = 2; uint64 epoch = guardian.configEpoch();
        for (uint256 i; i < 24; ++i) {
            uint256 x = uint256(keccak256(abi.encode(seed,i)));
            uint256 op = x%5; uint256 index = (x/5)%3; uint256 bit = 1<<index;
            bool voted = votes & bit != 0;
            if (op == 0) {
                if (consumed) vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
                else if (voted) vm.expectRevert(MultisigGuardian.MultisigGuardian_AlreadyApproved.selector);
                vm.prank(signers[index]); guardian.approve(operation);
                if (!consumed && !voted) votes |= bit;
            } else if (op == 1) {
                bool rejected = consumed || (!voted && veto & bit != 0);
                if (consumed) vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
                else if (rejected) vm.expectRevert(MultisigGuardian.MultisigGuardian_InvalidParam.selector);
                vm.prank(signers[index]); guardian.revoke(operation);
                if (!rejected) { votes &= ~bit; veto |= bit; }
            } else if (op == 2) {
                bytes[] memory signatures = new bytes[](1);
                signatures[0] = _signature(keys[index],operation,0);
                bool rejected = consumed || veto & bit != 0;
                if (consumed) vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
                else if (rejected) vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
                uint16 added = guardian.approveBySigs(operation,0,signatures);
                if (!rejected) { assertEq(added,voted ? 0 : 1); votes |= bit; }
            } else if (op == 3) {
                uint256 count = (votes&1) + ((votes>>1)&1) + ((votes>>2)&1);
                bool allowed = !consumed && count >= threshold;
                if (!allowed) vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
                guardian.execute(address(probe),0,data,0,salt);
                if (allowed) { votes = 0; veto = 0; consumed = true; ++executions; }
            } else {
                bytes32 old = operation;
                threshold = uint16(1+(x/15)%3);
                _self(abi.encodeCall(guardian.setThreshold,(threshold)));
                ++epoch; operation = guardian.hashCall(address(probe),0,data,0,salt);
                assertNotEq(operation,old); votes = 0; veto = 0; consumed = false;
                (uint16 stale,uint8 staleStatus) = guardian.approvalsOf(old);
                assertEq(stale,0); assertEq(staleStatus,0);
            }
            uint256 expected = (votes&1) + ((votes>>1)&1) + ((votes>>2)&1);
            (uint16 actual,uint8 status) = guardian.approvalsOf(operation);
            assertEq(actual,expected); assertEq(status,consumed ? 2 : expected>=threshold ? 1 : 0);
            assertEq(guardian.isApproved(operation),!consumed && expected>=threshold);
            assertEq(guardian.configEpoch(),epoch); assertEq(guardian.threshold(),threshold);
            assertEq(probe.count(),executions);
        }
    }

    function test_signedThresholdExecutesBoundCallAndConsumedSignaturesCannotReplay() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 operation = guardian.hashCall(address(probe), 0, data, 0, bytes32("SIGNED"));
        bytes[] memory signatures = _bundle(operation, uint64(vm.getBlockTimestamp() + 1 hours));
        uint64 deadline = uint64(vm.getBlockTimestamp() + 1 hours);
        assertEq(guardian.approveBySigs(operation, deadline, signatures), 2);
        guardian.execute(address(probe), 0, data, 0, bytes32("SIGNED"));
        assertEq(probe.count(), 1);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
        guardian.approveBySigs(operation, deadline, signatures);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
        vm.prank(signerA);
        guardian.approve(operation);
    }

    function test_duplicateSignatureBundleRollsBackAndExistingVotesAreNotDoubleCounted() public {
        bytes32 operation = keccak256("DUPLICATE");
        bytes[] memory signatures = _bundle(operation, 0);
        bytes memory signatureB = signatures[1];
        signatures[1] = signatures[0];
        vm.expectRevert(MultisigGuardian.MultisigGuardian_DuplicateSignerInBundle.selector);
        guardian.approveBySigs(operation, 0, signatures);
        (uint16 count, uint8 status) = guardian.approvalsOf(operation);
        assertEq(count, 0);
        assertEq(status, 0);
        vm.prank(signerA);
        guardian.approve(operation);
        signatures[1] = signatureB;
        assertEq(guardian.approveBySigs(operation, 0, signatures), 1);
        assertEq(guardian.approveBySigs(operation, 0, signatures), 0);
        (count, status) = guardian.approvalsOf(operation);
        assertEq(count, 2);
        assertEq(status, 1);
    }

    function test_revocationDropsBelowThresholdAndRemovedVoteCanBeRestored() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 operation = guardian.hashCall(address(probe), 0, data, 0, bytes32("REVOKE"));
        _approve(operation);
        vm.prank(signerA);
        guardian.revoke(operation);
        assertFalse(guardian.isApproved(operation));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        guardian.execute(address(probe), 0, data, 0, bytes32("REVOKE"));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_InvalidParam.selector);
        vm.prank(signerA);
        guardian.revoke(operation);
        vm.prank(signerA);
        guardian.approve(operation);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_AlreadyApproved.selector);
        vm.prank(signerA);
        guardian.approve(operation);
        guardian.execute(address(probe), 0, data, 0, bytes32("REVOKE"));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_Consumed.selector);
        vm.prank(signerA);
        guardian.revoke(operation);
        assertEq(probe.count(), 1);
    }

    function test_revokedRelayedSignatureCannotRestoreThreshold() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 salt = keccak256("SIGNATURE_REVOKE");
        bytes32 op = guardian.hashCall(address(probe), 0, data, 0, salt);
        bytes[] memory signatures = _bundle(op, 0);
        guardian.approveBySigs(op, 0, signatures);
        vm.prank(signerA);
        guardian.revoke(op);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(op, 0, signatures);
        (uint16 count, uint8 status) = guardian.approvalsOf(op);
        assertEq(count, 1);
        assertEq(status, 0);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        guardian.execute(address(probe), 0, data, 0, salt);
        vm.prank(signerA);
        guardian.approve(op);
        guardian.execute(address(probe), 0, data, 0, salt);
        assertEq(probe.count(), 1);
    }

    function test_preemptiveRevocationRejectsEntireRelayerBundle() public {
        bytes32 op = keccak256("PREEMPTIVE");
        bytes[] memory signatures = _bundle(op, 0);
        vm.prank(signerB);
        guardian.revoke(op);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(op, 0, signatures);
        (uint16 count, uint8 status) = guardian.approvalsOf(op);
        assertEq(count, 0);
        assertEq(status, 0);
        vm.prank(signerB);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_InvalidParam.selector);
        guardian.revoke(op);
        vm.prank(signerB);
        guardian.approve(op);
        vm.prank(signerB);
        guardian.revoke(op);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(op, 0, signatures);
    }

    function test_revocationIsScopedToOperationAndConfigurationEpoch() public {
        bytes32 op = keccak256("SCOPED_VETO");
        bytes32 other = keccak256("OTHER_OPERATION");
        bytes[] memory stale = _bundle(op, 0);
        vm.prank(signerA);
        guardian.revoke(op);
        assertEq(guardian.approveBySigs(other, 0, _bundle(other, 0)), 2);
        _self(abi.encodeCall(guardian.setThreshold, (uint16(3))));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(op, 0, stale);
        assertEq(guardian.approveBySigs(op, 0, _bundle(op, 0)), 2);
        assertFalse(guardian.isApproved(op));
        vm.prank(signerC);
        guardian.approve(op);
        assertTrue(guardian.isApproved(op));
    }

    function testFuzz_revocationCannotBeUndoneByAnyNewDeadline(uint64 rawDeadline) public {
        uint64 deadline = uint64(bound(rawDeadline, vm.getBlockTimestamp(), type(uint64).max));
        bytes32 op = keccak256("VETO_DEADLINE");
        vm.prank(signerA);
        guardian.revoke(op);
        bytes[] memory signatures = _bundle(op, deadline);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(op, deadline, signatures);
        assertFalse(guardian.isApproved(op));
    }

    function test_expiredMalformedNonSignerAndHighSSignaturesDoNotCreateApprovals() public {
        bytes32 operation = keccak256("INVALID_SIGNATURES");
        uint64 deadline = uint64(vm.getBlockTimestamp() - 1);
        bytes[] memory signatures = _bundle(operation, deadline);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_Expired.selector);
        guardian.approveBySigs(operation, deadline, signatures);
        signatures = new bytes[](0);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_InvalidParam.selector);
        guardian.approveBySigs(operation, 0, signatures);
        signatures = new bytes[](1);
        signatures[0] = hex"abcd";
        vm.expectRevert(MultisigGuardian.MultisigGuardian_InvalidParam.selector);
        guardian.approveBySigs(operation, 0, signatures);
        signatures[0] = _signature(0xDEAD, operation, 0);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(operation, 0, signatures);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY_A, _digest(operation, 0));
        uint256 highS = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141 - uint256(s);
        signatures[0] = abi.encodePacked(r, bytes32(highS), uint8(v == 27 ? 28 : 27));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(operation, 0, signatures);
        signatures[0] = abi.encodePacked(r, s, uint8(31));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(operation, 0, signatures);
        (uint16 count,) = guardian.approvalsOf(operation);
        assertEq(count, 0);
    }

    function test_signaturesCannotCrossChainOrConfigurationEpoch() public {
        // Explicit IDs avoid optimizer rematerialization of block.chainid across the cheatcode.
        vm.chainId(101);
        bytes32 operation = keccak256("DOMAIN_BOUND");
        bytes[] memory signatures = _bundle(operation, 0);
        vm.chainId(102);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(operation, 0, signatures);
        vm.chainId(101);
        guardian.approveBySigs(operation, 0, signatures);
        uint64 epoch = guardian.configEpoch();
        _self(abi.encodeCall(guardian.setThreshold, (uint16(3))));
        assertEq(guardian.configEpoch(), epoch + 1);
        assertFalse(guardian.isApproved(operation));
        vm.expectRevert(MultisigGuardian.MultisigGuardian_BadSignature.selector);
        guardian.approveBySigs(operation, 0, signatures);
    }

    function test_signerRotationUsesRealSelfGovernanceAndCannotLeaveThresholdUnreachable() public {
        address fourth = vm.addr(0xD123);
        _self(abi.encodeCall(guardian.addSigner, (fourth)));
        assertEq(guardian.signerCount(), 4);
        _self(abi.encodeCall(guardian.removeSigner, (signerC)));
        assertEq(guardian.signerIndex1(signerC), 0);
        assertEq(guardian.signerIndex1(fourth), 3); // swap-removal updates the bitmap index.
        _self(abi.encodeCall(guardian.setThreshold, (uint16(3))));
        _selfFailure(
            abi.encodeCall(guardian.removeSigner, (fourth)),
            abi.encodeWithSelector(MultisigGuardian.MultisigGuardian_InvalidThreshold.selector)
        );
        assertEq(guardian.signerCount(), 3);
        assertEq(guardian.signerIndex1(fourth), 3);
        _self(abi.encodeCall(guardian.setThreshold, (uint16(2))));
        _self(abi.encodeCall(guardian.removeSigner, (fourth)));
        assertEq(guardian.signerCount(), 2);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotSigner.selector);
        vm.prank(fourth);
        guardian.approve(keccak256("NO_LONGER_SIGNER"));
    }

    function test_replacingSignerSetRemovesOldAuthorityAndRejectsDuplicatesAtomically() public {
        address[] memory next = new address[](2);
        next[0] = signerB;
        next[1] = signerC;
        _self(abi.encodeCall(guardian.setSigners, (next, uint16(2))));
        assertEq(guardian.signerIndex1(signerA), 0);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotSigner.selector);
        vm.prank(signerA);
        guardian.revoke(keccak256("STALE"));
        next[1] = signerB;
        _selfFailure(
            abi.encodeCall(guardian.setSigners, (next, uint16(2))),
            abi.encodeWithSelector(MultisigGuardian.MultisigGuardian_SignerExists.selector)
        );
        assertEq(guardian.signerCount(), 2);
        assertGt(guardian.signerIndex1(signerC), 0);
        _selfFailure(
            abi.encodeCall(guardian.setThreshold, (uint16(0))),
            abi.encodeWithSelector(MultisigGuardian.MultisigGuardian_InvalidThreshold.selector)
        );
    }

    function test_consumersMustBeApprovedThroughMultisigAndConsumptionIsOneShot() public {
        address consumer = address(0xC0DE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(signerA);
        guardian.setConsumer(consumer, true);
        _self(abi.encodeCall(guardian.setConsumer, (consumer, true)));
        bytes32 operation = keccak256("CONSUME");
        _approve(operation);
        vm.prank(consumer);
        guardian.consumeApproval(operation);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        vm.prank(consumer);
        guardian.consumeApproval(operation);
        _self(abi.encodeCall(guardian.setConsumer, (consumer, false)));
        bytes32 later = keccak256("AFTER_REVOKE");
        _approve(later);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(consumer);
        guardian.consumeApproval(later);
        assertTrue(guardian.isApproved(later));
    }

    function test_genericExecutionBindsValueTargetDataAndDeadline() public {
        vm.deal(address(guardian), 3 ether);
        bytes32 salt = bytes32("VALUE");
        uint64 deadline = uint64(vm.getBlockTimestamp() + 10);
        bytes32 operation = guardian.hashCall(address(probe), 1 ether, bytes(""), deadline, salt);
        _approve(operation);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        guardian.execute(address(probe), 2 ether, bytes(""), deadline, salt);
        guardian.execute(address(probe), 1 ether, bytes(""), deadline, salt);
        assertEq(address(probe).balance, 1 ether);
        assertEq(address(guardian).balance, 2 ether);
        bytes memory data = abi.encodeCall(probe.step, ());
        operation = guardian.hashCall(address(probe), 0, data, deadline, salt);
        _approve(operation);
        vm.warp(uint256(deadline) + 1);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_Expired.selector);
        guardian.execute(address(probe), 0, data, deadline, salt);
        assertTrue(guardian.isApproved(operation));
    }

    function test_failedExternalCallRestoresApprovalAndCanBeRetriedAfterFix() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 salt = bytes32("RETRY");
        bytes32 operation = guardian.hashCall(address(probe), 0, data, 0, salt);
        _approve(operation);
        probe.setFail(true);
        vm.expectRevert(
            abi.encodeWithSelector(
                MultisigGuardian.MultisigGuardian_CallFailed.selector,
                abi.encodeWithSelector(GovernanceLifecycleProbe.ActionFailed.selector)
            )
        );
        guardian.execute(address(probe), 0, data, 0, salt);
        assertTrue(guardian.isApproved(operation));
        assertEq(probe.count(), 0);
        probe.setFail(false);
        guardian.execute(address(probe), 0, data, 0, salt);
        assertEq(probe.count(), 1);
        assertFalse(guardian.isApproved(operation));
    }
}

contract TimelockLifecycleTest is Test {
    TimelockController internal timelock;
    GovernanceLifecycleProbe internal probe;
    uint64 internal constant DELAY = 1 days;
    address internal constant STRANGER = address(0xBAD);

    function setUp() public {
        vm.warp(1_000_000);
        address[] memory proposers = new address[](1);
        proposers[0] = address(this);
        address[] memory executors = new address[](1);
        executors[0] = address(0);
        timelock = new TimelockController(DELAY, proposers, executors, address(this));
        probe = new GovernanceLifecycleProbe();
    }

    function _schedule(address target, bytes memory data, bytes32 predecessor, bytes32 salt)
        internal
        returns (bytes32 id)
    {
        timelock.schedule(target, 0, data, predecessor, salt, DELAY);
        return timelock.hashOperation(target, 0, data, predecessor, salt);
    }

    function test_cancelAndRescheduleRespectDelayAndAuthorization() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 salt = bytes32("CANCEL");
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        vm.prank(STRANGER);
        timelock.schedule(address(probe), 0, data, bytes32(0), salt, DELAY);
        vm.expectRevert(
            abi.encodeWithSelector(TimelockController.Timelock_InsufficientDelay.selector, uint64(0), DELAY)
        );
        timelock.schedule(address(probe), 0, data, bytes32(0), salt, 0);
        bytes32 id = _schedule(address(probe), data, bytes32(0), salt);
        vm.expectRevert(
            abi.encodeWithSelector(TimelockController.Timelock_OperationAlreadyScheduled.selector, id)
        );
        timelock.schedule(address(probe), 0, data, bytes32(0), salt, DELAY);
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        vm.prank(STRANGER);
        timelock.cancel(id);
        timelock.cancel(id);
        assertFalse(timelock.isOperation(id));
        vm.expectRevert(
            abi.encodeWithSelector(TimelockController.Timelock_OperationNotScheduled.selector, id)
        );
        timelock.execute(address(probe), 0, data, bytes32(0), salt);
        _schedule(address(probe), data, bytes32(0), salt);
        uint64 readyAt = timelock.getTimestamp(id);
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.Timelock_OperationNotReady.selector,
                id,
                readyAt,
                uint64(vm.getBlockTimestamp())
            )
        );
        timelock.execute(address(probe), 0, data, bytes32(0), salt);
        vm.warp(readyAt);
        vm.prank(STRANGER);
        timelock.execute(address(probe), 0, data, bytes32(0), salt);
        assertEq(probe.count(), 1);
        vm.expectRevert(abi.encodeWithSelector(TimelockController.Timelock_OperationDone.selector, id));
        timelock.cancel(id);
    }

    function test_dependencyMustExecuteBeforeReadyChild() public {
        bytes memory data = abi.encodeCall(probe.step, ());
        bytes32 parent = _schedule(address(probe), data, bytes32(0), bytes32("PARENT"));
        bytes32 child = _schedule(address(probe), data, parent, bytes32("CHILD"));
        vm.warp(vm.getBlockTimestamp() + DELAY);
        vm.expectRevert(
            abi.encodeWithSelector(TimelockController.Timelock_MissingDependency.selector, parent)
        );
        timelock.execute(address(probe), 0, data, parent, bytes32("CHILD"));
        assertTrue(timelock.isOperationReady(child));
        timelock.execute(address(probe), 0, data, bytes32(0), bytes32("PARENT"));
        timelock.execute(address(probe), 0, data, parent, bytes32("CHILD"));
        assertEq(probe.count(), 2);
        assertTrue(timelock.isOperationDone(child));
    }

    function test_batchFailureRollsBackPriorCallsAndConsumptionThenCanRetry() public {
        GovernanceLifecycleProbe second = new GovernanceLifecycleProbe();
        second.setFail(true);
        address[] memory targets = new address[](2);
        targets[0] = address(probe);
        targets[1] = address(second);
        uint256[] memory values = new uint256[](2);
        bytes[] memory datas = new bytes[](2);
        datas[0] = abi.encodeCall(probe.step, ());
        datas[1] = abi.encodeCall(second.step, ());
        bytes32 salt = bytes32("BATCH");
        timelock.scheduleBatch(targets, values, datas, bytes32(0), salt, DELAY);
        bytes32 id = timelock.hashOperationBatch(targets, values, datas, bytes32(0), salt);
        vm.warp(vm.getBlockTimestamp() + DELAY);
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.Timelock_CallFailed.selector,
                uint256(1),
                address(second),
                abi.encodeWithSelector(GovernanceLifecycleProbe.ActionFailed.selector)
            )
        );
        timelock.executeBatch(targets, values, datas, bytes32(0), salt);
        assertEq(probe.count(), 0);
        assertEq(second.count(), 0);
        assertTrue(timelock.isOperationReady(id));
        second.setFail(false);
        timelock.executeBatch(targets, values, datas, bytes32(0), salt);
        assertEq(probe.count(), 1);
        assertEq(second.count(), 1);
        assertTrue(timelock.isOperationDone(id));
    }

    function test_reentrantExecutionCannotConsumeAnotherReadyOperation() public {
        bytes memory inner = abi.encodeCall(probe.step, ());
        bytes32 innerId = _schedule(address(probe), inner, bytes32(0), bytes32("INNER"));
        bytes memory recursive =
            abi.encodeCall(
            timelock.execute, (address(probe), uint256(0), inner, bytes32(0), bytes32("INNER"))
        );
        GovernanceLifecycleProbe callback = new GovernanceLifecycleProbe();
        bytes memory outer = abi.encodeCall(callback.callback, (address(timelock), recursive));
        _schedule(address(callback), outer, bytes32(0), bytes32("OUTER"));
        vm.warp(vm.getBlockTimestamp() + DELAY);
        timelock.execute(address(callback), 0, outer, bytes32(0), bytes32("OUTER"));
        assertFalse(callback.callbackSucceeded());
        assertEq(callback.callbackError(), FundKitErrors.FundKit_NotAuthorized.selector);
        assertEq(probe.count(), 0);
        assertTrue(timelock.isOperationReady(innerId));
        timelock.execute(address(probe), 0, inner, bytes32(0), bytes32("INNER"));
        assertEq(probe.count(), 1);
    }

    function test_delayCanOnlyChangeByScheduledSelfCall() public {
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        timelock.updateMinDelay(2 days);
        bytes memory data = abi.encodeCall(timelock.updateMinDelay, (uint64(2 days)));
        _schedule(address(timelock), data, bytes32(0), bytes32("DELAY"));
        vm.warp(vm.getBlockTimestamp() + DELAY);
        timelock.execute(address(timelock), 0, data, bytes32(0), bytes32("DELAY"));
        bytes memory work = abi.encodeCall(probe.step, ());
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.Timelock_InsufficientDelay.selector, DELAY, uint64(2 days)
            )
        );
        timelock.schedule(address(probe), 0, work, bytes32(0), bytes32("NEW"), DELAY);
    }

    function test_executorRevocationAndRenunciationDoNotOpenOtherRoles() public {
        bytes32 role = timelock.EXECUTOR_ROLE();
        timelock.revokeRole(role, address(0));
        timelock.grantRole(role, STRANGER);
        bytes memory data = abi.encodeCall(probe.step, ());
        _schedule(address(probe), data, bytes32(0), bytes32("EXECUTOR"));
        vm.warp(vm.getBlockTimestamp() + DELAY);
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        timelock.execute(address(probe), 0, data, bytes32(0), bytes32("EXECUTOR"));
        vm.prank(STRANGER);
        timelock.execute(address(probe), 0, data, bytes32(0), bytes32("EXECUTOR"));
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        timelock.renounceRole(role, STRANGER);
        vm.prank(STRANGER);
        timelock.renounceRole(role, STRANGER);
        assertFalse(timelock.hasRole(role, STRANGER));
        vm.expectRevert(TimelockController.Timelock_NotAuthorized.selector);
        vm.prank(STRANGER);
        timelock.grantRole(role, STRANGER);
    }
}

contract RoleLifecycleTest is Test {
    RoleManager internal roles;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA1);

    function setUp() public {
        roles = new RoleManager(address(this));
    }

    function test_pendingAcceptanceCancelRevokeAndRenounceEnforceAccountConsent() public {
        bytes32 role = roles.GUARDIAN_ROLE();
        roles.grantRole(role, ALICE);
        assertFalse(roles.hasRole(role, ALICE));
        vm.expectRevert(abi.encodeWithSelector(RoleManager.RoleManager_NotPending.selector, role, BOB));
        vm.prank(BOB);
        roles.acceptRole(role);
        roles.cancelPendingGrant(role, ALICE);
        vm.expectRevert(abi.encodeWithSelector(RoleManager.RoleManager_NotPending.selector, role, ALICE));
        vm.prank(ALICE);
        roles.acceptRole(role);
        roles.grantRole(role, ALICE);
        vm.prank(ALICE);
        roles.acceptRole(role);
        assertTrue(roles.hasRole(role, ALICE));
        assertFalse(roles.isPendingGrant(role, ALICE));
        roles.revokeRole(role, ALICE);
        assertFalse(roles.hasRole(role, ALICE));
        roles.grantRole(role, ALICE);
        vm.prank(ALICE);
        roles.renounceRole(role);
        assertFalse(roles.isPendingGrant(role, ALICE));
        roles.grantRole(role, ALICE);
        vm.prank(ALICE);
        roles.acceptRole(role);
        vm.prank(ALICE);
        roles.renounceRole(role);
        assertFalse(roles.hasRole(role, ALICE));
    }

    function test_batchGrantsAreAtomicForInvalidMemberAndAcceptanceRemainsIndividual() public {
        bytes32 role = roles.COMPLIANCE_OFFICER_ROLE();
        address[] memory accounts = new address[](3);
        accounts[0] = ALICE;
        accounts[1] = BOB;
        accounts[2] = address(0);
        vm.expectRevert(RoleManager.RoleManager_InvalidAccount.selector);
        roles.batchGrantRole(role, accounts);
        assertFalse(roles.isPendingGrant(role, ALICE));
        assertFalse(roles.isPendingGrant(role, BOB));
        accounts[2] = CAROL;
        roles.batchGrantRole(role, accounts);
        vm.prank(ALICE);
        roles.acceptRole(role);
        assertTrue(roles.hasRole(role, ALICE));
        assertFalse(roles.hasRole(role, BOB));
        roles.batchRevokeRole(role, accounts);
        assertFalse(roles.hasRole(role, ALICE));
        assertFalse(roles.isPendingGrant(role, BOB));
        roles.setRoleAcceptanceRequired(role, false);
        roles.batchGrantRole(role, accounts);
        assertTrue(roles.hasRole(role, ALICE) && roles.hasRole(role, BOB) && roles.hasRole(role, CAROL));
        accounts[2] = address(0);
        vm.expectRevert(RoleManager.RoleManager_InvalidAccount.selector);
        roles.batchRevokeRole(role, accounts);
        assertTrue(roles.hasRole(role, ALICE) && roles.hasRole(role, BOB));
    }

    function test_delegatedRoleAdminCanManageOnlyItsAssignedRole() public {
        bytes32 admin = keccak256("ISSUER_ADMIN");
        bytes32 publisher = keccak256("PROOF_PUBLISHER");
        roles.grantRole(admin, ALICE);
        roles.setRoleAdmin(publisher, admin);
        vm.prank(ALICE);
        roles.grantRole(publisher, BOB);
        assertTrue(roles.hasRole(publisher, BOB));
        vm.expectRevert(
            abi.encodeWithSelector(RoleManager.RoleManager_NotRoleAdmin.selector, publisher, admin)
        );
        vm.prank(BOB);
        roles.grantRole(publisher, CAROL);
        vm.expectRevert(
            abi.encodeWithSelector(RoleManager.RoleManager_NotRoleAdmin.selector, bytes32(0), bytes32(0))
        );
        vm.prank(ALICE);
        roles.grantRole(bytes32(0), ALICE);
        vm.prank(ALICE);
        roles.setRoleAcceptanceRequired(publisher, true);
        vm.prank(ALICE);
        roles.grantRole(publisher, CAROL);
        assertFalse(roles.hasRole(publisher, CAROL));
        vm.prank(CAROL);
        roles.acceptRole(publisher);
        assertTrue(roles.hasRole(publisher, CAROL));
    }

    function test_ownershipRotationAlsoClearsOldOwnersPendingAdminGrant() public {
        roles.setRoleAcceptanceRequired(bytes32(0), true);
        roles.revokeRole(bytes32(0), address(this));
        roles.grantRole(bytes32(0), address(this));
        assertTrue(roles.isPendingGrant(bytes32(0), address(this)));
        roles.transferOwnership(ALICE);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(BOB);
        roles.acceptOwnership();
        vm.prank(ALICE);
        roles.acceptOwnership();
        assertFalse(roles.hasRole(bytes32(0), address(this)));
        assertFalse(roles.isPendingGrant(bytes32(0), address(this)));
        vm.expectRevert(
            abi.encodeWithSelector(RoleManager.RoleManager_NotPending.selector, bytes32(0), address(this))
        );
        roles.acceptRole(bytes32(0));
        vm.expectRevert(RoleManager.RoleManager_AlreadyInitialized.selector);
        roles.initialize(address(this));
    }
}

contract RegistryLifecycleTest is Test {
    address internal constant OPERATOR = address(0x0F);
    address internal constant NEW_OWNER = address(0xABCD);
    bytes32 internal constant KIND = keccak256("CUSTODY_REPORT");

    function setUp() public {
        vm.warp(1_000_000);
    }

    function test_documentCorrectionsPreserveHistoryAndRejectBackdating() public {
        DocumentRegistry documents = new DocumentRegistry(address(this));
        documents.setOperator(OPERATOR, true);
        vm.prank(OPERATOR);
        documents.recordDocument(KIND, keccak256("FIRST"), 10);
        uint64 firstRecorded = uint64(vm.getBlockTimestamp());
        vm.warp(vm.getBlockTimestamp() + 10);
        vm.prank(OPERATOR);
        documents.recordDocument(KIND, keccak256("CORRECTION"), 10);
        vm.expectRevert(DocumentRegistry.DocumentRegistry_InvalidParam.selector);
        vm.prank(OPERATOR);
        documents.recordDocument(KIND, keccak256("BACKDATE"), 9);
        assertEq(documents.documentCount(KIND), 2);
        (bytes32 first, uint64 effective, uint64 recorded) = documents.documentAt(KIND, 0);
        assertEq(first, keccak256("FIRST"));
        assertEq(effective, 10);
        assertEq(recorded, firstRecorded);
        (bytes32 latest, uint64 latestEffective, uint64 latestRecorded) = documents.latestEntry(KIND);
        assertEq(latest, keccak256("CORRECTION"));
        assertEq(latestEffective, 10);
        assertEq(latestRecorded, vm.getBlockTimestamp());
        vm.expectRevert(DocumentRegistry.DocumentRegistry_InvalidParam.selector);
        documents.documentAt(KIND, 2);
    }

    function test_documentPauseRevocationAndOwnershipProtectPublication() public {
        DocumentRegistry documents = new DocumentRegistry(address(this));
        documents.setOperator(OPERATOR, true);
        documents.setPaused(true);
        vm.expectRevert(DocumentRegistry.DocumentRegistry_Paused.selector);
        vm.prank(OPERATOR);
        documents.recordDocument(KIND, keccak256("REPORT"), 10);
        documents.setPaused(false);
        documents.setOperator(OPERATOR, false);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        documents.recordDocument(KIND, keccak256("REPORT"), 10);
        documents.transferOwnership(NEW_OWNER);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        documents.acceptOwnership();
        vm.prank(NEW_OWNER);
        documents.acceptOwnership();
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        documents.recordDocument(KIND, keccak256("OLD_OWNER"), 10);
        vm.prank(NEW_OWNER);
        documents.recordDocument(KIND, keccak256("NEW_OWNER"), 10);
        (bytes32 hash,) = documents.latestDocument(KIND);
        assertEq(hash, keccak256("NEW_OWNER"));
    }

    function test_proofRoleAuthorizationCanBeRevokedAndEvidenceCannotRegress() public {
        RoleManager roles = new RoleManager(address(this));
        ProofRegistry proofs = new ProofRegistry(address(this), address(roles));
        bytes32 publisher = keccak256("PROOF_PUBLISHER");
        roles.grantRole(publisher, OPERATOR);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("FIRST"), 10, keccak256("META"));
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("CORRECTION"), 10, bytes32(0));
        vm.expectRevert(ProofRegistry.ProofRegistry_EffectiveDateNotMonotonic.selector);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("BACKDATE"), 9, bytes32(0));
        (bytes32 hash, uint64 date, bytes32 meta) = proofs.latestProof(KIND);
        assertEq(hash, keccak256("CORRECTION"));
        assertEq(date, 10);
        assertEq(meta, bytes32(0));
        assertEq(proofs.latestRecordedAt(KIND), vm.getBlockTimestamp());
        roles.revokeRole(publisher, OPERATOR);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("REVOKED"), 11, bytes32(0));
        roles.grantRole(bytes32(0), OPERATOR);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("ADMIN"), 11, bytes32(0));
    }

    function test_proofOperatorCannotReplaceAuthorityAndOwnershipNeedsAcceptance() public {
        ProofRegistry proofs = new ProofRegistry(address(this), address(0));
        proofs.setOperator(OPERATOR, true);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        proofs.setRoleManager(OPERATOR);
        proofs.setPaused(true);
        vm.expectRevert(ProofRegistry.ProofRegistry_Paused.selector);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("PAUSED"), 1, bytes32(0));
        proofs.setPaused(false);
        proofs.transferOwnership(NEW_OWNER);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        proofs.acceptOwnership();
        vm.prank(NEW_OWNER);
        proofs.acceptOwnership();
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        proofs.setOperator(OPERATOR, false);
        vm.prank(NEW_OWNER);
        proofs.setOperator(OPERATOR, false);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(OPERATOR);
        proofs.recordProof(KIND, keccak256("REVOKED"), 1, bytes32(0));
        vm.prank(NEW_OWNER);
        proofs.recordProof(KIND, keccak256("OWNER"), 1, bytes32(0));
    }
}
