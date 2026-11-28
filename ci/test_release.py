import json,tempfile,unittest,sys,hashlib
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from release_bundle import checked_files,bundle,safe_path,VERSION,sha,lock_inventory
from check_slither import validate,semantic,source_hashes,config_hashes,CONFIG

class ReleaseTests(unittest.TestCase):
    def test_reproducible_bundle_and_corruption(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td); (root/"README.md").write_bytes(b"fundkit\n")
            m={"release":VERSION,"status":"candidate-not-production-approved","files":[{"path":"README.md","bytes":8,"sha256":sha(b"fundkit\n")}]}
            (root/"RELEASE_MANIFEST.json").write_text(json.dumps(m))
            files=checked_files(root,["README.md","RELEASE_MANIFEST.json"])
            bundle(files,root/"a.zip");bundle(files,root/"b.zip")
            self.assertEqual((root/"a.zip").read_bytes(),(root/"b.zip").read_bytes())
            with self.assertRaises(ValueError):checked_files(root,["README.md","RELEASE_MANIFEST.json","extra"])
            (root/"README.md").write_text("altered")
            with self.assertRaises(ValueError):checked_files(root)
    def test_sensitive_and_unsafe_paths(self):
        for p in ["../secret","/etc/passwd","x\\bad","a/../b",".env","keys/test.pem","node_modules/a","deployments/foo","x/.git/config"]:
            with self.subTest(p=p),self.assertRaises(ValueError):safe_path(p)
    def test_npm_lock_requires_integrity_and_no_install_hooks(self):
        import base64
        with tempfile.TemporaryDirectory() as td:
            root=Path(td)
            (root/"package.json").write_text(json.dumps({"version":VERSION,"dependencies":{"foo":"1.2.3"}}))
            entry={"version":"1.2.3","resolved":"https://registry.npmjs.org/foo/-/foo-1.2.3.tgz","integrity":"sha512-"+base64.b64encode(b"\0"*64).decode()}
            lock={"version":VERSION,"lockfileVersion":3,"packages":{"":{"version":VERSION,"dependencies":{"foo":"1.2.3"}},"node_modules/foo":entry}}
            p=root/"package-lock.json";p.write_text(json.dumps(lock));self.assertEqual(len(lock_inventory(root)),1)
            for patch in [{"integrity":"sha1-bad"},{"hasInstallScript":True},{"resolved":"https://other.example/foo"}]:
                lock["packages"]["node_modules/foo"]={**entry,**patch};p.write_text(json.dumps(lock))
                with self.assertRaises(ValueError):lock_inventory(root)
    def test_static_gate_rejects_stale_mutated_or_missing_evidence(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td);(root/"src").mkdir();(root/"src/A.sol").write_text("source")
            for path in CONFIG:
                p=root/path;p.parent.mkdir(parents=True,exist_ok=True);p.write_text("config")
            item={"id":"a","check":"assembly","impact":"Informational","confidence":"High","description":"example (src/A.sol#1)","elements":[{"source_mapping":{"filename_relative":"src/A.sol"}}]}
            review={"schemaVersion":2,"tool":"slither-analyzer==0.11.6","reviewed_source_sha256":source_hashes(root),"reviewed_config_sha256":config_hashes(root),"findings":[{"id":"a","prior_id":"a","check":"assembly","impact":"Informational","confidence":"High","semantic_sha256":semantic(item),"files":["src/A.sol"],"classification":"intentional_behavior","rationale":"x"*40,"incremental_rationale":"y"*40,"evidence":["src/A.sol"]}]}
            cur,tri,prov=[root/p for p in ("current.json","triage.json","provenance.json")]
            cur.write_text(json.dumps({"success":True,"results":{"detectors":[item]}}));tri.write_text(json.dumps(review))
            meta={"productionOnly":True,"sameCompilerConfiguration":True,"source_sha256":source_hashes(root),"config_sha256":config_hashes(root),"report_sha256":sha(cur.read_bytes()),"slither_version":"0.11.6"}
            prov.write_text(json.dumps(meta))
            self.assertEqual(validate(root,cur,tri,prov)["findings"],1)
            item["description"]="changed behavior";cur.write_text(json.dumps({"success":True,"results":{"detectors":[item]}}))
            with self.assertRaises(ValueError):validate(root,cur,tri,prov)
            meta["report_sha256"]=sha(cur.read_bytes());prov.write_text(json.dumps(meta))
            with self.assertRaises(ValueError):validate(root,cur,tri,prov)
            (root/"src/A.sol").write_text("mutated")
            with self.assertRaises(ValueError):validate(root,cur,tri,prov)

if __name__=="__main__":unittest.main()
