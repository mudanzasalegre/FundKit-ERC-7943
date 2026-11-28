// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/*
test/integration/OracleAndCustody.t.sol

Audit-grade integration tests for:

1) CustodyOracle (EIP-712 signed custody attestations)
   - verifySignedCustody(): signature verification (view)
   - submitSignedCustody(): state update, nonce consumption, replay prevention
   - pause behavior
   - signer rotation behavior
   - monotonic asOfTimestamp (non-decreasing)
   - isFresh() semantics:
        * rejects future timestamps
        * respects explicit maxAgeSeconds override
        * if maxAgeSeconds == 0 uses defaultMaxAgeSeconds
        * if defaultMaxAgeSeconds == 0 then "exists == fresh"

2) FundManager custody enforcement (integration)
   - Instant mode: deposit/redeem MUST revert before moving funds/burning shares if custody is not fresh
   - Queued mode: processDeposit/processRedeem MUST revert if custody is not fresh
   - "oracle missing" with enforcement enabled => CustodyNotFresh
   - stale custody => CustodyNotFresh; refresh custody => operations succeed

Assumptions:
- settlementAsset has decimals=18
- NAV is fixed at 1e18 for deterministic conversions (shares == assets when fees = 0)
*/

import {Test} from "forge-std/Test.sol";

import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";

import {NavOracle} from "src/oracle/NavOracle.sol";
import {CustodyOracle} from "src/oracle/CustodyOracle.sol";

import {FundManager} from "src/fund/FundManager.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";

import {ComplianceAllowAll} from "test/mocks/ComplianceMocks.sol";
import {MockERC20} from "test/mocks/MockERC20.sol";

contract OracleAndCustodyIntegrationTest is Test {
    // Mirror CustodyOracle event for expectEmit
    event CustodyUpdated(
        uint256 totalUnderlyingAssets, uint64 asOfTimestamp, bytes32 reportHash, bytes32 ref
    );

    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    uint256 internal constant NAV_1E18 = 1e18;

    // EIP-712 constants (must match CustodyOracle.sol)
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant NAME_HASH = keccak256("FundKit CustodyOracle");
    bytes32 internal constant VERSION_HASH = keccak256("1");

    bytes32 internal constant CUSTODY_ATTESTATION_TYPEHASH = keccak256(
        "CustodyAttestation(uint256 totalUnderlyingAssets,uint64 asOfTimestamp,bytes32 reportHash,uint256 nonce,uint64 sigDeadline)"
    );

    // ─────────────────────────────────────────────────────────────────────────────
    // Custody Oracle under test
    // ─────────────────────────────────────────────────────────────────────────────

    uint256 internal signerPk;
    address internal signer;

    CustodyOracle internal custody;

    // ─────────────────────────────────────────────────────────────────────────────
    // Instant system (FundManager in INSTANT mode)
    // ─────────────────────────────────────────────────────────────────────────────

    MockERC20 internal assetI;
    CompliantFundShare internal shareI;
    NavOracle internal navI;
    FundManager internal fmI;

    // ─────────────────────────────────────────────────────────────────────────────
    // Queued system (FundManager in QUEUED mode + SettlementQueue)
    // ─────────────────────────────────────────────────────────────────────────────

    MockERC20 internal assetQ;
    CompliantFundShare internal shareQ;
    NavOracle internal navQ;
    FundManager internal fmQ;
    SettlementQueue internal queue;

    // ─────────────────────────────────────────────────────────────────────────────
    // Setup
    // ─────────────────────────────────────────────────────────────────────────────

    function setUp() public {
        // Foundry defaults vm.getBlockTimestamp() to 1. Several tests in this suite perform
        // subtractions from vm.getBlockTimestamp() (e.g., `vm.getBlockTimestamp() - 100`).
        // Without an initial warp, those would underflow and revert, masking the
        // intended assertions.
        vm.warp(1_000_000);

        signerPk = 0xC0FFEE_1234;
        signer = vm.addr(signerPk);

        // defaultMaxAgeSeconds = 1 hour
        custody = new CustodyOracle(address(this), signer, 3600);

        _deployInstantSystem();
        _deployQueuedSystem();
    }

    function _deployInstantSystem() internal {
        assetI = new MockERC20("Settlement Instant", "SETI");

        navI = new NavOracle(address(this), address(0));
        _setNav(navI, NAV_1E18, 1, uint64(vm.getBlockTimestamp()), 0);

        ComplianceAllowAll allowAll = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share Instant";
        p.symbol = "FSHI";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0);
        p.fundManager = address(0); // set to fm after deploy
        p.compliance = address(allowAll);
        p.freeze = address(0);
        p.forced = address(0);
        p.navOracle = address(navI);
        p.custodyOracle = address(custody);
        p.yieldModule = address(0);
        p.settlementQueue = address(0);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        shareI = new CompliantFundShare(p);

        fmI = new FundManager(
            address(this), // owner
            address(assetI),
            address(shareI),
            address(navI),
            address(0), // queue
            address(custody),
            address(0), // treasury => defaults to address(fmI)
            address(0), // feeRecipient
            0 // INSTANT
        );

        shareI.setFundManager(address(fmI));

        // Seed ALICE
        assetI.mint(ALICE, 1_000_000 ether);
        vm.startPrank(ALICE);
        assetI.approve(address(fmI), type(uint256).max);
        shareI.approve(address(fmI), type(uint256).max);
        vm.stopPrank();
    }

    function _deployQueuedSystem() internal {
        assetQ = new MockERC20("Settlement Queued", "SETQ");

        navQ = new NavOracle(address(this), address(0));
        _setNav(navQ, NAV_1E18, 1, uint64(vm.getBlockTimestamp()), 0);

        // Queue first with manager unset; set manager after FundManager deployment
        queue = new SettlementQueue(address(this), address(0));

        ComplianceAllowAll allowAll = new ComplianceAllowAll();

        CompliantFundShare.InitParams memory p;
        p.name = "Fund Share Queued";
        p.symbol = "FSHQ";
        p.decimals = 18;
        p.owner = address(this);
        p.roleManager = address(0);
        p.fundManager = address(0); // set to fm after deploy
        p.compliance = address(allowAll);
        p.freeze = address(0);
        p.forced = address(0);
        p.navOracle = address(navQ);
        p.custodyOracle = address(custody);
        p.yieldModule = address(0);
        p.settlementQueue = address(queue);
        p.proofRegistry = address(0);
        p.documentRegistry = address(0);
        p.guardian = address(0);

        shareQ = new CompliantFundShare(p);

        fmQ = new FundManager(
            address(this), // owner
            address(assetQ),
            address(shareQ),
            address(navQ),
            address(queue),
            address(custody),
            address(0), // treasury => defaults to address(fmQ)
            address(0),
            1 // QUEUED
        );

        shareQ.setFundManager(address(fmQ));

        // Now authorize FundManager as queue manager
        queue.setManager(address(fmQ));

        // Seed ALICE
        assetQ.mint(ALICE, 1_000_000 ether);
        vm.startPrank(ALICE);
        assetQ.approve(address(fmQ), type(uint256).max);
        shareQ.approve(address(fmQ), type(uint256).max);
        vm.stopPrank();
    }

    function _setNav(NavOracle oracle, uint256 nav1e18, uint32 epoch, uint64 ts, uint64 validUntil) internal {
        FundKitTypes.NavData memory nav =
            FundKitTypes.NavData({nav1e18: nav1e18, timestamp: ts, epoch: epoch, validUntil: validUntil});
        oracle.setNav(nav, bytes32("NAV"));
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // EIP-712 helpers (Custody)
    // ─────────────────────────────────────────────────────────────────────────────

    function _domainSeparator(address verifyingContract) internal view returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, verifyingContract)
        );
    }

    function _structHash(FundKitTypes.CustodyData memory data, uint256 nonce, uint64 sigDeadline)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                CUSTODY_ATTESTATION_TYPEHASH,
                data.totalUnderlyingAssets,
                data.asOfTimestamp,
                data.reportHash,
                nonce,
                sigDeadline
            )
        );
    }

    function _digest(
        address verifyingContract,
        FundKitTypes.CustodyData memory data,
        uint256 nonce,
        uint64 sigDeadline
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                "\x19\x01", _domainSeparator(verifyingContract), _structHash(data, nonce, sigDeadline)
            )
        );
    }

    function _makeSignedCustody(
        uint256 pk,
        address verifyingContract,
        FundKitTypes.CustodyData memory data,
        uint256 nonce,
        uint64 sigDeadline
    ) internal view returns (bytes memory) {
        bytes32 d = _digest(verifyingContract, data, nonce, sigDeadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, d);

        CustodyOracle.SignedCustody memory sc = CustodyOracle.SignedCustody({
            data: data, nonce: nonce, sigDeadline: sigDeadline, v: v, r: r, s: s
        });

        return abi.encode(sc);
    }

    function _makeCustodyData(uint256 totalUnderlyingAssets, uint64 asOfTimestamp, bytes32 reportHash)
        internal
        pure
        returns (FundKitTypes.CustodyData memory)
    {
        return FundKitTypes.CustodyData({
            totalUnderlyingAssets: totalUnderlyingAssets, asOfTimestamp: asOfTimestamp, reportHash: reportHash
        });
    }

    function _submitCustody(
        FundKitTypes.CustodyData memory data,
        uint256 nonce,
        uint64 sigDeadline,
        bytes32 ref
    ) internal {
        bytes memory blob = _makeSignedCustody(signerPk, address(custody), data, nonce, sigDeadline);
        custody.submitSignedCustody(blob, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // CustodyOracle: verifySignedCustody (view)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_verifySignedCustody_returnsTrue_and_returnsData_forValidSignature_unusedNonce_and_notExpired()
        public
        view
    {
        FundKitTypes.CustodyData memory data =
            _makeCustodyData(1234 ether, uint64(vm.getBlockTimestamp()), keccak256("RPT"));
        uint256 nonce = 111;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 hours);

        bytes memory blob = _makeSignedCustody(signerPk, address(custody), data, nonce, sigDeadline);

        (bool ok, FundKitTypes.CustodyData memory out) = custody.verifySignedCustody(blob);

        assertTrue(ok, "verifySignedCustody must return true for valid signature and unused nonce");
        assertEq(out.totalUnderlyingAssets, data.totalUnderlyingAssets, "data.totalUnderlyingAssets mismatch");
        assertEq(out.asOfTimestamp, data.asOfTimestamp, "data.asOfTimestamp mismatch");
        assertEq(out.reportHash, data.reportHash, "data.reportHash mismatch");
    }

    function test_verifySignedCustody_returnsFalse_whenSigDeadlineExpired() public {
        FundKitTypes.CustodyData memory data =
            _makeCustodyData(999 ether, uint64(vm.getBlockTimestamp()), keccak256("RPT2"));
        uint256 nonce = 222;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp()); // expires at current timestamp

        bytes memory blob = _makeSignedCustody(signerPk, address(custody), data, nonce, sigDeadline);

        vm.warp(vm.getBlockTimestamp() + 1);

        (bool ok,) = custody.verifySignedCustody(blob);
        assertTrue(!ok, "verifySignedCustody must be false when sigDeadline expired");
    }

    function test_verifySignedCustody_returnsFalse_forWrongSigner() public view {
        FundKitTypes.CustodyData memory data =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp()), keccak256("RPT3"));
        uint256 nonce = 333;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        // Sign with unrelated key
        uint256 otherPk = 0xBADC0DE;
        bytes memory blob = _makeSignedCustody(otherPk, address(custody), data, nonce, sigDeadline);

        (bool ok,) = custody.verifySignedCustody(blob);
        assertTrue(!ok, "verifySignedCustody must be false for wrong signer");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // CustodyOracle: submitSignedCustody (state update)
    // ─────────────────────────────────────────────────────────────────────────────

    function test_submitSignedCustody_updatesLatest_emitsEvent_consumesNonce_and_blocksReplay() public {
        FundKitTypes.CustodyData memory data =
            _makeCustodyData(10_000 ether, uint64(vm.getBlockTimestamp()), keccak256("REPORT_A"));
        uint256 nonce = 444;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        bytes memory blob = _makeSignedCustody(signerPk, address(custody), data, nonce, sigDeadline);

        vm.expectEmit(false, false, false, true, address(custody));
        emit CustodyUpdated(
            data.totalUnderlyingAssets, data.asOfTimestamp, data.reportHash, bytes32("CUSTODY_A")
        );

        custody.submitSignedCustody(blob, bytes32("CUSTODY_A"));

        FundKitTypes.CustodyData memory latest = custody.latest();
        assertEq(
            latest.totalUnderlyingAssets, data.totalUnderlyingAssets, "latest.totalUnderlyingAssets mismatch"
        );
        assertEq(latest.asOfTimestamp, data.asOfTimestamp, "latest.asOfTimestamp mismatch");
        assertEq(latest.reportHash, data.reportHash, "latest.reportHash mismatch");

        assertTrue(custody.usedNonce(signer, nonce), "nonce must be marked used");

        // replay: submitSignedCustody -> _verifySigned returns ok=false => revert BadSignature
        vm.expectRevert(CustodyOracle.CustodyOracle_BadSignature.selector);
        custody.submitSignedCustody(blob, bytes32("REPLAY"));
    }

    function test_submitSignedCustody_reverts_whenPaused() public {
        custody.setPaused(true);

        FundKitTypes.CustodyData memory data =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp()), keccak256("REPORT_P"));
        bytes memory blob = _makeSignedCustody(
            signerPk, address(custody), data, 555, uint64(vm.getBlockTimestamp() + 1 days)
        );

        vm.expectRevert(CustodyOracle.CustodyOracle_Paused.selector);
        custody.submitSignedCustody(blob, bytes32("PAUSED"));
    }

    function test_submitSignedCustody_reverts_whenAsOfDecreases() public {
        // First update
        FundKitTypes.CustodyData memory data1 =
            _makeCustodyData(100 ether, uint64(vm.getBlockTimestamp()), keccak256("R1"));
        _submitCustody(data1, 601, uint64(vm.getBlockTimestamp() + 1 days), bytes32("C1"));

        // Second update with smaller asOfTimestamp must revert
        FundKitTypes.CustodyData memory data2 =
            _makeCustodyData(200 ether, uint64(vm.getBlockTimestamp() - 1), keccak256("R2"));
        bytes memory blob2 = _makeSignedCustody(
            signerPk, address(custody), data2, 602, uint64(vm.getBlockTimestamp() + 1 days)
        );

        vm.expectRevert(CustodyOracle.CustodyOracle_AsOfNotMonotonic.selector);
        custody.submitSignedCustody(blob2, bytes32("C2"));
    }

    function test_signerRotation_invalidatesOldSignature_and_nonceIsTrackedPerSigner() public {
        // Build a signed custody under old signer
        FundKitTypes.CustodyData memory data =
            _makeCustodyData(777 ether, uint64(vm.getBlockTimestamp()), keccak256("ROT"));
        uint256 nonce = 7777;
        uint64 sigDeadline = uint64(vm.getBlockTimestamp() + 1 days);

        bytes memory blobOld = _makeSignedCustody(signerPk, address(custody), data, nonce, sigDeadline);

        // Rotate signer
        uint256 newPk = 0xD00D;
        address newSigner = vm.addr(newPk);
        custody.setSigner(newSigner);

        // Old signature must now fail
        vm.expectRevert(CustodyOracle.CustodyOracle_BadSignature.selector);
        custody.submitSignedCustody(blobOld, bytes32("OLD_FAIL"));

        // Namespace the same local nonce under the new signer generation.
        nonce = custody.signingNonce(uint192(nonce));
        bytes memory blobNew = _makeSignedCustody(newPk, address(custody), data, nonce, sigDeadline);
        custody.submitSignedCustody(blobNew, bytes32("NEW_OK"));

        assertTrue(custody.usedNonce(newSigner, nonce), "nonce must be consumed for new signer");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // CustodyOracle: isFresh semantics
    // ─────────────────────────────────────────────────────────────────────────────

    function test_isFresh_rejectsFutureTimestamp_and_respectsExplicitMaxAge_override() public {
        // 1) Past asOfTimestamp: freshness depends on explicit maxAge override.
        FundKitTypes.CustodyData memory past =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp() - 100), keccak256("PAST"));
        _submitCustody(past, 9001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("PAST"));

        assertTrue(!custody.isFresh(50), "age=100 > maxAge=50 => not fresh");
        assertTrue(custody.isFresh(200), "age=100 <= maxAge=200 => fresh");

        // 2) Reject future reports at ingestion and preserve the prior attestation.
        FundKitTypes.CustodyData memory future =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp() + 1), keccak256("FUT"));
        vm.expectRevert(CustodyOracle.CustodyOracle_InvalidParam.selector);
        _submitCustody(future, 9002, uint64(vm.getBlockTimestamp() + 1 days), bytes32("FUT"));

        assertEq(custody.latest().asOfTimestamp, past.asOfTimestamp);
        assertTrue(custody.isFresh(200));
        assertFalse(custody.isFresh(10));
    }

    function test_isFresh_usesDefaultMaxAge_whenMaxAgeIsZero_and_defaultZeroMeansExistsFresh() public {
        // defaultMaxAgeSeconds = 3600 (set in setUp). Build custody older than that.
        FundKitTypes.CustodyData memory old =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp() - 4000), keccak256("OLD"));
        _submitCustody(old, 9101, uint64(vm.getBlockTimestamp() + 1 days), bytes32("OLD"));

        // maxAgeSeconds == 0 => defaultMaxAgeSeconds (3600) => not fresh
        assertTrue(!custody.isFresh(0), "should be stale under defaultMaxAgeSeconds");

        // Now deploy a second oracle with defaultMaxAgeSeconds == 0; 'exists' should be 'fresh' (unless future ts)
        CustodyOracle c2 = new CustodyOracle(address(this), signer, 0);

        FundKitTypes.CustodyData memory d =
            _makeCustodyData(1 ether, uint64(vm.getBlockTimestamp() - 10_000), keccak256("ANY_OLD_OK"));
        bytes memory blob =
            _makeSignedCustody(signerPk, address(c2), d, 9201, uint64(vm.getBlockTimestamp() + 1 days));
        c2.submitSignedCustody(blob, bytes32("C2"));

        assertTrue(c2.isFresh(0), "defaultMaxAgeSeconds=0 => any existing custody is fresh");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // FundManager integration: Instant mode custody enforcement
    // ─────────────────────────────────────────────────────────────────────────────

    function test_instant_deposit_revertsCustodyNotFresh_beforePullingAssets_whenEnforced() public {
        fmI.setCustodyFreshness(true, 600);

        uint256 assetsIn = 100 ether;

        uint256 aliceBefore = assetI.balanceOf(ALICE);
        uint256 treasuryBefore = assetI.balanceOf(address(fmI));

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmI.deposit(assetsIn, ALICE, 0);

        // Must revert before transfers/mints
        assertEq(assetI.balanceOf(ALICE), aliceBefore, "assets moved despite custody not fresh");
        assertEq(assetI.balanceOf(address(fmI)), treasuryBefore, "treasury changed despite custody not fresh");
        assertEq(shareI.balanceOf(ALICE), 0, "shares minted despite custody not fresh");
        assertEq(shareI.totalSupply(), 0, "totalSupply changed despite custody not fresh");
    }

    function test_enforcedCustodyCannotBeRemovedAndUnattestedDepositBlocked() public {
        fmI.setCustodyFreshness(true, 600);

        // Enforced custody cannot be removed while freshness checks are enabled.
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        fmI.setCustodyOracle(address(0));

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmI.deposit(1 ether, ALICE, 0);
    }

    function test_instant_deposit_succeeds_afterFreshCustodyUpdate_and_revertsWhenStale_then_succeedsAfterRefresh()
        public
    {
        fmI.setCustodyFreshness(true, 600);

        // Fresh custody at now
        FundKitTypes.CustodyData memory c =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("CUST"));
        _submitCustody(c, 10_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("CUST0"));

        // Deposit succeeds
        vm.prank(ALICE);
        uint256 sharesOut = fmI.deposit(100 ether, ALICE, 0);
        assertEq(sharesOut, 100 ether, "NAV=1e18, fee=0 => sharesOut must match assetsIn");
        assertEq(shareI.balanceOf(ALICE), 100 ether, "shares not minted");
        assertEq(assetI.balanceOf(address(fmI)), 100 ether, "treasury did not receive assets");

        // Warp beyond maxAge => custody stale, deposit must revert before pulling assets
        vm.warp(vm.getBlockTimestamp() + 601);

        uint256 aliceBefore = assetI.balanceOf(ALICE);
        uint256 treasuryBefore = assetI.balanceOf(address(fmI));
        uint256 tsBefore = shareI.totalSupply();

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmI.deposit(1 ether, ALICE, 0);

        assertEq(assetI.balanceOf(ALICE), aliceBefore, "assets moved on stale custody");
        assertEq(assetI.balanceOf(address(fmI)), treasuryBefore, "treasury changed on stale custody");
        assertEq(shareI.totalSupply(), tsBefore, "shares minted on stale custody");

        // Refresh custody with asOfTimestamp == current time
        FundKitTypes.CustodyData memory c2 =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("CUST2"));
        _submitCustody(c2, 10_002, uint64(vm.getBlockTimestamp() + 1 days), bytes32("CUST1"));

        vm.prank(ALICE);
        uint256 sharesOut2 = fmI.deposit(1 ether, ALICE, 0);
        assertEq(sharesOut2, 1 ether, "sharesOut mismatch after custody refresh");
    }

    function test_instant_redeem_revertsCustodyNotFresh_beforePullingShares_whenEnforced() public {
        fmI.setCustodyFreshness(true, 10);

        // Make custody fresh and deposit to mint shares
        FundKitTypes.CustodyData memory c =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("CUST_R"));
        _submitCustody(c, 20_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("CUST_R0"));

        vm.prank(ALICE);
        fmI.deposit(50 ether, ALICE, 0);
        assertEq(shareI.balanceOf(ALICE), 50 ether, "setup: shares not minted");

        // Make custody stale
        vm.warp(vm.getBlockTimestamp() + 11);

        uint256 aliceSharesBefore = shareI.balanceOf(ALICE);
        uint256 totalSupplyBefore = shareI.totalSupply();
        uint256 aliceAssetsBefore = assetI.balanceOf(ALICE);

        vm.prank(ALICE);
        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmI.redeem(1 ether, ALICE, ALICE, 0);

        // Must revert before pulling shares/burning/paying
        assertEq(shareI.balanceOf(ALICE), aliceSharesBefore, "shares moved/burned on stale custody");
        assertEq(shareI.totalSupply(), totalSupplyBefore, "totalSupply changed on stale custody");
        assertEq(assetI.balanceOf(ALICE), aliceAssetsBefore, "assets paid on stale custody");
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // FundManager integration: Queued mode custody enforcement
    // ─────────────────────────────────────────────────────────────────────────────

    function test_queued_processDeposit_revertsCustodyNotFresh_then_succeedsAfterCustodyRefresh() public {
        fmQ.setCustodyFreshness(true, 600);

        uint256 assetsIn = 100 ether;

        // Request deposit: escrow assets into fmQ; no custody check at request stage
        vm.prank(ALICE);
        uint256 reqId = fmQ.requestDeposit(assetsIn, ALICE, 0, 0);

        assertEq(assetQ.balanceOf(address(fmQ)), assetsIn, "escrow not held by fund manager");
        assertEq(shareQ.totalSupply(), 0, "no shares should exist before processing");

        // Processing must fail if custody not fresh
        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmQ.processDeposit(reqId, assetsIn, bytes32("PROC_DEP"));

        // Ensure no mint occurred
        assertEq(shareQ.totalSupply(), 0, "shares minted despite custody not fresh");

        // Refresh custody, then process succeeds
        FundKitTypes.CustodyData memory c =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("QCUST"));
        _submitCustody(c, 30_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("QC0"));

        fmQ.processDeposit(reqId, assetsIn, bytes32("PROC_DEP"));

        assertEq(shareQ.balanceOf(ALICE), assetsIn, "shares not minted after processing");
        assertEq(shareQ.totalSupply(), assetsIn, "totalSupply mismatch after processing");
    }

    function test_queued_processRedeem_revertsCustodyNotFresh_then_succeedsAfterRefresh_and_paysFromTreasury()
        public
    {
        fmQ.setCustodyFreshness(true, 10);

        uint256 assetsIn = 50 ether;

        // Make custody fresh and create+process a deposit to mint shares to ALICE
        FundKitTypes.CustodyData memory c0 =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("QCUST0"));
        _submitCustody(c0, 40_001, uint64(vm.getBlockTimestamp() + 1 days), bytes32("QCUST0"));

        vm.prank(ALICE);
        uint256 depId = fmQ.requestDeposit(assetsIn, ALICE, 0, 0);
        fmQ.processDeposit(depId, assetsIn, bytes32("PROC_DEP2"));

        assertEq(shareQ.balanceOf(ALICE), assetsIn, "setup: shares not minted");

        // Request redeem: escrow shares to fmQ
        vm.prank(ALICE);
        uint256 redId = fmQ.requestRedeem(assetsIn, ALICE, 0, 0);

        assertEq(shareQ.balanceOf(ALICE), 0, "shares not escrowed");
        assertEq(shareQ.balanceOf(address(fmQ)), assetsIn, "escrow shares not held by fund manager");
        assertEq(assetQ.balanceOf(address(fmQ)), assetsIn, "treasury should hold assets to pay redeem");

        // Make custody stale
        vm.warp(vm.getBlockTimestamp() + 11);

        // Processing must revert before burning/paying
        uint256 fmSharesBefore = shareQ.balanceOf(address(fmQ));
        uint256 totalSupplyBefore = shareQ.totalSupply();
        uint256 aliceAssetsBefore = assetQ.balanceOf(ALICE);
        uint256 treasuryBefore = assetQ.balanceOf(address(fmQ));

        vm.expectRevert(FundManager.FundManager_CustodyNotFresh.selector);
        fmQ.processRedeem(redId, assetsIn, bytes32("PROC_RED"));

        assertEq(
            shareQ.balanceOf(address(fmQ)), fmSharesBefore, "escrow shares moved/burned on stale custody"
        );
        assertEq(shareQ.totalSupply(), totalSupplyBefore, "totalSupply changed on stale custody");
        assertEq(assetQ.balanceOf(ALICE), aliceAssetsBefore, "assets paid on stale custody");
        assertEq(assetQ.balanceOf(address(fmQ)), treasuryBefore, "treasury changed on stale custody");

        // Refresh custody and process redeem
        FundKitTypes.CustodyData memory c1 =
            _makeCustodyData(1_000_000 ether, uint64(vm.getBlockTimestamp()), keccak256("QCUST1"));
        _submitCustody(c1, 40_002, uint64(vm.getBlockTimestamp() + 1 days), bytes32("QCUST1"));

        fmQ.processRedeem(redId, assetsIn, bytes32("PROC_RED"));

        // Escrow shares burned and assets paid
        assertEq(shareQ.balanceOf(address(fmQ)), 0, "escrow shares not burned");
        assertEq(shareQ.totalSupply(), 0, "totalSupply not reduced after redeem");
        assertEq(assetQ.balanceOf(ALICE), aliceAssetsBefore + assetsIn, "ALICE not paid");
        assertEq(assetQ.balanceOf(address(fmQ)), treasuryBefore - assetsIn, "treasury not debited");
    }
}
