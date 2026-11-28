#!/usr/bin/env python3
"""Compare production ABI/creation/runtime bytecode and metadata across clean builds."""
import hashlib,json,re,sys
from pathlib import Path
def fingerprint(root):
    rows={}
    for p in sorted(root.glob("*.sol/*.json")):
        a=json.loads(p.read_text()); m=a.get("metadata")
        if isinstance(m,str):m=json.loads(m)
        if not isinstance(m,dict):continue
        target=m.get("settings",{}).get("compilationTarget",{})
        if len(target)!=1:continue
        source,name=next(iter(target.items()))
        if not source.startswith("src/"):continue
        creation=a.get("bytecode",{}).get("object","")
        runtime=a.get("deployedBytecode",{}).get("object","")
        if creation in ("","0x"):continue
        if not all(re.fullmatch(r"0x(?:[0-9a-fA-F]{2})+",b) for b in [creation,runtime]):raise ValueError("Invalid or unlinked bytecode: "+name)
        settings=m["settings"];compiler=m.get("compiler",{}).get("version","")
        if not compiler.startswith("0.8.39+") or settings.get("evmVersion")!="cancun" or not settings.get("viaIR") or settings.get("optimizer",{}).get("runs")!=200:
            raise ValueError("Unexpected compiler settings: "+name)
        key=source+":"+name
        if key in rows:raise ValueError("Duplicate contract "+key)
        payload={"compiler":compiler,"creation":creation.lower(),"runtime":runtime.lower(),"abi":a["abi"],
                 "immutableReferences":a.get("deployedBytecode",{}).get("immutableReferences",{}),"sources":m.get("sources",{}),"settings":settings}
        rows[key]=hashlib.sha256(json.dumps(payload,sort_keys=True,separators=(",",":")).encode()).hexdigest()
    if len(rows)<20 or not any(x.endswith(":FundManager") for x in rows) or not any(x.endswith(":CompliantFundShare") for x in rows):raise ValueError("Incomplete production artifacts")
    return rows
if __name__=="__main__":
    if len(sys.argv)!=4:raise SystemExit("Usage: build_fingerprint.py OUT_A OUT_B REPORT")
    a,b=fingerprint(Path(sys.argv[1])),fingerprint(Path(sys.argv[2]))
    if a!=b:raise SystemExit("Build fingerprint mismatch")
    Path(sys.argv[3]).write_text(json.dumps({"productionContracts":len(a),"equal":True,"scope":"ABI, runtime and creation bytecode, immutable refs, compiler metadata source digests and settings","fingerprints":a},indent=2)+"\n")
    print(f"{len(a)} production contract artifacts identical across two clean builds.")
