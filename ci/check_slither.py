#!/usr/bin/env python3
"""Validate a fresh analyzer report against an exact, reviewed source/configuration snapshot.

This is an internal review gate, not an audit certification or proof of bug absence.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ("foundry.toml", "slither.config.json", "ci/requirements-audit.txt", "ci/constraints-audit.txt")
ALLOWED = {"false_positive", "intentional_behavior", "documented_limitation"}

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def semantic(item):
    desc = re.sub(r'#[0-9]+(?:-[0-9]+)?', '', item["description"])
    values = [item["check"], item["impact"], item["confidence"], desc]
    return hashlib.sha256(json.dumps(values, ensure_ascii=True, separators=(',', ':')).encode()).hexdigest()

def source_hashes(root):
    return {str(p.relative_to(root)): sha(p) for p in sorted((root/"src").rglob("*.sol"))}

def config_hashes(root):
    return {p: sha(root/p) for p in CONFIG}

def validate(root, current_path, review_path, provenance_path):
    current = json.loads(current_path.read_text())
    review = json.loads(review_path.read_text())
    provenance = json.loads(provenance_path.read_text())
    if current.get("success") is not True or current.get("error"):
        raise ValueError("Slither did not complete successfully")
    if review.get("schemaVersion") != 2 or review.get("tool") != "slither-analyzer==0.11.6":
        raise ValueError("Unsupported review schema or analyzer")
    sources, config = source_hashes(root), config_hashes(root)
    if not sources or review.get("reviewed_source_sha256") != sources:
        raise ValueError("Production source changed after recorded review")
    if review.get("reviewed_config_sha256") != config:
        raise ValueError("Analysis configuration changed after recorded review")
    if (provenance.get("productionOnly") is not True or
            provenance.get("sameCompilerConfiguration") is not True or
            provenance.get("source_sha256") != sources or
            provenance.get("config_sha256") != config or
            provenance.get("report_sha256") != sha(current_path) or
            provenance.get("slither_version") != "0.11.6"):
        raise ValueError("Missing/stale analyzer provenance")
    findings = current.get("results", {}).get("detectors")
    entries = review.get("findings")
    if not isinstance(findings,list) or not isinstance(entries,list):
        raise ValueError("Missing findings")
    actual = {x["id"]: x for x in findings}
    approved = {x["id"]: x for x in entries}
    if len(actual)!=len(findings) or len(approved)!=len(entries):
        raise ValueError("Duplicate alert identity")
    if set(actual)!=set(approved):
        raise ValueError(f"Unreviewed or missing alerts: new={len(set(actual)-set(approved))}, missing={len(set(approved)-set(actual))}")
    if len({x.get("prior_id") for x in entries})!=len(entries):
        raise ValueError("Review history is not bijective")
    counts = {k:0 for k in sorted(ALLOWED)}
    for ident,x in actual.items():
        a = approved[ident]
        files = sorted({e["source_mapping"]["filename_relative"] for e in x.get("elements",[]) if e.get("source_mapping",{}).get("filename_relative")})
        if (any(a.get(k)!=x.get(k) for k in ("check","impact","confidence")) or
            a.get("semantic_sha256")!=semantic(x) or a.get("files")!=files or
            a.get("classification") not in ALLOWED or
            len(a.get("rationale",""))<30 or len(a.get("incremental_rationale",""))<30 or
            not a.get("evidence") or
            any(not isinstance(p,str) or Path(p).is_absolute() or ".." in Path(p).parts or not (root/p).is_file() for p in a["evidence"])):
            raise ValueError("Review/evidence mismatch for "+ident)
        counts[a["classification"]]+=1
    for path,d in review.get("delta_review",{}).items():
        if path not in sources or d.get("current_sha256")!=sources[path] or len(d.get("assessment",""))<30 or not d.get("evidence"):
            raise ValueError("Invalid source delta assessment: "+path)
    return {"status":"internal_review_gate_passed","findings":len(actual),"classifications":counts,"productionApproved":False}

def main():
    if len(sys.argv) not in (3,4):
        raise SystemExit("Usage: python3 ci/check_slither.py REPORT TRIAGE [PROVENANCE]")
    current,review=map(Path,sys.argv[1:3])
    provenance=Path(sys.argv[3]) if len(sys.argv)==4 else current.parent/"static-source-provenance.json"
    try:
        print(json.dumps(validate(ROOT,current,review,provenance),indent=2))
    except (OSError,ValueError,KeyError,TypeError) as e:
        raise SystemExit(str(e))
    print("Internal review of exact sources only; independent audit still required.")
if __name__=="__main__": main()
