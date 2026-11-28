// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
test/integration/NavOracleEIP712.t.sol

Audit-grade integration tests for:
- NavOracle EIP-712 signed NAV attestations:
  - verifySignedNav() view verification
  - submitNav(nav, sig, ref) path
  - submitSignedNav(abi.encode(SignedNav), ref) path
  - replay protection (usedNonce)
  - signature usage deadline (sigDeadline)
  - pause behavior
  - signer rotation behavior
  - strict epoch monotonicity, non-decreasing timestamp, validUntil sanity
  - low-s malleability guard

- FundManager consumption of NAV:
  - reverts on stale NAV via validUntil expiry
  - reverts on stale NAV via maxNavAgeSeconds freshness
  - succeeds after a fresh signed NAV update

Assumptions:
- NAV scale is 1e18.
- settlementAsset has decimals=18 (MockERC20).
*/

import {Test} from "forge-std/Test.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

import {NavOracle} from "src/oracle/NavOracle.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";

import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract NavOracleEIP712IntegrationTest is Test {
    // Mirror NavOracle event for expectEmit
    event NavUpdated(uint256 nav1e18, uint64 timestamp, uint32 epoch, uint64 validUntil, bytes32 ref);

    address internal constant ALICE = address(0xA11CE);

    uint256 internal constant NAV_1E18 = 1e18;

    // EIP-712 constants (must match NavOracle.sol)
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant NAME_HASH = keccak256("FundKit NavOracle");
    bytes32 internal constant VERSION_HASH = keccak256("1");

    bytes32 internal constant NAV_ATTESTATION_TYPEHASH = keccak256(
        "NavAttestation(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil,uint256 nonce,uint64 sigDeadline)"
    );

    // secp256k1 curve order (for malleability test)
    uint256 internal constant SECP256K1N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    // ─────────────────────────────────────────────────────────────────────────────
    // System under test
    // ─────────────────────────────────────────────────────────────────────────────

    uint256 internal signerPk;
    address internal signer;

    NavOracle internal oracle;

    MockERC20 internal asset;
    ComplianceAllowAll internal compliance;
    CompliantFundShare internal share;
    FundManager internal fm;

    uint32 internal epoch;

    function setUp() public {
        vm.warp(1_000_000);
        // Deterministic signer
        signerPk = 0xBEEF_1234;
        signer = vm.addr(signerPk);

        // Deploy oracle with signer configured
        oracle = new NavOracle(address(this), signer);

        // Minimal system for FundManager consumption tests
        asset = new MockERC20("Settlement", "SET");
        compliance = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share";
        p.symbol = "FSH";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0);
        p.fundManager = address(0); // temporary; set to FundManager after deploy
        p.compliance = address(compliance);
        p.freeze = address(0);
        p.forced = address(0);
        p.navOracle = address(oracle);
        p.custodyOracle = address(0);
        p.yieldModule = address(0);
        p.settlementQueue = address(0);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        share = new CompliantFundShare(p);

        fm = new FundManager(
            address(this),
            address(asset),
            address(share),
            address(oracle),
            address(0), // queue
            address(0), // custody
            address(0), // treasury => defaults to address(fm)
            address(0), // feeRecipient
            0 // INSTANT mode
        );

        share.setFundManager(address(fm));

        // Fund ALICE and approve FundManager
        asset.mint(ALICE, 1_000_000 ether);
        vm.prank(ALICE);
        asset.approve(address(fm), type(uint256).max);

        // Set initial NAV via signed submission (epoch=1, timestamp=now, validUntil=0)
        epoch = 1;
        FundKitTypes.NavData memory nav0 = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);
        _submitNavSigned(nav0, 111, uint64(vm.getBlockTimestamp() + 1 days), bytes32("INIT"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712 helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function _makeNav(uint256 nav1e18, uint64 ts, uint32 e, uint64 validUntil)
        internal
        pure
        returns (FundKitTypes.NavData memory nav)
    {
        nav = FundKitTypes.NavData({nav1e18: nav1e18, timestamp: ts, epoch: e, validUntil: validUntil});
    }

    function _domainSeparator(address verifyingContract) internal view returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, verifyingContract)
        );
    }

    function _structHash(FundKitTypes.NavData memory nav, uint256 nonce, uint64 sigDeadline)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                NAV_ATTESTATION_TYPEHASH,
                nav.nav1e18,
                nav.timestamp,
                nav.epoch,
                nav.validUntil,
                nonce,
                sigDeadline
            )
        );
    }

    function _digest(
        address verifyingContract,
        FundKitTypes.NavData memory nav,
        uint256 nonce,
        uint64 sigDeadline
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                "\x19\x01", _domainSeparator(verifyingContract), _structHash(nav, nonce, sigDeadline)
            )
        );
    }

    function _signNav(
        uint256 pk,
        address verifyingContract,
        FundKitTypes.NavData memory nav,
        uint256 nonce,
        uint64 sigDeadline
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 d = _digest(verifyingContract, nav, nonce, sigDeadline);
        (v, r, s) = vm.sign(pk, d);
    }

    function _encodeSigTuple(uint256 nonce, uint64 sigDeadline, uint8 v, bytes32 r, bytes32 s)
        internal
        pure
        returns (bytes memory)
    {
        // Must match NavOracle expectation: abi.encode(uint256,uint64,uint8,bytes32,bytes32) => 160 bytes
        return abi.encode(nonce, sigDeadline, v, r, s);
    }

    function _submitNavSigned(FundKitTypes.NavData memory nav, uint256 nonce, uint64 sigDeadline, bytes32 ref)
        internal
    {
        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);
        oracle.submitNav(nav, sig, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Oracle: verifySignedNav (view)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_verifySignedNav_returnsTrue_forValidSignature_unusedNonce_and_notExpired() public view {
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), 10, 0);

        uint256 nonce = 999;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 hours);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        bool ok = oracle.verifySignedNav(nav, sig);
        assertTrue(ok, "verifySignedNav must return true for valid, unused nonce");
    }

    function test_verifySignedNav_returnsFalse_forExpiredSigDeadline() public {
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), 11, 0);

        uint256 nonce = 1000;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp()); // deadline is now

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.warp(vm.getBlockTimestamp() + 1);

        bool ok = oracle.verifySignedNav(nav, sig);
        assertTrue(!ok, "verifySignedNav must return false when deadline expired");
    }

    function test_verifySignedNav_returnsFalse_forMalformedSigLength() public view {
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), 12, 0);

        bool ok0 = oracle.verifySignedNav(nav, hex"");
        assertTrue(!ok0, "empty sig must be false");

        bool ok1 = oracle.verifySignedNav(nav, new bytes(159));
        assertTrue(!ok1, "bad-length sig must be false");

        bool ok2 = oracle.verifySignedNav(nav, new bytes(161));
        assertTrue(!ok2, "bad-length sig must be false");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Oracle: submitNav (EIP-712)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_submitNav_updatesLatest_marksNonceUsed_and_preventsReplay() public {
        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        uint256 nonce = 2001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.expectEmit(false, false, false, true, address(oracle));
        emit NavUpdated(nav.nav1e18, nav.timestamp, nav.epoch, nav.validUntil, bytes32("NAV1"));

        oracle.submitNav(nav, sig, bytes32("NAV1"));

        FundKitTypes.NavData memory latest = oracle.latest();
        assertEq(latest.nav1e18, nav.nav1e18, "latest.nav1e18 mismatch");
        assertEq(latest.timestamp, nav.timestamp, "latest.timestamp mismatch");
        assertEq(latest.epoch, nav.epoch, "latest.epoch mismatch");
        assertEq(latest.validUntil, nav.validUntil, "latest.validUntil mismatch");

        assertTrue(oracle.usedNonce(signer, nonce), "nonce must be marked used");

        // verifySignedNav must now return false for same nonce (view checks nonce when provided)
        bool ok = oracle.verifySignedNav(nav, sig);
        assertTrue(!ok, "verifySignedNav must be false after nonce consumed");

        // Replay must revert
        vm.expectRevert(NavOracle.NavOracle_ReplayedNonce.selector);
        oracle.submitNav(nav, sig, bytes32("REPLAY"));
    }

    function test_submitNav_revertsBadSignature_forWrongSigner() public {
        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        uint256 nonce = 3001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        // Sign with an unrelated key
        uint256 otherPk = 0xCAFE;
        (uint8 v, bytes32 r, bytes32 s) = _signNav(otherPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.expectRevert(NavOracle.NavOracle_BadSignature.selector);
        oracle.submitNav(nav, sig, bytes32("BAD_SIGNER"));
    }

    function test_submitNav_revertsBadSignature_forExpiredSigDeadline() public {
        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        uint256 nonce = 3002;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp()); // expires at current timestamp

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.warp(vm.getBlockTimestamp() + 1);

        vm.expectRevert(NavOracle.NavOracle_BadSignature.selector);
        oracle.submitNav(nav, sig, bytes32("EXPIRED_SIG"));
    }

    function test_submitNav_revertsBadSignature_forMalformedSigLength() public {
        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        vm.expectRevert(NavOracle.NavOracle_BadSignature.selector);
        oracle.submitNav(nav, hex"", bytes32("BAD_LEN"));
    }

    function test_submitNav_revertsInvalidAddress_whenSignerIsZero() public {
        oracle.setSigner(address(0));

        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        uint256 nonce = 4001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.expectRevert(NavOracle.NavOracle_InvalidAddress.selector);
        oracle.submitNav(nav, sig, bytes32("NO_SIGNER"));
    }

    function test_submitNav_revertsPaused() public {
        oracle.setPaused(true);

        epoch += 1;
        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), epoch, 0);

        uint256 nonce = 4002;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.expectRevert(NavOracle.NavOracle_Paused.selector);
        oracle.submitNav(nav, sig, bytes32("PAUSED"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Oracle: apply rules (monotonicity + validUntil sanity)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_submitNav_revertsEpochNotMonotonic_whenEpochDoesNotIncrease() public {
        FundKitTypes.NavData memory latest = oracle.latest();

        // epoch equal to latest -> revert
        FundKitTypes.NavData memory navEq =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), latest.epoch, 0);
        uint256 nonce1 = 5001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);
        (uint8 v1, bytes32 r1, bytes32 s1) = _signNav(signerPk, address(oracle), navEq, nonce1, sigDeadline);
        bytes memory sig1 = _encodeSigTuple(nonce1, sigDeadline, v1, r1, s1);

        vm.expectRevert(NavOracle.NavOracle_EpochNotMonotonic.selector);
        oracle.submitNav(navEq, sig1, bytes32("EPOCH_EQ"));

        // epoch smaller -> revert
        FundKitTypes.NavData memory navSm =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), latest.epoch - 1, 0);
        uint256 nonce2 = 5002;
        (uint8 v2, bytes32 r2, bytes32 s2) = _signNav(signerPk, address(oracle), navSm, nonce2, sigDeadline);
        bytes memory sig2 = _encodeSigTuple(nonce2, sigDeadline, v2, r2, s2);

        vm.expectRevert(NavOracle.NavOracle_EpochNotMonotonic.selector);
        oracle.submitNav(navSm, sig2, bytes32("EPOCH_SM"));
    }

    function test_submitNav_allowsEqualTimestamp_but_revertsTimestampNotMonotonic_onDecrease() public {
        FundKitTypes.NavData memory prev = oracle.latest();

        // Equal timestamp is allowed, but epoch must increase
        FundKitTypes.NavData memory navEqTs = _makeNav(NAV_1E18, prev.timestamp, prev.epoch + 1, 0);
        uint256 nonce1 = 6001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);
        _submitNavWithNonce(navEqTs, nonce1, sigDeadline, bytes32("EQ_TS_OK"));

        // Now try decreasing timestamp (prev.timestamp - 1)
        FundKitTypes.NavData memory nowLatest = oracle.latest();
        FundKitTypes.NavData memory navDecTs =
            _makeNav(NAV_1E18, nowLatest.timestamp - 1, nowLatest.epoch + 1, 0);

        uint256 nonce2 = 6002;
        (uint8 v2, bytes32 r2, bytes32 s2) =
            _signNav(signerPk, address(oracle), navDecTs, nonce2, sigDeadline);
        bytes memory sig2 = _encodeSigTuple(nonce2, sigDeadline, v2, r2, s2);

        vm.expectRevert(NavOracle.NavOracle_TimestampNotMonotonic.selector);
        oracle.submitNav(navDecTs, sig2, bytes32("DEC_TS"));
    }

    function test_submitNav_revertsInvalidParam_whenValidUntilBeforeTimestamp() public {
        FundKitTypes.NavData memory prev = oracle.latest();

        uint64 ts = prev.timestamp + 10;
        uint64 vu = ts - 1; // invalid: validUntil < timestamp (and != 0)

        FundKitTypes.NavData memory nav = _makeNav(NAV_1E18, ts, prev.epoch + 1, vu);
        uint256 nonce = 7001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        vm.expectRevert(NavOracle.NavOracle_InvalidParam.selector);
        oracle.submitNav(nav, sig, bytes32("BAD_VU"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Oracle: submitSignedNav (abi.encode(SignedNav))
    // ─────────────────────────────────────────────────────────────────────────────

    function test_submitSignedNav_acceptsAbiEncodedSignedNav_and_consumesNonce() public {
        FundKitTypes.NavData memory prev = oracle.latest();
        vm.warp(uint256(prev.timestamp) + 1);
        FundKitTypes.NavData memory nav =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), prev.epoch + 1, 0);

        uint256 nonce = 8001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);

        NavOracle.SignedNav memory sn =
            NavOracle.SignedNav({nav: nav, nonce: nonce, sigDeadline: sigDeadline, v: v, r: r, s: s});

        bytes memory packed = abi.encode(sn);

        oracle.submitSignedNav(packed, bytes32("SIGNED_NAV"));

        FundKitTypes.NavData memory latest = oracle.latest();
        assertEq(latest.epoch, nav.epoch, "epoch mismatch");
        assertTrue(oracle.usedNonce(signer, nonce), "nonce must be consumed");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Oracle: low-s malleability guard
    // ─────────────────────────────────────────────────────────────────────────────

    function test_submitNav_rejectsHighS_malleableSignature() public {
        FundKitTypes.NavData memory prev = oracle.latest();
        vm.warp(uint256(prev.timestamp) + 1);
        FundKitTypes.NavData memory nav =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), prev.epoch + 1, 0);

        uint256 nonce = 9001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);

        uint256 sUint = uint256(s);
        // Create the "high-s" twin signature: (r, n - s), flip v
        uint256 sHigh = SECP256K1N - sUint;
        bytes32 sHighB32 = bytes32(sHigh);
        uint8 vFlip = (v == 27) ? 28 : 27;

        bytes memory sigHigh = _encodeSigTuple(nonce, sigDeadline, vFlip, r, sHighB32);

        // Oracle must reject high-s (malleable) signatures
        vm.expectRevert(NavOracle.NavOracle_BadSignature.selector);
        oracle.submitNav(nav, sigHigh, bytes32("HIGH_S"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Signer rotation behavior
    // ─────────────────────────────────────────────────────────────────────────────

    function test_signerRotation_invalidatesOldSignature_and_nonceTrackingIsPerSigner() public {
        FundKitTypes.NavData memory prev = oracle.latest();
        vm.warp(uint256(prev.timestamp) + 1);
        FundKitTypes.NavData memory nav =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), prev.epoch + 1, 0);

        uint256 nonce = 10_001;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        // Signature under old signer
        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);

        // Rotate signer
        uint256 newPk = 0xD00D;
        address newSigner = vm.addr(newPk);
        oracle.setSigner(newSigner);

        // Old signature must now fail
        vm.expectRevert(NavOracle.NavOracle_BadSignature.selector);
        oracle.submitNav(nav, sig, bytes32("OLD_SIG_FAIL"));

        // The local nonce is namespaced by the new signer generation.
        nonce = oracle.signingNonce(uint192(nonce));
        (uint8 v2, bytes32 r2, bytes32 s2) = _signNav(newPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig2 = _encodeSigTuple(nonce, sigDeadline, v2, r2, s2);

        oracle.submitNav(nav, sig2, bytes32("NEW_SIG_OK"));

        assertTrue(oracle.usedNonce(newSigner, nonce), "nonce must be consumed for new signer");
        // Note: usedNonce(oldSigner, nonce) may be false if never used by old signer.
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // FundManager consumption: stale NAV via validUntil + maxNavAgeSeconds
    // ─────────────────────────────────────────────────────────────────────────────

    function test_fundManager_deposit_revertsStaleNAV_whenValidUntilExpired() public {
        // Update NAV with validUntil a few seconds in the future
        FundKitTypes.NavData memory prev = oracle.latest();
        uint64 ts = uint64(vm.getBlockTimestamp()); // monotonic wrt latest; allowed equal
        FundKitTypes.NavData memory nav =
            _makeNav(NAV_1E18, ts, prev.epoch + 1, uint64(vm.getBlockTimestamp() + 5));

        _submitNavSigned(nav, 20_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("VU_SET"));

        // Advance beyond validUntil
        vm.warp(vm.getBlockTimestamp() + 6);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        fm.deposit(100 ether, ALICE, 0);
    }

    function test_fundManager_deposit_revertsStaleNAV_whenMaxNavAgeExceeded() public {
        // Enforce freshness
        fm.setNavFreshness(10);

        // Warp beyond max age relative to current oracle.latest().timestamp
        vm.warp(vm.getBlockTimestamp() + 11);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        fm.deposit(100 ether, ALICE, 0);
    }

    function test_fundManager_deposit_succeeds_afterFreshSignedNavUpdate() public {
        // Enforce freshness, then make it stale
        fm.setNavFreshness(10);
        vm.warp(vm.getBlockTimestamp() + 11);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_StaleNAV.selector);
        fm.deposit(100 ether, ALICE, 0);

        // Refresh NAV with a signed update whose timestamp == current vm.getBlockTimestamp() (monotonic)
        FundKitTypes.NavData memory prev = oracle.latest();
        FundKitTypes.NavData memory navFresh =
            _makeNav(NAV_1E18, uint64(vm.getBlockTimestamp()), prev.epoch + 1, 0);

        _submitNavSigned(navFresh, 30_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("FRESH"));

        // Now deposit should succeed
        uint256 assetsIn = 100 ether;
        vm.prank(ALICE);
        uint256 sharesOut = fm.deposit(assetsIn, ALICE, 0);

        assertEq(sharesOut, assetsIn, "NAV=1e18 and fee=0 => sharesOut must equal assetsIn");
        assertEq(share.balanceOf(ALICE), assetsIn, "shares not minted");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Internal helper to submit with a given nonce (keeps tests readable)
    // ─────────────────────────────────────────────────────────────────────────────

    function _submitNavWithNonce(
        FundKitTypes.NavData memory nav,
        uint256 nonce,
        uint64 sigDeadline,
        bytes32 ref
    ) internal {
        (uint8 v, bytes32 r, bytes32 s) = _signNav(signerPk, address(oracle), nav, nonce, sigDeadline);
        bytes memory sig = _encodeSigTuple(nonce, sigDeadline, v, r, s);
        oracle.submitNav(nav, sig, ref);
    }
}
