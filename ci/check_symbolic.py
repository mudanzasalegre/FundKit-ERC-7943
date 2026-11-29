#!/usr/bin/env python3
"""Fail closed on incomplete bytecode proofs or an absent concrete negative control."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = {"check_zeroProduct", "check_exactPowerOfTwo", "check_feeQuarter",
            "check_feeFullRate", "check_zeroDenominator", "check_fullWidthIdentity",
            "check_highLimbFloor", "check_highLimbOverflow", "check_highLimbExactThree", "check_highLimbFloorThree"}
FIXED_FEE_LEMMAS = ["FIN-05-fee-quarter", "FIN-06-fee-full-rate"]
INCONCLUSIVE = r"\[(?:ERROR|TIMEOUT|UNKNOWN)\]|counterexample-unknown|counterexample-invalid|PROCESS TIMEOUT"


def positive_passes(code, log):
    names = re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(", log)
    return (code == 0 and len(names) == len(EXPECTED) and set(names) == EXPECTED
            and not re.search(INCONCLUSIVE + r"|\[FAIL\]", log, re.I))


def negative_passes(code, log):
    names = re.findall(r"\[FAIL\]\s+(check_[A-Za-z0-9_]+)\(", log)
    values = re.findall(r"^\s+p_x_uint8_[A-Za-z0-9_]+\s*=\s*(0x[0-9a-fA-F]+|[0-9]+)\s*$", log, re.M)
    concrete = len(values) == 1 and 0 < int(values[0], 16 if values[0].startswith("0x") else 10) <= 255
    return (code == 1 and names == ["check_falseClaim"]
            and concrete
            and re.search(r"Counterexample:\s*", log, re.I) is not None
            and not re.search(INCONCLUSIVE + r"|\[PASS\]", log, re.I))


def execute(halmos, contract, root, output):
    command = [halmos, "--contract", contract, "--function", "check_",
               "--solver-timeout-assertion", "60000"]
    code = None
    try:
        result = subprocess.run(command, cwd=root, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=240)
        code, log = result.returncode, result.stdout
    except subprocess.TimeoutExpired as error:
        log = error.stdout or ""
        if isinstance(log, bytes):
            log = log.decode(errors="replace")
        log += "\nPROCESS TIMEOUT\n"
    except OSError as error:
        log = "[ERROR] " + type(error).__name__ + "\n"
    log = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", log)
    (output / (contract + ".log")).write_text(log)
    print(log)
    return code, log


def run(root=ROOT, halmos=None):
    output = root / "reports" / "symbolic"
    output.mkdir(parents=True, exist_ok=True)
    # A failed rerun must never leave a previous success summary in the artifact.
    (output / "summary.json").unlink(missing_ok=True)
    halmos = halmos or (sys.argv[1] if len(sys.argv) == 2 else "halmos")
    code, log = execute(halmos, "MathSymbolicTest", root, output)
    neg_code, negative = execute(halmos, "MathSymbolicNegativeControl", root, output)
    positive_ok, negative_ok = positive_passes(code, log), negative_passes(neg_code, negative)
    passed = sorted(set(re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(", log)))
    summary = {
        "scope": "Actual Math512 bytecode; fixed-rate fee equivalence, full-width identity, high-limb floor and overflow families",
        "status": "passed" if positive_ok and negative_ok else "inconclusive",
        "positive": passed,
        "positiveExitCode": code,
        "negativeControl": "counterexample_expected" if negative_ok else "not_confirmed",
        "negativeExitCode": neg_code,
        "requiresSeparateMathObligations": FIXED_FEE_LEMMAS,
        "monolithicProofClaimed": False,
        "exploratoryFixedFee": {"status": "not_proven_timeout", "initialRun": 46170684648,
                                "contract": "MathSymbolicFixedFeeExploratory"},
        "exploratoryBroadFee": {"status": "not_proven_timeout", "initialRun": 46166832913,
                                "contract": "MathSymbolicBroadFee",
                                "inputDomain": "uint32 assets, uint16 bps constrained <= 10000"},
        "productionApproved": False,
    }
    (output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    if not positive_ok or not negative_ok:
        print("Symbolic campaign incomplete or failed.", file=sys.stderr)
        return 1
    print("Symbolic bytecode checks and negative control passed; fixed-rate identities also require FIN-05/FIN-06.")
    return 0


if __name__ == "__main__":
    sys.exit(run())
