#!/usr/bin/env python3
"""Fail closed on absent symbolic tests, unknown/timeout, or a missing negative-control counterexample."""
import re
import subprocess
from pathlib import Path
import sys
import json

def run():
    root=Path(__file__).resolve().parents[1]
    output=root/"reports"/"symbolic"
    output.mkdir(parents=True,exist_ok=True)
    halmos=sys.argv[1] if len(sys.argv)==2 else "halmos"
    def execute(contract):
        p=subprocess.run([halmos,"--contract",contract,"--function","check_","--solver-timeout-assertion","60000"],cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=240)
        plain=re.sub(r"\x1b\[[0-9;]*[A-Za-z]","",p.stdout)
        (output/(contract+".log")).write_text(plain)
        print(plain)
        return p.returncode,plain
    expected={"check_zeroProduct","check_exactPowerOfTwo","check_feeQuarter","check_feeFullRate","check_zeroDenominator"}
    code,log=execute("MathSymbolicTest")
    passed=set(re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(",log))
    if code or passed!=expected or re.search(r"\[(?:FAIL|ERROR|TIMEOUT)\]|counterexample-unknown|counterexample-invalid",log,re.I):
        raise SystemExit("Positive symbolic campaign incomplete or failed")
    code,neg=execute("MathSymbolicNegativeControl")
    if code==0 or not re.search(r"\[FAIL\]\s+check_falseClaim\(",neg) or not re.search(r"counterexample",neg,re.I) or re.search(r"counterexample-unknown|counterexample-invalid",neg,re.I):
        raise SystemExit("Negative control did not produce a concrete counterexample")
    (output/"summary.json").write_text(json.dumps({"scope":"Actual Math512 bytecode, bounded symbolic input domains","positive":sorted(passed),"negativeControl":"counterexample_expected","exploratoryBroadFee":{"status":"not_proven_timeout","initialRun":46166832913,"contract":"MathSymbolicBroadFee","inputDomain":"uint32 assets, uint16 bps constrained <= 10000"},"productionApproved":False},indent=2)+"\n")
    print("Symbolic harness: five properties and negative control passed.")
if __name__=="__main__":run()
