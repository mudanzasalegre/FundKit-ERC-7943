import copy, threading, unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.request import Request, build_opener
from candidate_gate import REPO, WORKFLOWS, NoApiRedirect, evaluate, validate_run, validate_jobs, validate_artifacts
SHA="a"*40
def mock():
    data={}
    for i,(wf,(jobs,artifacts)) in enumerate(WORKFLOWS.items(),1):
        run={"id":i,"run_attempt":1,"created_at":"2026-11-28T00:00:00Z","head_sha":SHA,"head_repository":{"full_name":REPO},"event":"push","status":"completed","conclusion":"success"}
        j=[{"name":name,"head_sha":SHA,"run_id":i,"run_attempt":1,"status":"completed","conclusion":"success"} for name in jobs]
        a=[{"name":name,"id":k+1,"expired":False,"size_in_bytes":1024,"digest":"sha256:"+"b"*64,"workflow_run":{"id":i,"head_sha":SHA}} for k,name in enumerate(artifacts)]
        data["workflows/"+wf+"/runs"]={"total_count":1,"workflow_runs":[run]}
        data["runs/"+str(i)+"/attempts/1/jobs"]={"total_count":len(j),"jobs":j}
        data["runs/"+str(i)+"/artifacts"]={"total_count":len(a),"artifacts":a}
    return data
def run(data):
    return evaluate(SHA,lambda path,**_:copy.deepcopy(data[path.split("/actions/")[1]]))
class CandidateGateTests(unittest.TestCase):
    def test_api_redirect_cannot_forward_authorization(self):
        calls=[]
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*args): pass
            def do_GET(self):
                calls.append((self.path,self.headers.get("Authorization")))
                self.send_response(302)
                self.send_header("Location",f"http://127.0.0.1:{self.server.server_port}/untrusted")
                self.end_headers()
        with ThreadingHTTPServer(("127.0.0.1",0),Handler) as server:
            thread=threading.Thread(target=server.serve_forever,kwargs={"poll_interval":0.01},daemon=True)
            thread.start()
            try:
                request=Request(f"http://127.0.0.1:{server.server_port}/api",headers={"Authorization":"Bearer sentinel"})
                with self.assertRaises(HTTPError) as failure:
                    build_opener(NoApiRedirect()).open(request,timeout=2)
                self.assertEqual(failure.exception.code,302)
                failure.exception.close()
                self.assertEqual(calls,[("/api","Bearer sentinel")])
            finally:
                server.shutdown();thread.join()
    def test_complete(self):
        self.assertTrue(all(r["passed"] for r in run(mock())))
    def test_newer_failed_run_blocks(self):
        d=mock();p=d["workflows/verify.yml/runs"];p["workflow_runs"].append({**p["workflow_runs"][0],"id":99,"created_at":"2026-11-29T00:00:00Z","conclusion":"failure"});p["total_count"]=2
        self.assertFalse(run(d)[0]["passed"])
    def test_wrong_commit(self):
        d=mock();d["workflows/verify.yml/runs"]["workflow_runs"][0]["head_sha"]="b"*40
        self.assertFalse(run(d)[0]["passed"])
    def test_missing_job(self):
        d=mock();v=d["runs/1/attempts/1/jobs"];v["jobs"].pop();v["total_count"]-=1
        self.assertFalse(run(d)[0]["passed"])
    def test_skipped_job(self):
        d=mock();d["runs/1/attempts/1/jobs"]["jobs"][0]["conclusion"]="skipped"
        self.assertFalse(run(d)[0]["passed"])
    def test_missing_artifact_digest(self):
        d=mock();d["runs/1/artifacts"]["artifacts"][0].pop("digest")
        self.assertFalse(run(d)[0]["passed"])
    def test_expired_artifact(self):
        d=mock();d["runs/1/artifacts"]["artifacts"][0]["expired"]=True
        self.assertFalse(run(d)[0]["passed"])
    def test_wrong_artifact_commit(self):
        d=mock();d["runs/1/artifacts"]["artifacts"][0]["workflow_run"]["head_sha"]="c"*40
        self.assertFalse(run(d)[0]["passed"])
    def test_incomplete_pagination(self):
        d=mock();d["runs/1/attempts/1/jobs"]["total_count"]+=1
        self.assertFalse(run(d)[0]["passed"])
    def test_no_run(self):
        d=mock();d["workflows/verify.yml/runs"]={"total_count":0,"workflow_runs":[]}
        self.assertFalse(run(d)[0]["passed"])
    def test_rerun_blocks_stale_artifacts(self):
        d=mock();d["workflows/verify.yml/runs"]["workflow_runs"][0]["run_attempt"]=2
        v=d.pop("runs/1/attempts/1/jobs")
        for j in v["jobs"]:j["run_attempt"]=2
        d["runs/1/attempts/2/jobs"]=v
        self.assertFalse(run(d)[0]["passed"])
    def test_pr_merge_only_is_not_exact_source(self):
        d=mock();d["workflows/verify.yml/runs"]["workflow_runs"][0]["event"]="pull_request"
        self.assertFalse(run(d)[0]["passed"])
    def test_pr_does_not_mask_failed_push(self):
        d=mock();v=d["workflows/verify.yml/runs"];v["workflow_runs"][0]["conclusion"]="failure"
        v["workflow_runs"].append({**v["workflow_runs"][0],"event":"pull_request","id":99,"created_at":"2026-11-29T00:00:00Z","conclusion":"success"});v["total_count"]=2
        self.assertFalse(run(d)[0]["passed"])
    def test_attempt_field_optional_in_job_api(self):
        d=mock()
        for j in d["runs/1/attempts/1/jobs"]["jobs"]:j.pop("run_attempt")
        self.assertTrue(run(d)[0]["passed"])
if __name__=="__main__":unittest.main()
