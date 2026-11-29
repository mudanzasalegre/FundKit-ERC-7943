#!/usr/bin/env python3
"""Check strict Foundry evidence for the independent protocol reference ledger."""
import re
import sys
from pathlib import Path

from candidate_gate import require

SUITE = "test/invariant/ProtocolStateful.t.sol:ProtocolStatefulInvariantTest"
NAMES = {"invariant_modelMatchesEveryModule", "test_protocolAllActionClassesReachable",
         "test_protocolModeChangeWithReserveRejected"}


def verify_stateful_log(raw):
    require(0 < len(raw) <= 4*1024*1024, "Invalid strict protocol log size")
    text = raw.decode("utf-8", errors="strict")
    require(not re.search(r"\[FAIL[^\r\n]*\]|\[SKIP\]|Compiler run failed|Compilation failed",text),
            "Failed or skipped strict protocol check")
    headers = re.findall(r"(?m)^Ran (\d+) tests? for ([^\r\n]+)$",text)
    require(headers == [("3",SUITE)], "Wrong strict protocol suite")
    names = re.findall(r"(?m)^\[PASS\] ((?:test|invariant)\w*)\(",text)
    require(len(names) == len(NAMES) and set(names) == NAMES, "Missing or duplicated protocol checks")
    rows = re.findall(r"(?m)^\[PASS\] invariant_modelMatchesEveryModule\(\) \(runs: (\d+), calls: (\d+), reverts: (\d+)\)",text)
    require(rows == [("512","65536","0")], "Incomplete or reverting protocol invariant campaign")
    require(re.findall(r"(?m)^Suite result: (ok|FAILED)\. (\d+) passed; (\d+) failed; (\d+) skipped\b",text)
            == [("ok","3","0","0")], "Wrong protocol suite totals")
    return {"runs":512,"calls":65536,"unexpectedReverts":0,"actionClassesWitnessed":18}


if __name__ == "__main__":
    try:
        require(len(sys.argv)==2,"Usage: protocol_evidence.py FOUNDRY_LOG")
        print(verify_stateful_log(Path(sys.argv[1]).read_bytes()))
    except (ValueError,OSError) as exc:
        raise SystemExit("Strict protocol evidence rejected: " + str(exc))


CROSS_SUITE = "test/security/CrossModuleFaults.t.sol:CrossModuleFaultTest"
CROSS_NAMES = {
    "test_crossCustodyPauseRejectsSettlement", "test_crossNavPauseRejectsSettlement",
    "test_crossPayerRevokedAfterRequest", "test_crossLateHoldingCapRevertsFeeAndQueue",
    "test_crossEscrowCannotBeFrozen", "test_crossVaultInsolvencyAndAllowanceRecovery",
    "test_crossShareRefundPolicyAndOracleIndependentCashRefund",
    "test_crossFaultMatrixAllBranchesAndFreshnessBoundaries", "testFuzz_crossModuleDepositFaultRecovery",
}


def verify_cross_module_log(raw):
    require(0 < len(raw) <= 4*1024*1024, "Invalid cross-module log size")
    text = raw.decode("utf-8", errors="strict")
    require(not re.search(r"\[FAIL[^\r\n]*\]|\[SKIP\]|Compiler run failed|Compilation failed", text),
            "Failed or skipped cross-module check")
    require(re.findall(r"(?m)^Ran (\d+) tests? for ([^\r\n]+)$", text) == [("9", CROSS_SUITE)],
            "Wrong cross-module suite")
    names = re.findall(r"(?m)^\[PASS\] (test\w*)\(", text)
    require(len(names) == len(CROSS_NAMES) and set(names) == CROSS_NAMES, "Missing or duplicate fault scenario")
    require(re.findall(r"(?m)^\[PASS\] testFuzz_crossModuleDepositFaultRecovery\(uint8,uint64\) \(runs: (\d+),", text)
            == [("2048",)], "Incomplete cross-module fuzz campaign")
    require(re.findall(r"(?m)^Suite result: (ok|FAILED)\. (\d+) passed; (\d+) failed; (\d+) skipped\b", text)
            == [("ok", "9", "0", "0")], "Wrong cross-module suite totals")
    return {"tests": 9, "fuzzRuns": 2048, "failed": 0, "skipped": 0}
