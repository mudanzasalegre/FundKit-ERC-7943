#!/usr/bin/env python3
"""Summarize executed evidence; never substitutes for running the commands."""
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
REPORTS = ROOT / "reports"


def load(name):
    return json.loads((REPORTS / name).read_text())


def summarize_foundry():
    suites = load("foundry-tests.json")
    result = {"suites": len(suites), "passed": 0, "failed": 0, "skipped": 0,
              "fuzz": [], "invariant_campaigns": []}
    for suite, group in suites.items():
        for name, test in group["test_results"].items():
            status = test["status"]
            result["passed" if status == "Success" else "skipped" if status == "Skipped" else "failed"] += 1
            kind = test.get("kind", {})
            if "Fuzz" in kind:
                result["fuzz"].append({"test": name, "runs": kind["Fuzz"]["runs"]})
            if "Invariant" in kind:
                campaign = kind["Invariant"]
                result["invariant_campaigns"].append({"suite": suite, "representative_test": name,
                    **{k: campaign[k] for k in ["runs", "calls", "reverts", "metrics"]}})
    result["fuzz_runs_total"] = sum(t["runs"] for t in result["fuzz"])
    result["stateful_calls_total"] = sum(t["calls"] for t in result["invariant_campaigns"])
    return result


def summarize_coverage():
    files = []
    keys = ["LF", "LH", "FNF", "FNH", "BRF", "BRH"]
    for record in (REPORTS / "coverage.lcov").read_text().split("end_of_record"):
        name = next((line[3:] for line in record.splitlines() if line.startswith("SF:")), "")
        if not name.startswith("src/"):
            continue
        row = {"path": name}
        for key in keys:
            row[key] = sum(int(line.split(":", 1)[1]) for line in record.splitlines() if line.startswith(key + ":"))
        files.append(row)
    totals = {key: sum(f[key] for f in files) for key in keys}
    for name, hit, total in [("lines_percent", "LH", "LF"), ("functions_percent", "FNH", "FNF"),
                             ("branches_percent", "BRH", "BRF")]:
        totals[name] = round(100 * totals[hit] / totals[total], 2) if totals[total] else None
    return {"mode": "viaIR minimum optimization; src only; source maps may be imperfect", "totals": totals, "files": files}


def main():
    build_log = (REPORTS / "build-final.log").read_text()
    if "Compiler run successful!" not in build_log or re.search(r"\b(?:Error|Warning) \(\d+\)", build_log):
        raise SystemExit("Final compiler evidence is missing, unsuccessful, or contains compiler diagnostics.")
    foundry = summarize_foundry()
    coverage = summarize_coverage()
    slither = load("slither.json")
    if slither.get("success") is not True or slither.get("error"):
        raise SystemExit("Cannot summarize unsuccessful Slither analysis.")
    detectors = slither["results"]["detectors"]
    smoke = load("local-smoke/results.json")
    npm = (REPORTS / "sdk-api-tests.txt").read_text()
    matches = re.findall(r"^(?:#|ℹ) (tests|pass|fail|cancelled|skipped|todo) (\d+)\s*$", npm, re.MULTILINE)
    npm_counts = {k: int(v) for k, v in matches}
    if (not npm_counts or foundry["failed"] or npm_counts.get("fail")
            or npm_counts.get("cancelled") or npm_counts.get("pass") != npm_counts.get("tests")):
        raise SystemExit("Tests have not completed successfully.")
    if smoke.get("passed") != len(smoke.get("assertions", [])) or smoke.get("passed", 0) < 1:
        raise SystemExit("Local-chain evidence is incomplete or inconsistent.")
    sources = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
               for p in sorted((ROOT / "src").rglob("*.sol"))}
    if load("slither-triage.json").get("reviewed_source_sha256") != sources:
        raise SystemExit("Source changed after static-analysis review.")
    result = {
        "release": "2.1.0-rc.1", "generatedAt": datetime.now(timezone.utc).isoformat(),
        "solidity": "0.8.39+commit.ce47f2c8", "foundry": "1.10.1", "evm": "cancun",
        "optimizerRuns": 200, "viaIR": True, "seed": 7943212026,
        "compilerErrors": 0, "compilerWarnings": 0,
        "foundry_tests": foundry, "sdk_api_tests": npm_counts,
        "local_chain_checks": smoke["passed"], "coverage": coverage["totals"],
        "slither": {"version": "0.11.6", "success": True, "findings": len(detectors),
                    "by_impact": dict(Counter(d["impact"] for d in detectors)),
                    "interpretation": "Tool alerts with individual recorded review; not confirmed vulnerability counts."},
        "npm_production_audit": load("npm-audit.json")["metadata"]["vulnerabilities"],
        "production_source_sha256": sources,
        "limitations": ["Internal engineering review, not independent external audit or formal verification.",
                        "Local Anvil execution only; no public-chain deployment.",
                        "Coverage uses viaIR source maps with known attribution limitations."]
    }
    for file, data in [("foundry-summary.json", foundry), ("coverage-summary.json", coverage), ("verification.json", result)]:
        (REPORTS / file).write_text(json.dumps(data, indent=2) + "\n")
    print(json.dumps({"passed": foundry["passed"], "fuzz_cases": foundry["fuzz_runs_total"],
                      "stateful_calls": foundry["stateful_calls_total"], "sdk_tests": npm_counts,
                      "coverage": coverage["totals"], "alerts": len(detectors)}, indent=2))


if __name__ == "__main__":
    main()
