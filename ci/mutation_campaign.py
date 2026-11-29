#!/usr/bin/env python3
"""Targeted economic mutation campaign. Mutated code runs only in a disposable local Foundry copy."""
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from release_bundle import ROOT, MANIFEST, checked_files, tracked_paths, sha
from candidate_gate import git, require

MANAGER = "src/fund/FundManager.sol"
CONTRACT = "EconomicAdversarialTest"
BASELINE_TESTS = (
    "test_economicPendingCashCannotFundRedemption",
    "test_economicLockedFeesAndRollback",
    "test_economicSlippageAtomicAcrossNavShock",
    "test_economicSettlementFailureRollsBackQueueAndReserve",
    "test_economicExpiryRefundCannotBeReplayed",
    "test_economicRoundingFeesArePerTransaction",
    "testFuzz_economicRoundTripWithFeesAndSplits",
)
# These are intentionally insecure alternatives, never applied to the real checkout.
CASES = (
    ("reserve-exclusion", b"return bal > reserved ? bal - reserved : 0;", b"return bal;",
     BASELINE_TESTS[0]),
    ("deposit-fee-lock", b"uint256 fee = _fee(assets, requestFeeBps[id]);",
     b"uint256 fee = _fee(assets, subscriptionFeeBps);", BASELINE_TESTS[1]),
    ("redeem-fee-lock", b"uint256 fee = _fee(grossAssets, requestFeeBps[id]);",
     b"uint256 fee = _fee(grossAssets, redemptionFeeBps);", BASELINE_TESTS[1]),
    ("deposit-slippage", b"if (sharesOut < r.limit) revert FundManager_Slippage();",
     b"if (false) revert FundManager_Slippage();", BASELINE_TESTS[2]),
    ("exact-credit", b"|| afterTo - beforeTo != amount", b"|| false", BASELINE_TESTS[3]),
)
MAX_LOG = 4 * 1024 * 1024
ECONOMIC_SUITE = "test/security/EconomicAdversarial.t.sol:" + CONTRACT
ECONOMIC_REASONS = {c[0]: "next call did not revert as expected" for c in CASES}
ECONOMIC_REASONS["reserve-exclusion"] = "assertion failed: 200000000 != 100000000"


def mutated(original, case):
    _, before, after, _ = case
    require(original.count(before) == 1 and before != after, "Mutation anchor missing or ambiguous")
    return original.replace(before, after, 1)


def named_results(raw):
    require(0 < len(raw) <= MAX_LOG, "Invalid Foundry log size")
    text = re.sub(r"\x1b\[[0-9;]*m", "", raw.decode("utf-8", errors="strict"))
    require("Compiler run failed" not in text and "Compilation failed" not in text, "Compilation error is not a test result")
    # Foundry reports the failed test once in the suite and repeats it under
    # "Failing tests:". Count only executed rows, and require any repeated
    # failure summary to describe exactly the same tests.
    sections = re.split(r"(?m)^Failing tests:\s*$", text)
    require(len(sections) <= 2, "Ambiguous Foundry failure summary")
    pass_pattern = r"(?m)^\[PASS\]\s+(test\w*)\("
    fail_pattern = r"(?m)^\[FAIL[^\r\n]*\]\s+(test\w*)\("
    passed = re.findall(pass_pattern, sections[0])
    failed = re.findall(fail_pattern, sections[0])
    if len(sections) == 2:
        require(bool(failed) and not re.findall(pass_pattern, sections[1])
                and re.findall(fail_pattern, sections[1]) == failed,
                "Foundry failure summary disagrees with executed results")
    return passed, failed, sections[0]


def exact_suite(text, suite, count, failed):
    headers = re.findall(r"(?m)^Ran (\d+) tests? for ([^\r\n]+)$", text)
    require(headers == [(str(count), suite)], "Wrong or ambiguous executed suite")
    rows = re.findall(r"(?m)^Suite result: (ok|FAILED)\. (\d+) passed; (\d+) failed; (\d+) skipped\b", text)
    require(rows == [("FAILED" if failed else "ok", str(count-failed), str(failed), "0")],
            "Wrong or ambiguous suite result")


def single_test_witness(log, code, suite, test, reason=None):
    passed, failed, text = named_results(log)
    kill = reason is not None
    require(type(code) is int and code == int(kill), "Wrong process exit code")
    require((passed, failed) == (([], [test]) if kill else ([test], [])), "Wrong executed test")
    exact_suite(text, suite, 1, int(kill))
    expected = "[FAIL: " + reason + "] " + test + "()" if kill else "[PASS] " + test + "()"
    rows = re.findall(r"(?m)^\[(?:PASS|FAIL[^\r\n]*)\] [^\r\n]+", text)
    require(len(rows) == 1 and (rows[0] == expected or rows[0].startswith(expected + " (gas: ")),
            "Test did not fail at the designated security assertion")
    return {"exitCode": code, "logSha256": sha(log), "test": test, "suite": suite, "failureReason": reason}


def baseline_record(log, code):
    passed, failed, text = named_results(log)
    require(type(code) is int and code == 0 and not failed and len(passed) == len(BASELINE_TESTS)
            and set(passed) == set(BASELINE_TESTS)
            and re.search(r"\b7 passed; 0 failed; 0 skipped\b", text), "Economic baseline incomplete")
    exact_suite(text, ECONOMIC_SUITE, len(BASELINE_TESTS), 0)
    return {"exitCode": code, "logSha256": sha(log), "tests": sorted(passed)}


def mutation_record(original, case, log, code):
    ident, _, _, test = case
    witness = single_test_witness(log, code, ECONOMIC_SUITE, test, ECONOMIC_REASONS[ident])
    return {"id": ident, "path": MANAGER, "test": test, "exitCode": code,
            "originalSha256": sha(original), "mutatedSha256": sha(mutated(original, case)),
            "logSha256": witness["logSha256"], "failureReason": witness["failureReason"], "status": "killed"}


def build_report(source, commit, tree, baseline, rows):
    return {"schemaVersion": 1, "sourceCommit": commit, "sourceTree": tree,
            "releaseManifestSha256": sha(source[MANIFEST]),
            "campaignSha256": sha(source["ci/mutation_campaign.py"]),
            "scope": "five targeted Solidity mutants; actual test failures, not exhaustive mutation coverage",
            "baseline": baseline, "mutations": rows, "killed": len(rows), "total": len(CASES),
            "productionApproved": False}


def verify_report(report, read, ctx):
    original = ctx["source"][MANAGER]
    baseline = baseline_record(read("baseline.log"), report["baseline"]["exitCode"])
    require(isinstance(report["mutations"], list) and len(report["mutations"]) == len(CASES),
            "Mutation case set differs")
    rows = [mutation_record(original, case, read(case[0] + ".log"), row["exitCode"])
            for case, row in zip(CASES, report["mutations"])]
    require(report == build_report(ctx["source"], ctx["commit"], ctx["tree"], baseline, rows),
            "Mutation evidence differs from exact-source campaign")


def match_pattern(name, allowed=BASELINE_TESTS):
    require(name in allowed, "Unknown mutation regression")
    # Foundry matches full ABI signatures, e.g. test_example(), not just names.
    # Permit the name-only form too; the log validator independently requires
    # the exact executed test and single-test result.
    return "^" + re.escape(name) + r"(?:\(\))?$"


def run_test(root, match=None, *, contract=CONTRACT, allowed=BASELINE_TESTS):
    cmd = ["forge", "test", "--color", "never", "--match-contract", "^" + contract + "$",
           "--fuzz-seed", "7943272026"]
    if match:
        cmd += ["--match-test", match_pattern(match, allowed)]
    env = {k:v for k,v in os.environ.items() if not k.startswith(("FOUNDRY_", "DAPP_"))}
    env["FOUNDRY_PROFILE"] = "ci"
    env["NO_COLOR"] = "1"
    result = subprocess.run(cmd, cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=300, check=False)
    require(len(result.stdout) <= MAX_LOG, "Foundry log too large")
    return result.stdout, result.returncode


def main():
    require(len(sys.argv) == 2, "Usage: mutation_campaign.py NEW_OUTPUT_DIR")
    out = Path(sys.argv[1]).absolute()
    require(not out.exists() and not out.is_symlink(), "Mutation output already exists")
    source = checked_files(ROOT, tracked_paths(ROOT))
    commit, tree = git("rev-parse", "HEAD"), git("rev-parse", "HEAD^{tree}")
    out.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="fundkit-mutations-") as tmp:
        root = Path(tmp)
        # Only manifest-verified tracked inputs enter the isolated workspace.
        for name, raw in source.items():
            if name.startswith(("src/", "test/", "lib/", "script/")) or name in ("foundry.toml", "foundry.lock"):
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(raw)
        baseline_log, code = run_test(root)
        (out / "baseline.log").write_bytes(baseline_log)
        baseline = baseline_record(baseline_log, code)
        original = source[MANAGER]
        target = root / MANAGER
        rows = []
        for case in CASES:
            ident, _, _, test = case
            require(target.read_bytes() == original, "Isolated source was not restored")
            try:
                target.write_bytes(mutated(original, case))
                log, code = run_test(root, test)
                (out / (ident + ".log")).write_bytes(log)
                rows.append(mutation_record(original, case, log, code))
                print("Killed " + ident + " with " + test, flush=True)
            finally:
                target.write_bytes(original)
    require(checked_files(ROOT, tracked_paths(ROOT)) == source and git("rev-parse", "HEAD") == commit
            and git("rev-parse", "HEAD^{tree}") == tree, "Original checkout changed during campaign")
    report = build_report(source, commit, tree, baseline, rows)
    verify_report(report, lambda name: (out / name).read_bytes(), {"source":source,"commit":commit,"tree":tree})
    # Completion marker exists only after all mutants execute and fail as expected.
    with (out / "summary.json").open("x", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2)
        stream.write("\n")
    print(f"{len(rows)}/{len(CASES)} targeted mutants killed; no production approval.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        raise SystemExit("Economic mutation campaign failed: " + str(exc))
