#!/usr/bin/env python3
"""Local mutation witnesses for governance and protocol settlement boundaries; never broadcast."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from candidate_gate import git, require
from release_bundle import ROOT, MANIFEST, checked_files, tracked_paths, sha
from mutation_campaign import run_test, single_test_witness

GUARDIAN = "src/governance/MultisigGuardian.sol"
FORCED = "src/control/ForcedTransferController.sol"
MANAGER = "src/fund/FundManager.sol"
SHARE = "src/core/CompliantFundShare.sol"
CROSS_SUITE = "test/security/CrossModuleFaults.t.sol:CrossModuleFaultTest"
PROTOCOL_SUITE = "test/invariant/ProtocolStateful.t.sol:ProtocolStatefulInvariantTest"
ECONOMIC_SUITE = "test/security/EconomicAdversarial.t.sol:EconomicAdversarialTest"
MULTISIG_SUITE = "test/security/GovernanceLifecycle.t.sol:MultisigLifecycleTest"
FORCED_SUITE = "test/security/FinalHardening.t.sol:ForcedTransferFinalHardeningTest"
REVERT_REASON = "next call did not revert as expected"
NONCE_REASON = "assertion failed: 0 != 2"
# Each mutant changes exactly one source anchor, in a temporary source copy.
CASES = (
    ("active-signature-veto", GUARDIAN, b"        _signatureRevoked[k] |= bit;\n\n        bm &= ~bit;",
     b"        // mutation: omit active-signature veto\n\n        bm &= ~bit;", MULTISIG_SUITE,
     "test_revokedRelayedSignatureCannotRestoreThreshold", REVERT_REASON),
    ("preemptive-signature-veto", GUARDIAN, b"            _signatureRevoked[k] |= bit;\n            emit Revoked",
     b"            // mutation: omit preemptive veto\n            emit Revoked", MULTISIG_SUITE,
     "test_preemptiveRevocationRejectsEntireRelayerBundle", REVERT_REASON),
    ("guardian-rotation-nonce", FORCED, b"if (newGuardian != old) ++nonce;", b"// mutation: omit rotation nonce",
     FORCED_SUITE, "test_guardianRoundTripCannotResurrectApprovedForcedTransfer", NONCE_REASON),
    ("dual-control-nonce", FORCED, b"if (required != requireGuardianApproval) ++nonce;", b"// mutation: omit policy nonce",
     FORCED_SUITE, "test_dualControlToggleCannotResurrectApproval", NONCE_REASON),
    ("mode-reserve-guard", MANAGER,
     b"        if (mode_ != _mode && (totalEscrowAssets != 0 || totalEscrowShares != 0)) {\n            revert FundManager_InvalidParam();\n        }",
     b"        // mutation: omit reserve mode guard", PROTOCOL_SUITE,
     "test_protocolModeChangeWithReserveRejected", REVERT_REASON),
    ("deposit-refund-replay-guard", MANAGER,
     b"uint256 amount = escrowAssets[id];\n        if (amount == 0) revert FundManager_InvalidParam();",
     b"uint256 amount = escrowAssets[id];\n        // mutation: omit exhausted-refund guard", ECONOMIC_SUITE,
     "test_economicExpiryRefundCannotBeReplayed", REVERT_REASON),
    ("custody-freshness-guard", MANAGER,
     b"enforceCustodyFreshness\n                && (custodyOracle",
     b"false && enforceCustodyFreshness\n                && (custodyOracle", CROSS_SUITE,
     "test_crossCustodyPauseRejectsSettlement", REVERT_REASON),
    ("nav-pause-guard", MANAGER,
     b"if (INavPause(navOracle).paused()) revert FundManager_StaleNAV();",
     b"// mutation: omit NAV pause guard", CROSS_SUITE,
     "test_crossNavPauseRejectsSettlement", REVERT_REASON),
    ("deposit-payer-recheck", MANAGER,
     b"_requireEligible(depositPayer[id], r.account);",
     b"// mutation: omit payer eligibility recheck", CROSS_SUITE,
     "test_crossPayerRevokedAfterRequest", REVERT_REASON),
    ("escrow-freeze-guard", SHARE,
     b"if (account == fundManager) revert FundKitErrors.FundKit_NotAuthorized();",
     b"// mutation: omit escrow freeze guard", CROSS_SUITE,
     "test_crossEscrowCannotBeFrozen", REVERT_REASON),
)


def mutated(source, case):
    _, _, before, after, _, _, _ = case
    require(source.count(before) == 1 and before != after, "Governance mutation anchor missing or ambiguous")
    return source.replace(before, after, 1)


def build_report(ctx, read):
    source = ctx["source"]
    rows = []
    for case in CASES:
        ident, path, _, _, suite, test, reason = case
        baseline = single_test_witness(read(ident + ".baseline.log"), 0, suite, test)
        witness = single_test_witness(read(ident + ".log"), 1, suite, test, reason)
        original = source[path]
        rows.append({"id": ident, "path": path, "originalSha256": sha(original),
                     "mutatedSha256": sha(mutated(original, case)), "baseline": baseline,
                     "witness": witness, "status": "killed"})
    return {"schemaVersion": 1, "sourceCommit": ctx["commit"], "sourceTree": ctx["tree"],
            "releaseManifestSha256": sha(source[MANIFEST]),
            "campaignSha256": sha(source["ci/governance_mutation.py"]),
            "parserSha256": sha(source["ci/mutation_campaign.py"]),
            "scope": "ten targeted governance, protocol and cross-module mutants; not exhaustive mutation coverage",
            "mutations": rows, "killed": len(rows), "total": len(CASES), "productionApproved": False}


def verify_report(report, read, ctx):
    require(report == build_report(ctx, read), "Governance mutation evidence differs from exact-source campaign")


def main():
    require(len(sys.argv) == 2, "Usage: governance_mutation.py NEW_OUTPUT_DIR")
    out = Path(sys.argv[1]).absolute()
    source = checked_files(ROOT, tracked_paths(ROOT))
    ctx = {"source": source, "commit": git("rev-parse", "HEAD"), "tree": git("rev-parse", "HEAD^{tree}")}
    out.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="fundkit-governance-mutations-") as tmp:
        root = Path(tmp)
        for path, raw in source.items():
            if path.startswith(("src/", "test/", "lib/", "script/")) or path in ("foundry.toml", "foundry.lock"):
                target = root / path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(raw)
        for case in CASES:
            ident, path, _, _, suite, test, reason = case
            original = source[path]
            target = root / path
            require(target.read_bytes() == original, "Isolated source not restored")
            options = {"contract": suite.split(":")[1], "allowed": (test,)}
            baseline, code = run_test(root, test, **options)
            (out / (ident + ".baseline.log")).write_bytes(baseline)
            single_test_witness(baseline, code, suite, test)
            try:
                target.write_bytes(mutated(original, case))
                log, code = run_test(root, test, **options)
                (out / (ident + ".log")).write_bytes(log)
                single_test_witness(log, code, suite, test, reason)
                print("Killed " + ident + " at " + reason, flush=True)
            finally:
                target.write_bytes(original)
    require(checked_files(ROOT, tracked_paths(ROOT)) == source and git("rev-parse", "HEAD") == ctx["commit"]
            and git("rev-parse", "HEAD^{tree}") == ctx["tree"], "Original checkout changed during campaign")
    report = build_report(ctx, lambda name: (out / name).read_bytes())
    with (out / "summary.json").open("x", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2)
        stream.write("\n")
    print(f"{report['killed']}/{report['total']} targeted governance mutants killed; no production approval.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        raise SystemExit("Governance mutation campaign failed: " + str(exc))
