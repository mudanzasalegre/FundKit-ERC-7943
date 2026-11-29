#!/usr/bin/env python3
"""Read-only exact-commit CI gate. Job success is not an audit or public deployment."""
import json, os, re, subprocess, sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener
from urllib.error import HTTPError, URLError
from release_bundle import ROOT, VERSION, MANIFEST, sha

REPO = "mudanzasalegre/FundKit-ERC-7943"
WORKFLOWS = {
    "verify.yml": ({"sdk", "forks (cancun)", "forks (osaka)", "forks (amsterdam)", "audit", "formal", "strict-privileges"}, {"fork-cancun", "fork-osaka", "fork-amsterdam", "security-analysis", "formal-smt-evidence"}),
    "resilience.yml": ({"postgres"}, {"resilient-local-evidence"}),
    "release-candidate.yml": ({"reproducible-candidate", "symbolic", "broad-fee-symbolic"}, {"unsigned-fundkit-3.0-rc8-candidate", "symbolic-evidence", "broad-fee-symbolic-evidence"}),
    "sepolia-readonly.yml": ({"preflight", "independent-endpoints"}, {"sepolia-readonly-evidence", "sepolia-independent-endpoint-evidence"}),
}
def require(ok, message):
    if not ok: raise ValueError(message)
def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args], text=True).strip()
class NoApiRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Repository identity is fixed. Never forward the API token on redirects.
        return None
def api(path, **params):
    require(path.startswith("/repos/"+REPO+"/"), "Unexpected GitHub API path")
    headers={"Accept":"application/vnd.github+json","X-GitHub-Api-Version":"2022-11-28","User-Agent":"FundKit-candidate-gate"}
    token=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token: headers["Authorization"]="Bearer "+token
    url="https://api.github.com"+path+("?" + urlencode(params) if params else "")
    with build_opener(NoApiRedirect()).open(Request(url,headers=headers), timeout=20) as response:
        raw=response.read(8*1024*1024+1)
    require(len(raw)<=8*1024*1024,"GitHub response exceeds bound")
    return json.loads(raw)
def positive_id(value):
    require(type(value) is int and value>0,"Invalid GitHub identifier")
    return value
def complete_list(response, key):
    rows=response[key]
    require(isinstance(rows,list) and response["total_count"]==len(rows),"Incomplete GitHub result; inspect pagination")
    return rows
def validate_run(run, commit):
    require(run.get("head_sha")==commit and (run.get("head_repository") or {}).get("full_name")==REPO,"Wrong run repository or commit")
    require(run.get("event") in {"push","workflow_dispatch"},"Only exact-head push or workflow_dispatch runs are accepted")
    require(run.get("status")=="completed","Latest exact-commit run is not completed")
    require(run.get("conclusion")=="success","Latest exact-commit run is not successful")
    return positive_id(run["id"]), positive_id(run["run_attempt"])
def validate_jobs(rows, expected, run_id, attempt, commit):
    require(len({j["name"] for j in rows})==len(rows),"Duplicate job names")
    require({j["name"] for j in rows}==expected,"Required job set differs")
    for j in rows:
        require(j.get("head_sha")==commit and j.get("run_id")==run_id and j.get("run_attempt",attempt)==attempt,"Job provenance mismatch")
        require(j.get("status")=="completed" and j.get("conclusion")=="success","Non-successful required job")
    return sorted(j["name"] for j in rows)
def validate_artifacts(rows, expected, run_id, commit):
    found={}
    for a in rows:
        name=a["name"]
        if name not in expected: continue
        require(name not in found and a.get("expired") is False and type(a.get("size_in_bytes")) is int and a["size_in_bytes"]>0,"Missing, expired or duplicate artifact")
        w=a.get("workflow_run") or {}
        require(w.get("id")==run_id and w.get("head_sha")==commit,"Artifact provenance mismatch")
        digest=a.get("digest")
        require(isinstance(digest,str) and re.fullmatch(r"sha256:[0-9a-f]{64}",digest),"Artifact digest missing")
        found[name]={"name":name,"id":positive_id(a["id"]),"digest":digest,"bytes":a["size_in_bytes"]}
    require(set(found)==expected,"Required artifacts missing")
    return [found[n] for n in sorted(found)]
def evaluate(commit, fetch=api):
    require(re.fullmatch(r"[0-9a-f]{40}",commit),"Invalid commit")
    base="/repos/"+REPO+"/actions/"
    results=[]
    for workflow,(jobs,artifacts) in WORKFLOWS.items():
        try:
            response=fetch(base+"workflows/"+workflow+"/runs",head_sha=commit,per_page=100)
            rows=complete_list(response,"workflow_runs")
            rows=[run for run in rows if run.get("event") in {"push","workflow_dispatch"}]
            require(rows,"No exact-head push or workflow_dispatch runs")
            # Do not fall back to an older passing run when a newer run failed.
            run=max(rows,key=lambda x:(x["created_at"],positive_id(x["id"])))
            rid,attempt=validate_run(run,commit)
            require(attempt==1,"Rerun artifacts cannot establish attempt provenance; dispatch a fresh run")
            prefix=base+"runs/"+str(rid)
            checked_jobs=validate_jobs(complete_list(fetch(prefix+"/attempts/"+str(attempt)+"/jobs",per_page=100),"jobs"),jobs,rid,attempt,commit)
            checked_artifacts=validate_artifacts(complete_list(fetch(prefix+"/artifacts",per_page=100),"artifacts"),artifacts,rid,commit)
            results.append({"workflow":workflow,"passed":True,"runId":rid,"attempt":attempt,"jobs":checked_jobs,"artifacts":checked_artifacts})
        except (ValueError, KeyError, TypeError, AttributeError, HTTPError, URLError, TimeoutError, OSError) as exc:
            # Do not echo URLs, headers or tokens.
            results.append({"workflow":workflow,"passed":False,"reason":str(exc) if type(exc) is ValueError else type(exc).__name__})
    return results
def main():
    if len(sys.argv)!=2: raise SystemExit("Usage: candidate_gate.py OUTPUT.json")
    subprocess.run([sys.executable,str(ROOT/"ci/release_bundle.py"),"check"],check=True,cwd=ROOT)
    commit=git("rev-parse","HEAD")
    tree=git("rev-parse","HEAD^{tree}")
    manifest=sha((ROOT/MANIFEST).read_bytes())
    results=evaluate(commit)
    subprocess.run([sys.executable,str(ROOT/"ci/release_bundle.py"),"check"],check=True,cwd=ROOT)
    require((commit,tree,manifest)==(git("rev-parse","HEAD"),git("rev-parse","HEAD^{tree}"),sha((ROOT/MANIFEST).read_bytes())),"Source changed during check")
    passed=all(x["passed"] for x in results)
    report={"schemaVersion":1,"release":VERSION,"repository":REPO,"sourceCommit":commit,"sourceTree":tree,"releaseManifestSha256":manifest,"checkedAt":datetime.now(timezone.utc).isoformat(),"ciGatesPassed":passed,"workflows":results,"artifactScope":"GitHub API metadata and digest only; contents require independent review","publicFundLifecycleVerified":False,"independentAudit":False,"productionApproved":False}
    out=Path(sys.argv[1])
    out.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    fd=os.open(out,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,"w") as f: json.dump(report,f,indent=2);f.write("\n")
    print("CI evidence complete" if passed else "CI gates incomplete")
    return 0 if passed else 1
if __name__=="__main__":
    try: sys.exit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as e: raise SystemExit("Candidate gate failed: "+type(e).__name__)
