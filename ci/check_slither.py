#!/usr/bin/env python3
"""Fail closed on unanalyzed output, source changes, or unreviewed Slither findings."""
import hashlib
import json
from pathlib import Path
import sys


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: python3 ci/check_slither.py CURRENT_JSON REVIEWED_TRIAGE_JSON")
    current = json.loads(Path(sys.argv[1]).read_text())
    review = json.loads(Path(sys.argv[2]).read_text())
    if current.get("success") is not True or current.get("error"):
        raise SystemExit("Slither did not complete successfully; no clean result may be inferred.")
    findings = current.get("results", {}).get("detectors")
    if not isinstance(findings, list):
        raise SystemExit("Missing detector output.")
    root = Path(__file__).resolve().parents[1]
    actual_sources = {
        str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in sorted((root / "src").rglob("*.sol"))
    }
    if review.get("reviewed_source_sha256") != actual_sources:
        raise SystemExit("Production source changed after the recorded review. Review and update the triage explicitly.")
    entries = review.get("findings", [])
    approved = {entry["id"]: entry for entry in entries}
    if len(approved) != len(entries):
        raise SystemExit("Duplicate finding identities in the review.")
    unexpected = []
    for item in findings:
        known = approved.get(item["id"])
        if (not known or known.get("check") != item.get("check")
                or known.get("impact") != item.get("impact")
                or len(known.get("rationale", "")) < 30
                or known.get("classification") not in {
                    "false_positive", "intentional_behavior", "documented_limitation"
                }):
            unexpected.append({k: item.get(k) for k in ["id", "check", "impact", "description"]})
    if unexpected:
        print(json.dumps({"unreviewed": unexpected}, indent=2))
        raise SystemExit(1)
    missing = set(approved) - {item["id"] for item in findings}
    if missing:
        raise SystemExit("Previously reviewed alerts disappeared on identical source. Check analyzer version/configuration before accepting a reduced analysis.")
    print(f"PASS: {len(findings)} findings have explicit review against unchanged production sources.")
    print("This gate checks a recorded review; it is not proof of absence of vulnerabilities.")


if __name__ == "__main__":
    main()
