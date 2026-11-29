import copy, io, json, runpy, subprocess, sys, tempfile, unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo
import audit_packet as packet
from candidate_gate import REPO, WORKFLOWS, evaluate
from audit_packet import Archive, verified_raw, json_data, verify_formal
from release_bundle import ROOT, VERSION, MANIFEST, sha, canonical, bundle, checked_files, tracked_paths, sbom, supply_policy
from check_slither import config_hashes, semantic, source_hashes
from mutation_campaign import CASES, BASELINE_TESTS, MANAGER, baseline_record, mutation_record, build_report
from test_mutation_campaign import fixture_logs
from test_governance_mutation import fixture_logs as governance_logs
from governance_mutation import build_report as build_governance_report
from check_symbolic import EXPECTED as SYMBOLIC_EXPECTED
from test_protocol_evidence import valid_log as protocol_log, cross_log
def archive(rows):
    b=io.BytesIO()
    with ZipFile(b,"w") as z:
        for name,data in rows:z.writestr(name,data)
    return b.getvalue()
class AuditPacketTests(unittest.TestCase):
    def test_inventory(self):
        raw=archive([("a.json",b'{"ok":true}'),("sub/b",b"hello")])
        with Archive(raw) as a:
            self.assertEqual(a.json("a.json"),{"ok":True})
            self.assertEqual(a.inventory()["sub/b"],sha(b"hello"))
    def test_paths(self):
        for name in ["../x","/x","a/../x","a\\x","C:/x","a//x","./x"]:
            with self.subTest(name=name),self.assertRaises(ValueError):Archive(archive([(name,b"x")]))
    def test_case_collision(self):
        with self.assertRaises(ValueError):Archive(archive([("A",b"x"),("a",b"y")]))
    def test_symlink(self):
        entry=ZipInfo("link");entry.create_system=3;entry.external_attr=0o120777<<16
        with self.assertRaises(ValueError):Archive(archive([(entry,b"/etc/passwd")]))
    def test_missing_member(self):
        with Archive(archive([("x",b"a")])) as a:
            with self.assertRaises(ValueError):a.read("y")
    def test_duplicate_json(self):
        with self.assertRaises(ValueError):json_data(b'{"x":1,"x":2}')
        with self.assertRaises(ValueError):json_data(b'{"x":NaN}')
        with self.assertRaises(ValueError):json_data(b'{"x":1e999}')
        with self.assertRaises(ValueError):json_data(b'{"x":-1e999}')
        self.assertEqual(json_data(b'{"x":1.5}'),{"x":1.5})
    def test_digest_and_size(self):
        raw=archive([("x",b"y")])
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"1.zip";p.write_bytes(raw)
            meta={"bytes":len(raw),"digest":"sha256:"+sha(raw)}
            self.assertEqual(verified_raw(p,meta),raw)
            with self.assertRaises(ValueError):verified_raw(p,{**meta,"digest":"sha256:"+"0"*64})
            with self.assertRaises(ValueError):verified_raw(p,{**meta,"bytes":len(raw)+1})
    def test_formal_missing_rows(self):
        with Archive(archive([("proof-results.json",b'{"source_sha256":{},"passed":0,"failed":0,"obligations":[]}')])) as a:
            with self.assertRaises(ValueError):verify_formal(a,{"solidity":{},"obligations":{}})
    def test_file_directory_collision(self):
        with self.assertRaises(ValueError):Archive(archive([("A",b"x"),("a/child",b"y")]))
    def test_exact_smt_queries(self):
        ids=["FIN-01-fee-bounded","FIN-05-fee-quarter","FIN-06-fee-full-rate","NEG-01-unreserved-redemption","NEG-02-round-up-mint","NEG-03-double-refund","NEG-04-double-fee-debit","NEG-05-refund-wrong-payer","NEG-06-unguarded-relay"]+[f"ACC-{i:02d}-model" for i in range(47)]
        obligations={i:{"id":i,"scope":"math","expected":"sat" if i.startswith("NEG") else "unsat","smt":"(check-sat)\n"} for i in ids}
        rows=[{"id":i,"scope":o["scope"],"expected":o["expected"],"passed":True,"result":["sat",o["expected"]],"query_sha256":sha(o["smt"].encode())} for i,o in obligations.items()]
        report={"source_sha256":{},"passed":len(rows),"failed":0,"obligations":rows}
        members=[("proof-results.json",json.dumps(report))]+[("smt/"+i+".smt2",o["smt"]+"(exit)\n") for i,o in obligations.items()]
        with Archive(archive(members)) as a:verify_formal(a,{"solidity":{},"obligations":obligations})
        # Even a self-consistent changed query and report digest must not pass.
        rows[0]["query_sha256"]=sha(b"(assert false)\n")
        members[0]=("proof-results.json",json.dumps(report))
        members[1]=("smt/"+ids[0]+".smt2","(assert false)\n(exit)\n")
        with Archive(archive(members)) as a:
            with self.assertRaises(ValueError):verify_formal(a,{"solidity":{},"obligations":obligations})

class AuditPacketIntegrationTests(unittest.TestCase):
    """Exercise the real gate, manifest, SBOM, ZIP and semantic verifiers together.

    Only HTTP is replaced. These fabricated fixtures test validation behavior;
    they are never evidence of a successful solver, deployment or public audit.
    """
    @classmethod
    def setUpClass(cls):
        cls.temp=tempfile.TemporaryDirectory()
        cls.root=Path(cls.temp.name)/"source"
        cls.root.mkdir()
        for name in tracked_paths(ROOT):
            path=cls.root/name;path.parent.mkdir(parents=True,exist_ok=True)
            path.write_bytes((ROOT/name).read_bytes())
        # A synthetic reviewed finding exercises the real Slither verifier.
        item={"id":"test-finding","check":"assembly","impact":"Informational","confidence":"High","description":"Fixture assembly review (src/libraries/Math512.sol#1)","elements":[{"source_mapping":{"filename_relative":"src/libraries/Math512.sol"}}]}
        sources,config=source_hashes(cls.root),config_hashes(cls.root)
        finding={**{k:item[k] for k in ("id","check","impact","confidence")},"prior_id":item["id"],"semantic_sha256":semantic(item),"files":["src/libraries/Math512.sol"],"classification":"intentional_behavior","rationale":"Fixture rationale for testing the review gate only.","incremental_rationale":"Fixture delta rationale for testing the review gate only.","evidence":["src/libraries/Math512.sol"]}
        review={"schemaVersion":2,"tool":"slither-analyzer==0.11.6","reviewed_source_sha256":sources,"reviewed_config_sha256":config,"findings":[finding]}
        (cls.root/"reports/slither-triage.json").write_bytes(canonical(review))
        names=tracked_paths(ROOT)
        manifest={"release":VERSION,"status":"candidate-not-production-approved","files":[{"path":n,"bytes":len((cls.root/n).read_bytes()),"sha256":sha((cls.root/n).read_bytes())} for n in names if n!=MANIFEST]}
        (cls.root/MANIFEST).write_bytes(canonical(manifest))
        subprocess.run(["git","init","-q",str(cls.root)],check=True)
        subprocess.run(["git","-C",str(cls.root),"add","--","."],check=True)
        subprocess.run(["git","-C",str(cls.root),"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","Synthetic audit packet fixture"],check=True)
        cls.commit=cls.git("rev-parse","HEAD")
        cls.tree=cls.git("rev-parse","HEAD^{tree}")
        cls.source=checked_files(cls.root,tracked_paths(cls.root))
        cls.sbom=canonical(sbom(cls.root,supply_policy(cls.root)))
        cls.members={}
        release_name=next(n for n in WORKFLOWS["release-candidate.yml"][1] if n.startswith("unsigned-fundkit-"))
        cls.release_name=release_name
        release_run=list(WORKFLOWS).index("release-candidate.yml")+1
        resilience_run=list(WORKFLOWS).index("resilience.yml")+1
        source_zip=Path(cls.temp.name)/"source.zip"
        bundle(cls.source,source_zip)
        contracts={"src/Fixture.sol:Fixture"+str(i):sha(str(i).encode()) for i in range(20)}
        release={"FundKit-"+VERSION+".zip":source_zip.read_bytes(),"sbom.cdx.json":cls.sbom,"provenance.json":canonical({"release":VERSION,"sourceCommit":cls.commit,"sourceTree":cls.tree,"manifestSha256":sha(cls.source[MANIFEST]),"sourceFiles":len(cls.source),"ciRunId":str(release_run),"ciRunAttempt":"1","reproducibleSourceBundle":True,"productionApproved":False}),"build-fingerprints.json":canonical({"equal":True,"productionContracts":len(contracts),"fingerprints":contracts}),"npm-audit.json":canonical({"metadata":{"vulnerabilities":{"total":0}}}),"npm-installed.json":canonical({"name":"fixture","dependencies":{"example":{"version":"1.0.0"}}}),"toolchain.txt":b"Synthetic fixture; no tool execution claimed.\n"}
        cls.checksums(release)
        cls.members[release_name]=release
        fork_sources={n:sha(b) for n,b in cls.source.items() if n.startswith(("src/","test/","sdk/src/","sdk/test/","api/","ops/","validation/","scripts/","script/","lib/forge-std/src/")) or n in ("foundry.toml","package.json","package-lock.json")}
        for fork in ("cancun","osaka","amsterdam"):
            cls.members["fork-"+fork]={"matrix-"+fork+".json":canonical({"release":VERSION,"selected":[fork],"portableCompilerTarget":"cancun","status":"passed_selected_forks","sourceSha256":fork_sources,"steps":[{"status":"passed","exitCode":0} for _ in range(5)]}),fork+"/results.json":canonical({"chainId":"31337","hardfork":fork,"passed":37}),fork+"/fork-pricing.json":canonical({"expectedFork":fork,"pricingFingerprint":True,"broadcast":False})}
        for fork in ("cancun","osaka","amsterdam"):
            cls.members["fork-"+fork][fork+"/protocol-stateful.log"]=protocol_log()
            cls.members["fork-"+fork][fork+"/cross-module-faults.log"]=cross_log()
        # Synthetic logs exercise the actual mutation-evidence validator, not Foundry.
        logs=fixture_logs()
        rows=[mutation_record(cls.source[MANAGER],c,logs[c[0]+".log"],1) for c in CASES]
        logs["summary.json"]=canonical(build_report(cls.source,cls.commit,cls.tree,baseline_record(logs["baseline.log"],0),rows))
        cls.members["fork-cancun"].update({"mutation/"+n:raw for n,raw in logs.items()})
        governance=governance_logs()
        governance["summary.json"]=canonical(build_governance_report({"source":cls.source,"commit":cls.commit,"tree":cls.tree},governance.__getitem__))
        cls.members["fork-cancun"].update({"governance-mutation/"+n:raw for n,raw in governance.items()})
        obligations=runpy.run_path(str(cls.root/"formal/verify.py"))["OBLIGATIONS"]
        rows=[{"id":o["id"],"scope":o["scope"],"expected":o["expected"],"passed":True,"result":["sat",o["expected"]],"query_sha256":sha(o["smt"].encode())} for o in obligations]
        cls.members["formal-smt-evidence"]={"proof-results.json":canonical({"source_sha256":sources,"passed":len(rows),"failed":0,"obligations":rows}),**{"smt/"+o["id"]+".smt2":(o["smt"]+"(exit)\n").encode() for o in obligations}}
        slither=canonical({"success":True,"results":{"detectors":[item]}})
        cls.members["security-analysis"]={"slither.json":slither,"static-source-provenance.json":canonical({"productionOnly":True,"sameCompilerConfiguration":True,"source_sha256":sources,"config_sha256":config,"report_sha256":sha(slither),"slither_version":"0.11.6"})}
        resilience={"glamsterdam-runs/amsterdam/institutional-evidence.json":canonical({"scope":"isolated-local-anvil","chainId":"31337","fundId":"fixture","publicFundLifecycleVerified":False,"productionApproved":False,"reconciliation":{"ready":True},"journey":{"distinctRequests":[1,2,3,4]}}),"glamsterdam-runs/amsterdam/institutional-journal.json":canonical({"fundId":"fixture","chainId":"31337"}),"glamsterdam-runs/amsterdam/results.json":canonical({"hardfork":"amsterdam","passed":37}),"glamsterdam-runs/amsterdam/postgres-operations.json":canonical({"localAnvil":True,"independentNodes":False}),"institutional/load.json":canonical({"sourceCommit":cls.commit,"cases":[{"investors":n,"events":n*6,"requests":n,"checks":"passed","realPostgres":True,"syntheticRpc":True} for n in (250,1000)]})}
        dossier_files={MANIFEST:cls.source[MANIFEST],**{"reports/"+n:b for n,b in resilience.items()}}
        resilience["institutional/dossier.json"]=canonical({"release":VERSION,"sourceCommit":cls.commit,"ciRun":str(resilience_run),"localLifecycleVerified":True,"publicFundLifecycleVerified":False,"productionApproved":False,"files":[{"path":n,"bytes":len(b),"sha256":sha(b)} for n,b in dossier_files.items()]})
        cls.members["resilient-local-evidence"]=resilience
        positives=sorted(SYMBOLIC_EXPECTED)
        cls.members["symbolic-evidence"]={"summary.json":canonical({"positive":positives,"negativeControl":"counterexample_expected","productionApproved":False,"status":"passed","positiveExitCode":0,"negativeExitCode":1,"requiresSeparateMathObligations":["FIN-05-fee-quarter","FIN-06-fee-full-rate"],"monolithicProofClaimed":False}),"MathSymbolicTest.log":("\n".join("[PASS] "+n+"()" for n in positives)+"\n").encode(),"MathSymbolicNegativeControl.log":b"Counterexample:\n    p_x_uint8_fixture = 0x80\n[FAIL] check_falseClaim()\n"}
        cls.members["broad-fee-symbolic-evidence"]={"summary.json":canonical({"status":"equivalence_proved_in_stated_bounded_domain","exitCode":0,"requiresSeparateMathObligation":"FIN-01-fee-bounded","monolithicProofClaimed":False,"productionApproved":False}),"halmos.log":b"[PASS] check_feeEquivalence()\n"}
        cls.members["sepolia-readonly-evidence"]={"preflight.json":canonical({"chainId":"11155111","readOnly":True,"broadcast":False,"publicDeploymentVerified":False,"pricing":{"pricingFingerprint":True}})}
        cls.members["sepolia-independent-endpoint-evidence"]={"quorum.json":canonical({"chainId":"11155111","providers":2,"readOnly":True,"broadcast":False,"publicFundLifecycleVerified":False})}

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    @classmethod
    def git(cls,*args):
        return subprocess.check_output(["git","-C",str(cls.root),*args],text=True).strip()

    @staticmethod
    def checksums(members):
        members["SHA256SUMS.txt"]="".join(sha(b)+"  "+n+"\n" for n,b in members.items() if n!="SHA256SUMS.txt").encode()

    def collection(self,directory,mutate=None):
        members=copy.deepcopy(self.members)
        if mutate:mutate(members)
        self.checksums(members[self.release_name])
        api={};ident=100
        for run,(workflow,(jobs,names)) in enumerate(WORKFLOWS.items(),1):
            artifacts=[]
            for name in sorted(names):
                ident+=1;raw=archive(list(members[name].items()))
                (directory/(str(ident)+".zip")).write_bytes(raw)
                artifacts.append({"name":name,"id":ident,"expired":False,"size_in_bytes":len(raw),"digest":"sha256:"+sha(raw),"workflow_run":{"id":run,"head_sha":self.commit}})
            api["workflows/"+workflow+"/runs"]={"total_count":1,"workflow_runs":[{"id":run,"run_attempt":1,"created_at":"2026-01-01T00:00:00Z","head_sha":self.commit,"head_repository":{"full_name":REPO},"event":"push","status":"completed","conclusion":"success"}]}
            api["runs/"+str(run)+"/attempts/1/jobs"]={"total_count":len(jobs),"jobs":[{"name":n,"head_sha":self.commit,"run_id":run,"run_attempt":1,"status":"completed","conclusion":"success"} for n in jobs]}
            api["runs/"+str(run)+"/artifacts"]={"total_count":len(artifacts),"artifacts":artifacts}
        return api

    def invoke(self,directory,out,api,change_after_first_gate=None):
        calls=[]
        def fetch(path,**params):
            calls.append((path,params))
            return copy.deepcopy(api[path.split("/actions/")[1]])
        def live(commit):
            result=evaluate(commit,fetch=fetch)
            if len(calls)==len(WORKFLOWS)*3 and change_after_first_gate:change_after_first_gate(api)
            return result
        with patch.object(packet,"ROOT",self.root),patch.object(packet,"git",self.git),patch.object(packet,"evaluate",live),patch.object(sys,"argv",["audit_packet.py",str(directory),str(out)]),redirect_stdout(io.StringIO()):
            packet.main()
        return calls

    def test_all_artifacts_end_to_end_with_real_verifiers(self):
        with tempfile.TemporaryDirectory() as td:
            directory=Path(td);api=self.collection(directory);out=directory/"packet.json"
            calls=self.invoke(directory,out,api)
            report=json.loads(out.read_text())
            self.assertEqual(report["sourceCommit"],self.commit)
            self.assertEqual(len(report["artifacts"]),11)
            self.assertEqual(len(calls),len(WORKFLOWS)*6)
            self.assertTrue(report["ciArtifactIntegrityVerified"])
            self.assertTrue(all(a["members"] for a in report["artifacts"]))
            self.assertFalse(report["publicFundLifecycleVerified"])
            self.assertFalse(report["independentAudit"])
            self.assertFalse(report["productionApproved"])
            self.assertEqual(out.stat().st_mode&0o777,0o600)
            previous=out.read_bytes()
            with self.assertRaises(FileExistsError):self.invoke(directory,out,api)
            self.assertEqual(out.read_bytes(),previous)

    def test_self_consistent_artifact_substitution_rejected(self):
        def json_change(members,artifact,name,key,value):
            row=json.loads(members[artifact][name]);row[key]=value
            members[artifact][name]=canonical(row)
        def source_change(members):
            name="FundKit-"+VERSION+".zip"
            with Archive(members[self.release_name][name]) as source:
                files={n:source.read(n) for n in source.entries}
            files["FundKit-"+VERSION+"/README.md"]+=b"Tampered source.\n"
            members[self.release_name][name]=archive(list(files.items()))
        cases=[
            ("source-commit",lambda m:json_change(m,self.release_name,"provenance.json","sourceCommit","0"*40)),
            ("source-tree",lambda m:json_change(m,self.release_name,"provenance.json","sourceTree","0"*40)),
            ("run",lambda m:json_change(m,self.release_name,"provenance.json","ciRunId","999")),
            ("sbom",lambda m:json_change(m,self.release_name,"sbom.cdx.json","components",[{"name":"substituted dependency"}])),
            ("source-payload",source_change),
            ("fork-source",lambda m:json_change(m,"fork-cancun","matrix-cancun.json","sourceSha256",{})),
            ("mutation-coverage",lambda m:json_change(m,"fork-cancun","mutation/summary.json","killed",0)),
            ("mutation-survived",lambda m:m["fork-cancun"].__setitem__("mutation/reserve-exclusion.log",b"[PASS] test_economicPendingCashCannotFundRedemption()\n")),
            ("mutation-source",lambda m:json_change(m,"fork-cancun","mutation/summary.json","sourceCommit","0"*40)),
            ("governance-missing",lambda m:m["fork-cancun"].pop("governance-mutation/summary.json")),
            ("governance-unrelated",lambda m:m["fork-cancun"].__setitem__("governance-mutation/active-signature-veto.log",m["fork-cancun"]["governance-mutation/active-signature-veto.log"].replace(b"next call did not revert as expected",b"panic: overflow"))),
            ("local-source",lambda m:json_change(m,"resilient-local-evidence","institutional/dossier.json","sourceCommit","0"*40)),
            ("local-run",lambda m:json_change(m,"resilient-local-evidence","institutional/dossier.json","ciRun","999")),
            ("stateful-reverts",lambda m:m["fork-cancun"].__setitem__("cancun/protocol-stateful.log",protocol_log().replace(b"reverts: 0",b"reverts: 1"))),
            ("stateful-missing",lambda m:m["fork-osaka"].pop("osaka/protocol-stateful.log")),
            ("cross-module-missing",lambda m:m["fork-osaka"].pop("osaka/cross-module-faults.log")),
            ("cross-module-fuzz",lambda m:m["fork-cancun"].__setitem__("cancun/cross-module-faults.log",cross_log().replace(b"runs: 2048",b"runs: 1"))),
            ("formal-source",lambda m:json_change(m,"formal-smt-evidence","proof-results.json","source_sha256",{})),
            ("slither-source",lambda m:json_change(m,"security-analysis","static-source-provenance.json","source_sha256",{})),
            ("missing-lemma",lambda m:json_change(m,"symbolic-evidence","summary.json","requiresSeparateMathObligations",[])),
            ("empty-counterexample",lambda m:m["symbolic-evidence"].__setitem__("MathSymbolicNegativeControl.log",b"Counterexample:\n[FAIL] check_falseClaim()\n")),
            ("failed-symbolic",lambda m:m["symbolic-evidence"].__setitem__("MathSymbolicTest.log",m["symbolic-evidence"]["MathSymbolicTest.log"]+b"[TIMEOUT] check_feeQuarter()\n")),
        ]
        for label,mutate in cases:
            with self.subTest(label=label),tempfile.TemporaryDirectory() as td:
                directory=Path(td);api=self.collection(directory,mutate);out=directory/"packet.json"
                with self.assertRaises(ValueError):self.invoke(directory,out,api)
                self.assertFalse(out.exists())

    def test_changed_live_ci_and_corrupt_original_zip_fail_closed(self):
        with tempfile.TemporaryDirectory() as td:
            directory=Path(td);api=self.collection(directory);out=directory/"packet.json"
            first=next(directory.glob("*.zip"));original=first.read_bytes();first.write_bytes(original+b"corrupt")
            with self.assertRaisesRegex(ValueError,"Artifact size mismatch"):self.invoke(directory,out,api)
            self.assertFalse(out.exists());first.write_bytes(original)
            def mutate(data):
                row=data["runs/1/artifacts"]["artifacts"][0]
                row["digest"]="sha256:"+"0"*64
            with self.assertRaisesRegex(ValueError,"Source or CI changed"):self.invoke(directory,out,api,mutate)
            self.assertFalse(out.exists())

    def test_source_change_during_review_rejects_output(self):
        with tempfile.TemporaryDirectory() as td:
            directory=Path(td);api=self.collection(directory);out=directory/"packet.json"
            path=self.root/"README.md";original=path.read_bytes()
            try:
                with self.assertRaisesRegex(ValueError,"Manifest content mismatch"):
                    self.invoke(directory,out,api,lambda _:path.write_bytes(original+b"Changed during review.\n"))
                self.assertFalse(out.exists())
            finally:path.write_bytes(original)

if __name__=="__main__":unittest.main()
