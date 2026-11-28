import io, tempfile, unittest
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
if __name__=="__main__":unittest.main()
