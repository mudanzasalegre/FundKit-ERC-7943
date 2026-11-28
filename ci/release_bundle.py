#!/usr/bin/env python3
"""Strict source manifest, supply-chain inventory and reproducible unsigned candidate bundle."""
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit, quote
from zipfile import ZipFile, ZIP_STORED, ZipInfo

ROOT=Path(__file__).resolve().parents[1]
MANIFEST="RELEASE_MANIFEST.json"
VERSION="3.0.0-rc.1"
SECRET_NAMES={".env",".npmrc",".pypirc",".pgpass","id_rsa","id_ed25519"}
SECRET_SUFFIXES={".pem",".key",".keystore",".p12",".pfx",".pgpass"}
def sha(data): return hashlib.sha256(data).hexdigest()
def load(path): return json.loads(path.read_text(encoding="utf8"))
def canonical(value): return (json.dumps(value,sort_keys=True,ensure_ascii=False,indent=2)+"\n").encode()
def git(root,*args): return subprocess.check_output(["git","-C",str(root),*args])
def safe_path(s):
    p=PurePosixPath(s)
    if not isinstance(s,str) or not s or p.is_absolute() or str(p)!=s or ".." in p.parts or "\\" in s or ":" in s or any(ord(c)<32 for c in s):
        raise ValueError("Unsafe release path: "+str(s))
    if any(x in {".git","node_modules","broadcast","deployments",".audit-venv",".formal-venv"} for x in p.parts) or p.name in SECRET_NAMES or (p.name.startswith(".env.") and p.name!=".env.example") or p.suffix.lower() in SECRET_SUFFIXES:
        raise ValueError("Sensitive/generated path not permitted: "+s)
    return p

def checked_files(root, tracked=None):
    manifest=load(root/MANIFEST)
    if manifest.get("release")!=VERSION or manifest.get("status")!="candidate-not-production-approved":
        raise ValueError("Unexpected release version or approval status")
    entries=manifest.get("files")
    if not isinstance(entries,list) or not entries: raise ValueError("Empty manifest")
    seen=set(); folded=set(); result={}
    for e in entries:
        p=safe_path(e["path"]); name=str(p)
        if name==MANIFEST or name in seen or name.casefold() in folded: raise ValueError("Duplicate/ambiguous manifest path")
        seen.add(name); folded.add(name.casefold())
        file=root/p
        if not file.is_file() or file.is_symlink() or any((root.joinpath(*p.parts[:i])).is_symlink() for i in range(1,len(p.parts))):
            raise ValueError("Missing file or symbolic link: "+name)
        data=file.read_bytes()
        if len(data)!=e["bytes"] or sha(data)!=e["sha256"]: raise ValueError("Manifest content mismatch: "+name)
        if len(data)>32*1024*1024: raise ValueError("Oversized release file: "+name)
        result[name]=data
    if tracked is not None and seen|{MANIFEST}!=set(tracked):
        raise ValueError("Tracked file set differs from manifest: "+str(sorted((seen|{MANIFEST})^set(tracked))))
    result[MANIFEST]=(root/MANIFEST).read_bytes()
    return result

def tracked_paths(root):
    # Include all and only Git-tracked regular files; no symlinks/submodules/ambiguous index entries.
    rows=git(root,"ls-files","--stage","-z").decode().split("\0"); paths=[]
    for row in filter(None,rows):
        meta,path=row.split("\t",1); mode,blob,stage=meta.split()
        if mode not in ("100644","100755") or stage!="0": raise ValueError("Unsupported Git index entry: "+path)
        safe_path(path); paths.append(path)
    if len(set(paths))!=len(paths): raise ValueError("Duplicate Git index paths")
    return paths

def lock_inventory(root):
    pkg,lock=load(root/"package.json"),load(root/"package-lock.json")
    if pkg.get("version")!=VERSION or lock.get("version")!=VERSION or lock.get("lockfileVersion")!=3:
        raise ValueError("Package/lock version mismatch")
    rootpkg=lock["packages"][""]
    for key in ("dependencies","devDependencies","optionalDependencies"):
        if pkg.get(key,{})!=rootpkg.get(key,{}): raise ValueError("Direct dependency lock mismatch")
    if rootpkg.get("version")!=VERSION: raise ValueError("Root lock version mismatch")
    components=[]
    for path,entry in sorted(lock["packages"].items()):
        if not path: continue
        if not path.startswith("node_modules/") or entry.get("link") or entry.get("hasInstallScript"):
            raise ValueError("Unapproved dependency/link/install hook: "+path)
        name=entry.get("name") or path.rsplit("node_modules/",1)[1]
        version=entry.get("version","")
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?",version): raise ValueError("Unpinned npm version")
        url=urlsplit(entry.get("resolved",""))
        if url.scheme!="https" or url.hostname!="registry.npmjs.org" or url.username or url.password or url.port or url.query or url.fragment:
            raise ValueError("Unexpected npm source: "+path)
        integrity=entry.get("integrity","")
        if not integrity.startswith("sha512-"): raise ValueError("Missing SHA-512 npm integrity: "+path)
        digest=base64.b64decode(integrity[7:],validate=True)
        if len(digest)!=64: raise ValueError("Malformed integrity")
        c={"type":"library","bom-ref":"npm:"+path,"name":name,"version":version,
           "purl":"pkg:npm/"+quote(name,safe="/")+"@"+quote(version,safe=""),
           "hashes":[{"alg":"SHA-512","content":digest.hex()}],
           "scope":"optional" if entry.get("dev") or entry.get("optional") else "required",
           "properties":[{"name":"fundkit:inventory","value":"npm-lock"}]}
        components.append(c)
    return components

def supply_policy(root):
    components=lock_inventory(root)
    pins=load(root/"reports/ci-action-pins.json")
    workflows=sorted((root/".github/workflows").glob("*.yml"))
    if not workflows: raise ValueError("No workflows")
    for p in workflows:
        for line in p.read_text().splitlines():
            m=re.match(r"^\s*-\s+uses:\s+([^\s#]+)",line)
            if m:
                ref=m.group(1); name,_,commit=ref.partition("@")
                if not re.fullmatch("[0-9a-f]{40}",commit) or pins.get(name,{}).get("commit")!=commit:
                    raise ValueError("Unapproved action pin: "+ref)
            n=re.match(r"^\s*node-version:\s*['\"]?([^'\"\s]+)",line)
            if n and n.group(1)!="22.23.5": raise ValueError("Floating Node version: "+p.name)
            image=re.match(r"^\s*image:\s*([^\s#]+)",line)
            if image and not re.fullmatch(r".+@sha256:[0-9a-f]{64}",image.group(1)):
                raise ValueError("Floating service image: "+p.name)
    for p in ("ci/requirements-audit.txt","ci/constraints-audit.txt","formal/requirements.txt","formal/requirements-symbolic.txt"):
        for line in (root/p).read_text().splitlines():
            line=line.strip()
            if not line or line.startswith("#"):continue
            if not re.fullmatch(r"[A-Za-z0-9_.-]+==[0-9][A-Za-z0-9_.+-]*",line): raise ValueError("Unpinned Python requirement: "+p)
    return components

def sbom(root,components):
    tooling=load(root/"reports/toolchain-provenance.json")
    vendored=load(root/"reports/dependency-provenance.json")["forge-std"]
    extra=[{"type":"library","bom-ref":"vendor:forge-std","name":"forge-std","version":vendored["version"],
            "properties":[{"name":"fundkit:gitCommit","value":vendored["commit"]},{"name":"fundkit:archiveSha256","value":vendored["archiveSha256"]}]}]
    for name,version in [("Solidity",tooling["solidity"]),("Foundry",tooling["foundry"]),("Node.js","22.23.5"),("PostgreSQL","16.16")]:
        extra.append({"type":"application","bom-ref":"tool:"+name,"name":name,"version":version,"properties":[{"name":"fundkit:inventory","value":"build-or-test-tool"}]})
    py={}
    for p in ("ci/constraints-audit.txt","formal/requirements.txt","formal/requirements-symbolic.txt"):
        for line in (root/p).read_text().splitlines():
            if not line or line.startswith("#"):continue
            name,version=line.split("==",1);py[(name,version)]=True
    for name,version in sorted(py):
        extra.append({"type":"library","bom-ref":"python:"+name+"@"+version,"name":name,"version":version,
                      "purl":"pkg:pypi/"+quote(name,safe="")+"@"+version,
                      "scope":"optional","properties":[{"name":"fundkit:inventory","value":"pinned-analysis-requirement; actual transitive install inventory in CI"}]})
    return {"bomFormat":"CycloneDX","specVersion":"1.5","version":1,
            "metadata":{"component":{"type":"application","bom-ref":"fundkit:"+VERSION,"name":"FundKit","version":VERSION},
            "properties":[{"name":"fundkit:scope","value":"Declared npm lock (all platforms), vendor and pinned analysis/build tools; not runtime-installed graph or license audit"}]},
            "components":components+extra}

def bundle(files,out):
    # ZIP_STORED avoids platform-dependent compression. Fixed DOS timestamps and file permissions.
    with ZipFile(out,"w",compression=ZIP_STORED,allowZip64=False) as z:
        for path,data in sorted(files.items()):
            info=ZipInfo("FundKit-"+VERSION+"/"+path,date_time=(1980,1,1,0,0,0))
            info.create_system=3;info.external_attr=(0o100644<<16);info.compress_type=ZIP_STORED
            z.writestr(info,data)
    with ZipFile(out) as z:
        if z.testzip() is not None: raise ValueError("Invalid generated archive")
        for path,data in files.items():
            if z.read("FundKit-"+VERSION+"/"+path)!=data:raise ValueError("Archive payload mismatch")

def main():
    args=sys.argv[1:]
    if args not in (["check"],["bundle"]):raise SystemExit("Usage: python3 ci/release_bundle.py check|bundle")
    paths=tracked_paths(ROOT);files=checked_files(ROOT,paths);components=supply_policy(ROOT)
    if subprocess.run(["git","-C",str(ROOT),"diff","HEAD","--quiet","--"],check=False).returncode:
        raise SystemExit("Tracked working tree differs from HEAD")
    print(f"Verified {len(files)} tracked files (including manifest), {len(components)} npm lock components and workflow pins.")
    if args==["check"]:return
    out=ROOT/"reports/release-candidate";out.mkdir(parents=True,exist_ok=True)
    archive=out/("FundKit-"+VERSION+".zip")
    bundle(files,archive);second=out/"reproducibility-check.zip";bundle(files,second)
    if sha(archive.read_bytes())!=sha(second.read_bytes()):raise ValueError("Archive is not reproducible")
    second.unlink()
    (out/"sbom.cdx.json").write_bytes(canonical(sbom(ROOT,components)))
    prov={"schemaVersion":1,"release":VERSION,"status":"unsigned-integration-candidate","productionApproved":False,
          "sourceCommit":git(ROOT,"rev-parse","HEAD").decode().strip(),"sourceTree":git(ROOT,"rev-parse","HEAD^{tree}").decode().strip(),
          "manifestSha256":sha(files[MANIFEST]),"ciRunId":os.environ.get("GITHUB_RUN_ID"),
          "ciRunAttempt":os.environ.get("GITHUB_RUN_ATTEMPT"),"sourceFiles":len(files),
          "sbomScope":"Declared dependency inventory; see CI installed-package reports",
          "reproducibleSourceBundle":True,"independentAudit":False,"publicFundDeployment":False}
    (out/"provenance.json").write_bytes(canonical(prov))
    payload=[archive,out/"sbom.cdx.json",out/"provenance.json"]
    (out/"SHA256SUMS.txt").write_text("".join(sha(p.read_bytes())+"  "+p.name+"\n" for p in payload))
    print("Generated reproducible source ZIP, SBOM and unsigned provenance.")
if __name__=="__main__":
    try: main()
    except (ValueError,KeyError,TypeError,OSError) as e: raise SystemExit(str(e))
