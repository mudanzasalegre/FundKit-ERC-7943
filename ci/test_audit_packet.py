import io, json, tempfile, unittest
from pathlib import Path
from zipfile import ZipFile, ZipInfo
from audit_packet import Archive, verified_raw, json_data, verify_formal
from release_bundle import sha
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
            with self.assertRaises(ValueError):verify_formal(a,{"solidity":{}})
    def test_file_directory_collision(self):
        with self.assertRaises(ValueError):Archive(archive([("A",b"x"),("a/child",b"y")]))
    def test_exact_smt_queries(self):
        ids=["FIN-01-fee-bounded"]+[f"NEG-{i:02d}-control" for i in range(3)]+[f"ACC-{i:02d}-model" for i in range(30)]
        obligations={i:{"id":i,"scope":"math","expected":"sat" if i.startswith("NEG") else "unsat","smt":"(check-sat)\n"} for i in ids}
        rows=[{"id":i,"scope":o["scope"],"expected":o["expected"],"passed":True,"result":["sat",o["expected"]],"query_sha256":sha(o["smt"].encode())} for i,o in obligations.items()]
        report={"source_sha256":{},"passed":34,"failed":0,"obligations":rows}
        members=[("proof-results.json",json.dumps(report))]+[("smt/"+i+".smt2",o["smt"]+"(exit)\n") for i,o in obligations.items()]
        with Archive(archive(members)) as a:verify_formal(a,{"solidity":{},"obligations":obligations})
        # Even a self-consistent changed query and report digest must not pass.
        rows[0]["query_sha256"]=sha(b"(assert false)\n")
        members[0]=("proof-results.json",json.dumps(report))
        members[1]=("smt/"+ids[0]+".smt2","(assert false)\n(exit)\n")
        with Archive(archive(members)) as a:
            with self.assertRaises(ValueError):verify_formal(a,{"solidity":{},"obligations":obligations})
if __name__=="__main__":unittest.main()
