#!/usr/bin/env python3
"""Verify original GitHub artifact ZIPs against live exact-commit metadata and evidence contents.

No artifact extraction, signing, chain writes or production authorization.
"""
import hashlib, io, json, math, os, re, runpy, stat, subprocess, sys, tempfile
from pathlib import Path, PurePosixPath
from zipfile import ZipFile, BadZipFile
from datetime import datetime, timezone
from candidate_gate import evaluate, require, git, REPO
from release_bundle import ROOT, VERSION, MANIFEST, checked_files, tracked_paths, sha, canonical, sbom, supply_policy
from check_slither import validate as validate_slither
from mutation_campaign import verify_report as verify_mutation_report
from governance_mutation import verify_report as verify_governance_report
from check_symbolic import EXPECTED as SYMBOLIC_EXPECTED
from protocol_evidence import verify_stateful_log, verify_cross_module_log

MAX_ARCHIVE=128*1024*1024
MAX_ENTRY=64*1024*1024
MAX_EXPANDED=256*1024*1024
MAX_FILES=4096
HEX=re.compile(r"[0-9a-f]{64}")
def valid_path(name):
    p=PurePosixPath(name)
    return bool(name) and name!="." and not p.is_absolute() and str(p)==name and ".." not in p.parts and "\\" not in name and ":" not in name and not any(ord(c)<32 for c in name)
def unique_json(pairs):
    result={}
    for key,value in pairs:
        require(key not in result,"Duplicate JSON field")
        result[key]=value
    return result
def json_data(raw):
    def invalid(_): raise ValueError("Nonfinite JSON number")
    def finite_float(value):
        number=float(value)
        require(math.isfinite(number),"Nonfinite JSON number")
        return number
    return json.loads(raw,object_pairs_hook=unique_json,parse_constant=invalid,parse_float=finite_float)
class Archive:
    def __init__(self, raw):
        require(len(raw)<=MAX_ARCHIVE,"Archive exceeds limit")
        self.z=ZipFile(io.BytesIO(raw))
        self.entries={}
        seen=set();total=0
        try:
            infos=self.z.infolist()
            require(len(infos)<=MAX_FILES,"Too many ZIP members")
            for i in infos:
                require(i.orig_filename==i.filename,"Truncated ZIP member name")
                name=i.filename.rstrip("/") if i.is_dir() else i.filename
                mode=stat.S_IFMT(i.external_attr>>16)
                require(valid_path(name) and name.casefold() not in seen,"Unsafe or duplicate ZIP path")
                seen.add(name.casefold())
                require(not i.flag_bits&1 and mode in (0,stat.S_IFREG,stat.S_IFDIR) and (mode!=stat.S_IFDIR or i.is_dir()) and (mode!=stat.S_IFREG or not i.is_dir()),"Encrypted or nonregular ZIP member")
                require(i.file_size<=MAX_ENTRY,"ZIP member exceeds limit")
                total+=i.file_size
                require(total<=MAX_EXPANDED,"Expanded ZIP exceeds limit")
                if not i.is_dir(): self.entries[name]=i
            require(bool(self.entries),"Empty ZIP")
            file_names={n.casefold() for n in self.entries}
            require(not any(str(p).casefold() in file_names for n in self.entries for p in PurePosixPath(n).parents),"File-directory ZIP path collision")
        except Exception:
            self.z.close()
            raise
    def __enter__(self):return self
    def __exit__(self,*args):self.z.close()
    def read(self,name):
        require(name in self.entries,"Missing artifact member: "+name)
        with self.z.open(self.entries[name]) as f: raw=f.read(MAX_ENTRY+1)
        require(len(raw)==self.entries[name].file_size and len(raw)<=MAX_ENTRY,"ZIP member size mismatch")
        return raw
    def json(self,name):return json_data(self.read(name))
    def inventory(self):
        # Read every file: verifies CRC and binds all bytes, not just selected reports.
        return {n:sha(self.read(n)) for n in sorted(self.entries)}
def verified_raw(path,meta):
    require(path.is_file() and not path.is_symlink(),"Missing original ZIP")
    require(0<meta["bytes"]<=MAX_ARCHIVE and path.stat().st_size==meta["bytes"],"Artifact size mismatch")
    with path.open("rb") as f: raw=f.read(MAX_ARCHIVE+1)
    require(len(raw)==meta["bytes"] and "sha256:"+sha(raw)==meta["digest"],"Artifact digest mismatch")
    return raw
def verify_release(a,ctx,run):
    p=a.json("provenance.json")
    require(p["release"]==VERSION and p["sourceCommit"]==ctx["commit"] and p["sourceTree"]==ctx["tree"] and p["manifestSha256"]==sha(ctx["source"][MANIFEST]) and p["sourceFiles"]==len(ctx["source"]) and str(p["ciRunId"])==str(run) and str(p["ciRunAttempt"])=="1" and p["reproducibleSourceBundle"] is True and p["productionApproved"] is False,"Release provenance mismatch")
    source_zip="FundKit-"+VERSION+".zip"
    payload={source_zip,"sbom.cdx.json","provenance.json","build-fingerprints.json","npm-audit.json","npm-installed.json","toolchain.txt"}
    require(set(a.entries)==payload|{"SHA256SUMS.txt"},"Unexpected release members")
    sums={}
    for line in a.read("SHA256SUMS.txt").decode().splitlines():
        digest,name=line.split("  ",1)
        require(name not in sums and HEX.fullmatch(digest),"Invalid release checksum row")
        sums[name]=digest
    require(set(sums)==payload and all(sha(a.read(n))==d for n,d in sums.items()),"Release payload checksum mismatch")
    prefix="FundKit-"+VERSION+"/"
    with Archive(a.read(source_zip)) as inner:
        require(set(inner.entries)=={prefix+n for n in ctx["source"]},"Source archive file set mismatch")
        require(all(inner.read(prefix+n)==raw for n,raw in ctx["source"].items()),"Source archive content mismatch")
    sbom=a.json("sbom.cdx.json")
    require(sbom["bomFormat"]=="CycloneDX" and sbom["metadata"]["component"]["version"]==VERSION and bool(sbom["components"]),"Invalid SBOM")
    require(a.read("sbom.cdx.json")==ctx["expected_sbom"],"SBOM differs from exact-source dependency policy")
    build=a.json("build-fingerprints.json")
    require(build["equal"] is True and build["productionContracts"]==len(build["fingerprints"])>=20 and all(HEX.fullmatch(v) for v in build["fingerprints"].values()),"Build comparison incomplete")
    audit=a.json("npm-audit.json")
    require(not audit.get("error") and audit["metadata"]["vulnerabilities"]["total"]==0,"npm vulnerability gate failed")
    require(bool(a.json("npm-installed.json")) and bool(a.read("toolchain.txt")),"Missing dependency/toolchain evidence")
def verify_fork(a,fork,ctx):
    m=a.json("matrix-"+fork+".json")
    require(m["release"]==VERSION and m["selected"]==[fork] and m["portableCompilerTarget"]=="cancun" and m["status"]=="passed_selected_forks","Fork matrix incomplete")
    expected={n:sha(b) for n,b in ctx["source"].items() if n.startswith(("src/","test/","sdk/src/","sdk/test/","api/","ops/","validation/","scripts/","script/","lib/forge-std/src/")) or n in ("foundry.toml","package.json","package-lock.json")}
    require(m["sourceSha256"]==expected,"Fork source hashes mismatch")
    steps=m["steps"]
    require(len(steps)==5 and all(s["status"]=="passed" and s["exitCode"]==0 for s in steps),"Fork step failed or missing")
    if fork=="cancun":
        verify_mutation_report(a.json("mutation/summary.json"),lambda n:a.read("mutation/"+n),ctx)
        verify_governance_report(a.json("governance-mutation/summary.json"),lambda n:a.read("governance-mutation/"+n),ctx)
    verify_stateful_log(a.read(fork+"/protocol-stateful.log"))
    verify_cross_module_log(a.read(fork+"/cross-module-faults.log"))
    res=a.json(fork+"/results.json");pricing=a.json(fork+"/fork-pricing.json")
    require(res["chainId"]=="31337" and res["hardfork"]==fork and res["passed"]>=34 and pricing["expectedFork"]==fork and pricing["pricingFingerprint"] is True and pricing["broadcast"] is False,"Fork integration evidence incomplete")
def verify_formal(a,ctx):
    p=a.json("proof-results.json");rows=p["obligations"]
    expected_queries=ctx["obligations"]
    require(bool(expected_queries) and p["source_sha256"]==ctx["solidity"] and p["passed"]==len(rows)==len(expected_queries) and p["failed"]==0,"Formal evidence incomplete")
    ids=set()
    for row in rows:
        ident=row["id"]
        require(re.fullmatch(r"[A-Z]+-[0-9]+-[a-z0-9-]+",ident) and ident not in ids,"Invalid obligation identity")
        ids.add(ident)
        require(ident in expected_queries,"Unknown SMT obligation")
        local=expected_queries[ident]
        expected=row["expected"]
        require(expected==local["expected"] and row["scope"]==local["scope"],"SMT obligation metadata mismatch")
        require(expected in ("sat","unsat") and row["passed"] is True and row["result"]==["sat",expected],"Unproved obligation")
        query=a.read("smt/"+ident+".smt2")
        require(query==(local["smt"]+"(exit)\n").encode() and sha(query[:-7])==row["query_sha256"],"SMT query differs from exact source")
    fee_proofs={"FIN-01-fee-bounded","FIN-05-fee-quarter","FIN-06-fee-full-rate"}
    negative_controls={"NEG-01-unreserved-redemption","NEG-02-round-up-mint","NEG-03-double-refund","NEG-04-double-fee-debit","NEG-05-refund-wrong-payer","NEG-06-unguarded-relay"}
    require(ids==set(expected_queries) and fee_proofs<=ids and all(expected_queries[i]["expected"]=="unsat" for i in fee_proofs) and {r["id"] for r in rows if r["expected"]=="sat"}==negative_controls,"Missing fee proof or negative controls")
def verify_resilience(a,ctx,run):
    dossier=a.json("institutional/dossier.json")
    require(dossier["release"]==VERSION and dossier["sourceCommit"]==ctx["commit"] and str(dossier["ciRun"])==str(run) and dossier["localLifecycleVerified"] is True and dossier["publicFundLifecycleVerified"] is False and dossier["productionApproved"] is False,"Local dossier provenance mismatch")
    expected={"RELEASE_MANIFEST.json","reports/glamsterdam-runs/amsterdam/institutional-evidence.json","reports/glamsterdam-runs/amsterdam/institutional-journal.json","reports/glamsterdam-runs/amsterdam/results.json","reports/glamsterdam-runs/amsterdam/postgres-operations.json","reports/institutional/load.json"}
    rows=dossier["files"]
    require(len(rows)==len(expected) and {r["path"] for r in rows}==expected,"Dossier file set mismatch")
    for row in rows:
        n=row["path"];raw=ctx["source"][MANIFEST] if n==MANIFEST else a.read(n.removeprefix("reports/"))
        require(len(raw)==row["bytes"] and sha(raw)==row["sha256"],"Dossier member digest mismatch")
    ev=a.json("glamsterdam-runs/amsterdam/institutional-evidence.json")
    load=a.json("institutional/load.json")
    require(ev["scope"]=="isolated-local-anvil" and ev["publicFundLifecycleVerified"] is False and ev["reconciliation"]["ready"] is True and len(ev["journey"]["distinctRequests"])==4,"Local lifecycle incomplete")
    require(load["sourceCommit"]==ctx["commit"] and len(load["cases"])==2 and {c["investors"] for c in load["cases"]}=={250,1000} and all(c["checks"]=="passed" and c["realPostgres"] is True and c["syntheticRpc"] is True for c in load["cases"]),"Load evidence incomplete")
def verify_artifact(name,a,ctx,run):
    if name=="unsigned-fundkit-3.0-rc9-candidate":verify_release(a,ctx,run)
    elif name in ("fork-cancun","fork-osaka","fork-amsterdam"):verify_fork(a,name[5:],ctx)
    elif name=="formal-smt-evidence":verify_formal(a,ctx)
    elif name=="security-analysis":
        with tempfile.TemporaryDirectory() as td:
            t=Path(td)
            for n in ("slither.json","static-source-provenance.json"):(t/n).write_bytes(a.read(n))
            validate_slither(ROOT,t/"slither.json",ROOT/"reports/slither-triage.json",t/"static-source-provenance.json")
    elif name=="resilient-local-evidence":verify_resilience(a,ctx,run)
    elif name=="symbolic-evidence":
        p=a.json("summary.json")
        fee_lemmas=["FIN-05-fee-quarter","FIN-06-fee-full-rate"]
        require(len(p["positive"])==len(SYMBOLIC_EXPECTED) and set(p["positive"])==SYMBOLIC_EXPECTED and p["positiveExitCode"]==0 and p["negativeExitCode"]==1 and p["negativeControl"]=="counterexample_expected" and p["productionApproved"] is False and p["status"]=="passed" and p["monolithicProofClaimed"] is False and p["requiresSeparateMathObligations"]==fee_lemmas and set(fee_lemmas)<=set(ctx["obligations"]),"Symbolic evidence incomplete")
        positive=a.read("MathSymbolicTest.log").decode();negative=a.read("MathSymbolicNegativeControl.log").decode()
        passed=re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(",positive)
        inconclusive=r"\[(?:ERROR|TIMEOUT|UNKNOWN)\]|counterexample-unknown|counterexample-invalid|PROCESS TIMEOUT"
        require(len(passed)==len(SYMBOLIC_EXPECTED) and set(passed)==set(p["positive"]) and not re.search(inconclusive+r"|\[FAIL\]",positive,re.I),"Positive symbolic log mismatch")
        values=re.findall(r"^\s+p_x_uint8_[A-Za-z0-9_]+\s*=\s*(0x[0-9a-fA-F]+|[0-9]+)\s*$",negative,re.M)
        require(len(values)==1 and 0<int(values[0],16 if values[0].startswith("0x") else 10)<=255 and re.findall(r"\[FAIL\]\s+(check_[A-Za-z0-9_]+)\(",negative)==["check_falseClaim"] and re.search(r"Counterexample:\s*",negative,re.I) and not re.search(inconclusive+r"|\[PASS\]",negative,re.I),"Negative symbolic control missing")
    elif name=="broad-fee-symbolic-evidence":
        p=a.json("summary.json")
        require(p["status"]=="equivalence_proved_in_stated_bounded_domain" and p["exitCode"]==0 and p["requiresSeparateMathObligation"]=="FIN-01-fee-bounded" and p["monolithicProofClaimed"] is False and p["productionApproved"] is False  ,"Broad fee equivalence not proved")
        log=a.read("halmos.log").decode()
        require(re.findall(r"\[PASS\]\s+(check_[A-Za-z0-9_]+)\(",log)==["check_feeEquivalence"] and not re.search(r"\[(?:FAIL|ERROR|TIMEOUT)\]|counterexample-unknown|counterexample-invalid|PROCESS TIMEOUT",log,re.I),"Broad fee symbolic log mismatch")
    elif name=="sepolia-readonly-evidence":
        p=a.json("preflight.json")
        require(p["chainId"]=="11155111" and p["readOnly"] is True and p["broadcast"] is False and p["publicDeploymentVerified"] is False and p["pricing"]["pricingFingerprint"] is True,"Sepolia pricing preflight incomplete")
    elif name=="sepolia-independent-endpoint-evidence":
        p=a.json("quorum.json")
        require(p["chainId"]=="11155111" and p["providers"] in (2,3) and p["readOnly"] is True and p["broadcast"] is False and p["publicFundLifecycleVerified"] is False,"Sepolia quorum preflight incomplete")
    else:raise ValueError("Unknown required artifact")
def main():
    require(len(sys.argv)==3,"Usage: audit_packet.py ARTIFACT_DIRECTORY OUTPUT.json")
    directory,out=Path(sys.argv[1]),Path(sys.argv[2])
    subprocess.run([sys.executable,str(ROOT/"ci/release_bundle.py"),"check"],cwd=ROOT,check=True)
    source=checked_files(ROOT,tracked_paths(ROOT));commit=git("rev-parse","HEAD");tree=git("rev-parse","HEAD^{tree}")
    ctx={"source":source,"commit":commit,"tree":tree,"solidity":{n:sha(b) for n,b in source.items() if n.startswith("src/") and n.endswith(".sol")}}
    obligations=runpy.run_path(str(ROOT/"formal/verify.py"))["OBLIGATIONS"]
    ctx["obligations"]={o["id"]:o for o in obligations}
    ctx["expected_sbom"]=canonical(sbom(ROOT,supply_policy(ROOT)))
    workflows=evaluate(commit)
    require(all(w["passed"] for w in workflows),"Live exact-commit CI gate incomplete")
    records=[]
    for w in workflows:
        for meta in w["artifacts"]:
            raw=verified_raw(directory/(str(meta["id"])+".zip"),meta)
            with Archive(raw) as a:
                verify_artifact(meta["name"],a,ctx,w["runId"])
                records.append({**meta,"workflow":w["workflow"],"runId":w["runId"],"members":a.inventory()})
    require(len(records)==11 and len({x["id"] for x in records})==11,"Artifact count or identity mismatch")
    # Check that API evidence and the local tree did not change during review.
    require(evaluate(commit)==workflows and git("rev-parse","HEAD")==commit and git("rev-parse","HEAD^{tree}")==tree and checked_files(ROOT,tracked_paths(ROOT))==source,"Source or CI changed during verification")
    report={"schemaVersion":1,"release":VERSION,"repository":REPO,"sourceCommit":commit,"sourceTree":tree,"releaseManifestSha256":sha(source[MANIFEST]),"checkedAt":datetime.now(timezone.utc).isoformat(),"ciArtifactIntegrityVerified":True,"artifactContentsChecked":True,"scope":"Required CI artifact bytes and selected semantic checks; no external audit","artifacts":records,"publicFundLifecycleVerified":False,"independentAudit":False,"productionApproved":False}
    out.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    fd=os.open(out,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
    with os.fdopen(fd,"w") as f:json.dump(report,f,indent=2);f.write("\n")
    print("CI audit packet verified; public lifecycle and production approval remain false.")
if __name__=="__main__":
    try:main()
    except (ValueError,KeyError,TypeError,AttributeError,OSError,BadZipFile,subprocess.CalledProcessError) as exc:raise SystemExit("Audit packet rejected: "+type(exc).__name__+((": "+str(exc)) if type(exc) is ValueError else ""))
