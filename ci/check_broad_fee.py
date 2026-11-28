#!/usr/bin/env python3
"""Separate wide-domain bytecode gate; timeout/unknown is never a proof."""
import json, re, subprocess, sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/"reports/broad-fee-symbolic"
def main():
    OUT.mkdir(parents=True,exist_ok=True)
    command=[sys.argv[1] if len(sys.argv)==2 else "halmos","--contract","MathSymbolicBroadFee","--function","check_feeEquivalence","--solver-timeout-assertion","600000"]
    status="inconclusive";code=None
    try:
        p=subprocess.run(command,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=900)
        code=p.returncode;log=p.stdout
    except subprocess.TimeoutExpired as e:
        log=(e.stdout or b"").decode(errors="replace") if isinstance(e.stdout,bytes) else (e.stdout or "")
        log+="\nPROCESS TIMEOUT\n"
    except OSError as e: log=type(e).__name__
    log=re.sub(r"\x1b\[[0-9;]*[A-Za-z]","",log)
    positives=re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(",log)
    if code==0 and positives==["check_feeEquivalence"] and not re.search(r"\[(?:FAIL|ERROR|TIMEOUT)\]|counterexample-unknown|counterexample-invalid|PROCESS TIMEOUT",log,re.I):status="equivalence_proved_in_stated_bounded_domain"
    (OUT/"halmos.log").write_text(log)
    (OUT/"summary.json").write_text(json.dumps({"scope":"Actual Math512 bytecode; uint32 assets; uint16 bps <= 10000","status":status,"requiresSeparateMathObligation":"FIN-01-fee-bounded","monolithicProofClaimed":False,"exitCode":code,"productionApproved":False},indent=2)+"\n")
    print(log)
    return 0 if status=="equivalence_proved_in_stated_bounded_domain" else 1
if __name__=="__main__":sys.exit(main())
