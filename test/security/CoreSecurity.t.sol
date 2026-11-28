// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FundKitTestBase} from "../utils/FundKitTestBase.t.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";
import {CompliantFundShare, IERC7943Fungible} from "src/core/CompliantFundShare.sol";
import {ComplianceModule} from "src/compliance/ComplianceModule.sol";
import {IdentityAttestation} from "src/compliance/IdentityAttestation.sol";
import {RoleManager} from "src/access/RoleManager.sol";
import {MultisigGuardian} from "src/governance/MultisigGuardian.sol";
import {TimelockController} from "src/governance/TimelockController.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {CustodyOracle} from "src/oracle/CustodyOracle.sol";
import {IComplianceModule} from "src/interfaces/fundkit/IComplianceModule.sol";

contract MalformedCompliance {
    function moduleId() external pure returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // Return a non-canonical ABI bool; a nonzero word is not sufficient.
    fallback() external {
        assembly ("memory-safe") {
            mstore(0, 2)
            return(0, 32)
        }
    }
}

contract ReentrantCompliance is IComplianceModule {
    CompliantFundShare immutable token;

    constructor(CompliantFundShare token_) {
        token = token_;
    }

    function moduleId() external pure returns (bytes32) {
        return FundKitTypes.MODULE_COMPLIANCE;
    }

    function apiVersion() external pure returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    function canTransact(address) external pure returns (bool) {
        return true;
    }

    function canTransfer(address, address, uint256) external pure returns (bool) {
        return true;
    }

    function transferStatus(address, address, uint256)
        external
        pure
        returns (bool, FundKitTypes.BlockReason)
    {
        return (true, FundKitTypes.BlockReason.OK);
    }

    function onTransfer(address, address, uint256) external {
        token.transfer(address(0xABCD), 1);
    }
    function onMint(address, uint256) external pure {}
    function onBurn(address, uint256) external pure {}
    function onForcedTransfer(address, address, uint256) external pure {}
}

contract CoreSecurityTest is FundKitTestBase {
    function setUp() public {
        _deployCore();
    }

    function test_erc7943EligibilityIndependentOfBalanceAndPause() public {
        token.pauseTransfers(true);
        assertTrue(token.canSend(BOB));
        assertTrue(token.canReceive(BOB));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
        token.pauseTransfers(false);
        assertTrue(token.canTransfer(BOB, ALICE, type(uint256).max));
        vm.expectRevert(
            abi.encodeWithSelector(CompliantFundShare.ERC20InsufficientBalance.selector, BOB, 1, 0)
        );
        vm.prank(BOB);
        token.transfer(ALICE, 1);
    }

    function test_malformedBoolRejectedByViewsAndTransfers() public {
        token.setComplianceModule(address(new MalformedCompliance()));
        assertFalse(token.canSend(ALICE));
        assertFalse(token.canReceive(BOB));
        assertFalse(token.canTransfer(ALICE, BOB, 1));
        vm.expectRevert(abi.encodeWithSelector(IERC7943Fungible.ERC7943CannotSend.selector, ALICE));
        vm.prank(ALICE);
        token.transfer(BOB, 1);
    }

    function test_lowGasViewReturnsFalseWithoutCallingModule() public view {
        (bool ok, bytes memory data) =
            address(token).staticcall{gas: 35_000}(abi.encodeCall(token.canSend, (ALICE)));
        assertTrue(ok);
        assertFalse(abi.decode(data, (bool)));
    }

    function test_transferHookReentrancyRollsBackEverything() public {
        ReentrantCompliance evil = new ReentrantCompliance(token);
        token.mint(address(evil), 2);
        token.setComplianceModule(address(evil));
        vm.expectRevert(CompliantFundShare.Share_Reentrancy.selector);
        vm.prank(ALICE);
        token.transfer(BOB, 10);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(BOB), 0);
        assertEq(token.balanceOf(address(evil)), 2);
    }

    function test_escrowCannotReceiveUnsolicitedSharesOrBeSeized() public {
        vm.prank(ALICE);
        assertFalse(token.canTransfer(ALICE, address(this), 1));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(ALICE);
        token.transfer(address(this), 1);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.forcedTransfer(ALICE, address(this), 1);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.setFrozenTokens(address(this), 1);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        freezeManager.adminSetFrozenTokens(address(this), 1, bytes32("CASE"));
    }

    function test_freezeAdminPathEmitsCanonicalTokenEvent() public {
        vm.expectEmit(true, false, false, true, address(token));
        emit IERC7943Fungible.Frozen(ALICE, 500);
        freezeManager.adminSetFrozenTokens(ALICE, 500, bytes32("CASE"));
        assertEq(token.getFrozenTokens(ALICE), 500);
    }

    function test_forcedSelfTransferCannotUnlockFrozenBalance() public {
        token.setFrozenTokens(ALICE, 100);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        token.forcedTransfer(ALICE, ALICE, 10);
        assertEq(token.getFrozenTokens(ALICE), 100);
    }

    function test_supplyNonceDetectsRoundTripSupplyChanges() public {
        uint256 start = token.supplyNonce();
        vm.warp(1000);
        token.mint(BOB, 10);
        assertEq(token.lastSupplyChangeTimestamp(), 1000);
        vm.warp(1001);
        token.burn(BOB, 10);
        assertEq(token.lastSupplyChangeTimestamp(), 1001);
        assertEq(token.totalSupply(), 100);
        assertEq(token.supplyNonce(), start + 2);
    }

    function test_fundManagerBindingCannotChangeAfterIssuance() public {
        vm.expectRevert(FundKitErrors.FundKit_InvalidMode.selector);
        token.setFundManager(BOB);
    }

    function _permitSignature(uint256 privateKey, address spender, uint256 value, uint256 deadline)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        address holder = vm.addr(privateKey);
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
                ),
                holder,
                spender,
                value,
                token.nonces(holder),
                deadline
            )
        );
        return
            vm.sign(privateKey, keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash)));
    }

    function test_permitRejectsReplayAndWrongChain() public {
        uint256 key = 0x1234;
        address holder = vm.addr(key);
        uint256 deadline = vm.getBlockTimestamp() + 100;
        (uint8 v, bytes32 r, bytes32 s) = _permitSignature(key, BOB, 7, deadline);
        token.permit(holder, BOB, 7, deadline, v, r, s);
        assertEq(token.allowance(holder, BOB), 7);
        assertEq(token.nonces(holder), 1);
        vm.expectRevert(CompliantFundShare.Share_InvalidPermit.selector);
        token.permit(holder, BOB, 7, deadline, v, r, s);
        (v, r, s) = _permitSignature(key, BOB, 9, deadline);
        vm.chainId(block.chainid + 1);
        vm.expectRevert(CompliantFundShare.Share_InvalidPermit.selector);
        token.permit(holder, BOB, 9, deadline, v, r, s);
    }

    function test_permitRejectsExpiredAndHighS() public {
        uint256 deadline = vm.getBlockTimestamp() + 100;
        (uint8 v, bytes32 r, bytes32 s) = _permitSignature(0x1234, BOB, 7, deadline);
        address holder = vm.addr(0x1234);
        bytes32 highS =
            bytes32(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141 - uint256(s));
        vm.expectRevert(CompliantFundShare.Share_InvalidPermit.selector);
        token.permit(holder, BOB, 7, deadline, v == 27 ? 28 : 27, r, highS);
        vm.warp(deadline + 1);
        vm.expectRevert(CompliantFundShare.Share_InvalidPermit.selector);
        token.permit(holder, BOB, 7, deadline, v, r, s);
    }

    function test_guardianCanPauseButCannotUnpause() public {
        RoleManager roles = new RoleManager(address(this));
        token.setRoleManager(address(roles));
        bytes32 role = roles.GUARDIAN_ROLE();
        roles.setRoleAcceptanceRequired(role, false);
        roles.grantRole(role, BOB);
        vm.prank(BOB);
        token.pauseTransfers(true);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(BOB);
        token.pauseTransfers(false);
        token.pauseTransfers(false);
        assertFalse(token.transfersPaused());
    }

    function test_roleCannotBypassConfiguredManagerAccounting() public {
        RoleManager roles = new RoleManager(address(this));
        token.setRoleManager(address(roles));
        roles.grantRole(roles.FUND_MANAGER_ROLE(), BOB);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(BOB);
        token.mint(BOB, 1);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(BOB);
        token.burn(ALICE, 1);
    }

    function test_selfTransferAtHoldingCapDoesNotAddBalance() public {
        ComplianceModule compliance = new ComplianceModule(address(this), address(token));
        compliance.setPolicy(1 | (1 << 3));
        compliance.setIdentityPacked(ALICE, uint256(1) << 24);
        compliance.setAccountHoldingCap(ALICE, 100);
        token.setComplianceModule(address(compliance));
        assertTrue(token.canTransfer(ALICE, ALICE, 100));
        vm.prank(ALICE);
        token.transfer(ALICE, 100);
        assertEq(token.balanceOf(ALICE), 100);
    }

    function test_mandatoryExpiryAndDailyCounterWidthAreEnforced() public {
        ComplianceModule compliance = new ComplianceModule(address(this), address(token));
        compliance.setIdentityPacked(ALICE, uint256(1) << 24);
        compliance.setIdentityPacked(BOB, uint256(1) << 24);
        compliance.setPolicy(3 | (uint256(1) << 136));
        assertFalse(compliance.canTransact(ALICE));
        compliance.setPolicy(1 | (1 << 4));
        compliance.setAccountDailyOutCap(ALICE, type(uint256).max);
        assertFalse(compliance.canTransfer(ALICE, BOB, uint256(type(uint224).max) + 1));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        vm.prank(address(token));
        compliance.onTransfer(ALICE, BOB, uint256(type(uint224).max) + 1);
    }
}

contract GuardianCounter {
    uint256 public count;

    function increment() external {
        ++count;
    }
}

contract GovernanceSecurityTest is Test {
    address constant A = address(0xA1);
    address constant B = address(0xB2);

    function _guardian() internal returns (MultisigGuardian guardian) {
        address[] memory signers = new address[](2);
        signers[0] = A;
        signers[1] = B;
        guardian = new MultisigGuardian(signers, 2);
    }

    function test_ownershipRotationRemovesOldDefaultAdmin() public {
        RoleManager roles = new RoleManager(address(this));
        roles.transferOwnership(A);
        vm.prank(A);
        roles.acceptOwnership();
        assertFalse(roles.hasRole(bytes32(0), address(this)));
        assertTrue(roles.hasRole(bytes32(0), A));
        vm.expectRevert();
        roles.grantRole(keccak256("FUND_MANAGER"), B);
    }

    function test_onlyExecutorCanBeOpen() public {
        address[] memory proposers = new address[](1);
        proposers[0] = address(this);
        address[] memory executors = new address[](1);
        executors[0] = address(0);
        TimelockController lock = new TimelockController(1 days, proposers, executors, address(this));
        assertTrue(lock.hasRole(lock.EXECUTOR_ROLE(), A));
        bytes32 proposer = lock.PROPOSER_ROLE();
        assertFalse(lock.hasRole(proposer, A));
        vm.expectRevert(TimelockController.Timelock_InvalidAddress.selector);
        lock.grantRole(proposer, address(0));
    }

    function test_approvalCannotBeGriefConsumed() public {
        MultisigGuardian guardian = _guardian();
        bytes32 hash = keccak256("FORCED_OP");
        vm.prank(A);
        guardian.approve(hash);
        vm.prank(B);
        guardian.approve(hash);
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        guardian.consumeApproval(hash);
        assertTrue(guardian.isApproved(hash));
    }

    function test_multisigExecutionRequiresThresholdAndCannotReplay() public {
        MultisigGuardian guardian = _guardian();
        GuardianCounter counter = new GuardianCounter();
        bytes memory data = abi.encodeCall(counter.increment, ());
        bytes32 hash = guardian.hashCall(address(counter), 0, data, 0, bytes32("ONE"));
        vm.prank(A);
        guardian.approve(hash);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        guardian.execute(address(counter), 0, data, 0, bytes32("ONE"));
        vm.prank(B);
        guardian.approve(hash);
        guardian.execute(address(counter), 0, data, 0, bytes32("ONE"));
        assertEq(counter.count(), 1);
        vm.expectRevert(MultisigGuardian.MultisigGuardian_NotApproved.selector);
        guardian.execute(address(counter), 0, data, 0, bytes32("ONE"));
    }
}

contract IdentitySecurityTest is Test {
    IdentityAttestation internal identity;
    uint256 constant KEY = 0xA123;
    address constant ALICE = address(0xA11CE);

    function setUp() public {
        vm.warp(1_000_000);
        identity = new IdentityAttestation(address(this));
        identity.setProviderSigner(1, vm.addr(KEY));
    }

    function _payload() internal view returns (FundKitTypes.PackedIdentity memory) {
        return FundKitTypes.PackedIdentity(
            (uint256(1) << 24) | (uint256(vm.getBlockTimestamp() + 1 days) << 56) | (uint256(1) << 96)
        );
    }

    function _signature(FundKitTypes.PackedIdentity memory payload) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Register(address account,uint256 payload,uint32 providerId,uint256 nonce,uint256 deadline)"
                ),
                ALICE,
                payload.data,
                uint32(1),
                identity.nonce(ALICE, 1),
                uint256(type(uint64).max)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(KEY, keccak256(abi.encodePacked("\x19\x01", identity.domainSeparator(), structHash)));
        return abi.encodePacked(r, s, v);
    }

    function test_registrationReplayFails() public {
        FundKitTypes.PackedIdentity memory payload = _payload();
        bytes memory sig = _signature(payload);
        identity.register(ALICE, payload, type(uint64).max, sig);
        assertEq(identity.identityOf(ALICE).data, payload.data);
        vm.expectRevert(IdentityAttestation.Identity_BadSignature.selector);
        identity.register(ALICE, payload, type(uint64).max, sig);
    }

    function test_revocationInvalidatesPreissuedSignaturesEvenAfterUnblock() public {
        FundKitTypes.PackedIdentity memory payload = _payload();
        bytes memory sig = _signature(payload);
        identity.setRegistrationBlocked(ALICE, true);
        assertEq(identity.identityOf(ALICE).data, uint256(2) << 24);
        identity.setRegistrationBlocked(ALICE, false);
        vm.expectRevert(IdentityAttestation.Identity_BadSignature.selector);
        identity.register(ALICE, payload, type(uint64).max, sig);
    }

    function test_rotateAwayAndBackCannotRestoreOldSignaturesOrIdentity() public {
        FundKitTypes.PackedIdentity memory payload = _payload();
        bytes memory oldSig = _signature(payload);
        identity.register(ALICE, payload, type(uint64).max, oldSig);
        bytes memory pending = _signature(payload);
        identity.setProviderSigner(1, address(0xBEEF));
        assertEq(identity.identityOf(ALICE).data, 0);
        identity.setProviderSigner(1, vm.addr(KEY));
        assertEq(identity.identityOf(ALICE).data, 0);
        vm.expectRevert(IdentityAttestation.Identity_BadSignature.selector);
        identity.register(ALICE, payload, type(uint64).max, pending);
    }

    function test_adminOverrideCannotBeOverwrittenByProvider() public {
        FundKitTypes.PackedIdentity memory payload = _payload();
        bytes memory sig = _signature(payload);
        identity.adminSetIdentity(ALICE, FundKitTypes.PackedIdentity(uint256(2) << 24));
        vm.expectRevert(FundKitErrors.FundKit_NotAuthorized.selector);
        identity.register(ALICE, payload, type(uint64).max, sig);
        identity.clearAdminIdentity(ALICE);
        vm.expectRevert(IdentityAttestation.Identity_BadSignature.selector);
        identity.register(ALICE, payload, type(uint64).max, sig);
    }
}

contract OracleGenerationSecurityTest is Test {
    uint256 constant KEY = 0xBEEF;

    function setUp() public {
        vm.warp(1_000_000);
    }

    function _domain(string memory name, address verifying) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256(bytes(name)),
                keccak256("1"),
                block.chainid,
                verifying
            )
        );
    }

    function test_navRotationInvalidatesUnusedSignaturesWhenKeyRestored() public {
        NavOracle nav = new NavOracle(address(this), vm.addr(KEY));
        FundKitTypes.NavData memory data = FundKitTypes.NavData(1e18, uint64(vm.getBlockTimestamp()), 1, 0);
        uint64 deadline = uint64(vm.getBlockTimestamp() + 1 days);
        bytes32 typeHash = keccak256(
            "NavAttestation(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil,uint256 nonce,uint64 sigDeadline)"
        );
        bytes32 domain = _domain("FundKit NavOracle", address(nav));
        bytes32 h = keccak256(
            abi.encode(
                typeHash, data.nav1e18, data.timestamp, data.epoch, data.validUntil, uint256(7), deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, keccak256(abi.encodePacked("\x19\x01", domain, h)));
        nav.setSigner(address(0));
        nav.setSigner(vm.addr(KEY));
        assertFalse(nav.verifySignedNav(data, abi.encode(uint256(7), deadline, v, r, s)));
        uint256 nonce = nav.signingNonce(7);
        assertEq(nonce >> 192, 2);
        h = keccak256(
            abi.encode(typeHash, data.nav1e18, data.timestamp, data.epoch, data.validUntil, nonce, deadline)
        );
        (v, r, s) = vm.sign(KEY, keccak256(abi.encodePacked("\x19\x01", domain, h)));
        nav.submitNav(data, abi.encode(nonce, deadline, v, r, s), bytes32("FRESH"));
        assertEq(nav.latest().epoch, 1);
    }

    function test_custodyRotationInvalidatesUnusedSignaturesWhenKeyRestored() public {
        CustodyOracle custody = new CustodyOracle(address(this), vm.addr(KEY), 1 days);
        FundKitTypes.CustodyData memory data =
            FundKitTypes.CustodyData(100e6, uint64(vm.getBlockTimestamp()), keccak256("REPORT"));
        uint64 deadline = uint64(vm.getBlockTimestamp() + 1 days);
        bytes32 typeHash = keccak256(
            "CustodyAttestation(uint256 totalUnderlyingAssets,uint64 asOfTimestamp,bytes32 reportHash,uint256 nonce,uint64 sigDeadline)"
        );
        bytes32 domain = _domain("FundKit CustodyOracle", address(custody));
        bytes32 h = keccak256(
            abi.encode(
                typeHash,
                data.totalUnderlyingAssets,
                data.asOfTimestamp,
                data.reportHash,
                uint256(7),
                deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, keccak256(abi.encodePacked("\x19\x01", domain, h)));
        CustodyOracle.SignedCustody memory sc = CustodyOracle.SignedCustody(data, 7, deadline, v, r, s);
        custody.setSigner(address(0));
        custody.setSigner(vm.addr(KEY));
        (bool ok,) = custody.verifySignedCustody(abi.encode(sc));
        assertFalse(ok);
        sc.nonce = custody.signingNonce(7);
        h = keccak256(
            abi.encode(
                typeHash, data.totalUnderlyingAssets, data.asOfTimestamp, data.reportHash, sc.nonce, deadline
            )
        );
        (sc.v, sc.r, sc.s) = vm.sign(KEY, keccak256(abi.encodePacked("\x19\x01", domain, h)));
        custody.submitSignedCustody(abi.encode(sc), bytes32("FRESH"));
        (ok,) = custody.verifySignedCustody(abi.encode(sc));
        assertFalse(ok);
    }

    function test_futureZeroAndEmptyReportsRejectedAndPausedIsNotFresh() public {
        CustodyOracle custody = new CustodyOracle(address(this), vm.addr(KEY), 0);
        vm.expectRevert(CustodyOracle.CustodyOracle_InvalidParam.selector);
        custody.setCustody(
            FundKitTypes.CustodyData(1, uint64(vm.getBlockTimestamp() + 1), keccak256("REPORT")),
            bytes32("REF")
        );
        vm.expectRevert(CustodyOracle.CustodyOracle_InvalidParam.selector);
        custody.setCustody(
            FundKitTypes.CustodyData(1, uint64(vm.getBlockTimestamp()), bytes32(0)), bytes32("REF")
        );
        custody.setCustody(
            FundKitTypes.CustodyData(100e6, uint64(vm.getBlockTimestamp()), keccak256("REPORT")),
            bytes32("REF")
        );
        assertTrue(custody.isFresh(0));
        assertEq(custody.maxShareSupplyForDecimals(2e18, 6, 18), 50e18);
        custody.setPaused(true);
        assertFalse(custody.isFresh(0));
        NavOracle nav = new NavOracle(address(this), vm.addr(KEY));
        vm.expectRevert(NavOracle.NavOracle_InvalidParam.selector);
        nav.setNav(FundKitTypes.NavData(1e18, 0, 1, 0), bytes32("REF"));
        vm.expectRevert(NavOracle.NavOracle_InvalidParam.selector);
        nav.setNav(FundKitTypes.NavData(1e18, uint64(vm.getBlockTimestamp() + 1), 1, 0), bytes32("REF"));
    }

    function testFuzz_custodyVerificationMalformedInputDoesNotRevert(bytes calldata blob) public {
        CustodyOracle custody = new CustodyOracle(address(this), vm.addr(KEY), 1 days);
        custody.verifySignedCustody(blob);
    }
}
