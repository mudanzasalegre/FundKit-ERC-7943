#!/usr/bin/env python3
"""Analyze an exact, isolated production source copy; bind the fresh output to source/config/tool."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from check_slither import sha, source_hashes, config_hashes

def main():
    root=Path(__file__).resolve().parents[1]
    reports=root/"reports"
    reports.mkdir(exist_ok=True)
    report=reports/"slither.json"
    log=reports/"slither.log"
    provenance=reports/"static-source-provenance.json"
    analyzer=os.environ.get("SLITHER_BIN","slither")
    if "/" in analyzer or "\\" in analyzer: analyzer=str(Path(analyzer).resolve())
    report.unlink(missing_ok=True)
    provenance.unlink(missing_ok=True)
    version=subprocess.check_output([analyzer,"--version"],text=True).strip()
    if version!="0.11.6": raise SystemExit("Unexpected Slither version: "+version)
    sources,config=source_hashes(root),config_hashes(root)
    # Remove profile/config override variables. The analyzer sees exactly the committed default profile.
    env={k:v for k,v in os.environ.items() if not k.startswith(("FOUNDRY_","DAPP_","SLITHER_"))}
    env["FOUNDRY_PROFILE"]="default"
    with tempfile.TemporaryDirectory(prefix="fundkit-static-") as tmp:
        isolated=Path(tmp)
        shutil.copytree(root/"src",isolated/"src")
        for name in ("foundry.toml","slither.config.json"):
            shutil.copy2(root/name,isolated/name)
        if source_hashes(isolated)!=sources: raise SystemExit("Isolated source mismatch")
        with log.open("w") as out:
            result=subprocess.run([analyzer,".","--json",str(report)],cwd=isolated,env=env,stdout=out,stderr=subprocess.STDOUT,check=False)
        if result.returncode!=0 or not report.exists(): raise SystemExit("Slither failed; inspect reports/slither.log")
    data=json.loads(report.read_text())
    if data.get("success") is not True or data.get("error") or not isinstance(data.get("results",{}).get("detectors"),list):
        raise SystemExit("Incomplete analyzer output")
    if source_hashes(root)!=sources or config_hashes(root)!=config: raise SystemExit("Source/config changed during analysis")
    provenance.write_text(json.dumps({"productionOnly":True,"sameCompilerConfiguration":True,"source_sha256":sources,"config_sha256":config,"report_sha256":sha(report),"slither_version":version,"reason":"Exact production-source copy; no virtual test helpers"},indent=2)+"\n")
    print(f"Analyzed {len(sources)} exact production sources; {len(data['results']['detectors'])} tool alerts.")
if __name__=="__main__": main()
