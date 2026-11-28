import copy
import io
import json
import os
import tempfile
import unittest
from email.message import Message
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError

import collect_candidate as collector
from release_bundle import sha

COMMIT = "a" * 40
STORAGE = "https://productionresultssa1.blob.core.windows.net/artifacts/test.zip?sig=private"


class Response(io.BytesIO):
    status = 200


def redirect(url, location, status=302):
    headers = Message()
    headers["Location"] = location
    return HTTPError(url, status, "redirect", headers, None)


class Opener:
    def __init__(self, payload, locations=None):
        self.payload = payload
        self.locations = list(locations or [STORAGE])
        self.requests = []

    def open(self, request, timeout):
        self.requests.append(request)
        if self.locations:
            raise redirect(request.full_url, self.locations.pop(0))
        return Response(self.payload)


def workflows():
    result = []
    ident = 1
    for workflow, count in [("verify.yml", 5), ("resilience.yml", 1), ("release-candidate.yml", 3), ("sepolia-readonly.yml", 2)]:
        artifacts = []
        for _ in range(count):
            artifacts.append({"id": ident, "name": "artifact-" + str(ident), "digest": "sha256:" + sha(b"zip"), "bytes": 3})
            ident += 1
        result.append({"workflow": workflow, "runId": ident + 100, "passed": True, "artifacts": artifacts})
    return result


class CollectorTests(unittest.TestCase):
    def test_redirect_never_forwards_token_and_preserves_zip(self):
        opener = Opener(b"zip", [STORAGE, STORAGE + "2"])
        meta = workflows()[0]["artifacts"][0]
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {"GH_TOKEN": "sentinel-secret"}):
            path = Path(td) / "1.zip"
            collector.download(meta, path, opener)
            self.assertEqual(path.read_bytes(), b"zip")
            self.assertEqual(opener.requests[0].get_header("Authorization"), "Bearer sentinel-secret")
            self.assertTrue(all(r.get_header("Authorization") is None for r in opener.requests[1:]))
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_untrusted_or_ambiguous_storage_redirect_rejected(self):
        urls = ["http://productionresultssa1.blob.core.windows.net/x", "https://evil.example/x",
                "https://productionresultssa1.blob.core.windows.net.evil.example/x", "https://localhost/x",
                "https://user:secret@productionresultssa1.blob.core.windows.net/x", STORAGE + "#x",
                "https://productionresultssa1.blob.core.windows.net:444/x", "\n" + STORAGE,
                "https://productionresultssa1.blob.core.windows.net:secret/x"]
        for url in urls:
            with self.subTest(url=url), self.assertRaises(ValueError):
                collector.storage_url(url)

    def test_mismatched_truncated_and_excess_bytes_leave_no_archive(self):
        for payload in (b"bad", b"zi", b"zips"):
            with self.subTest(payload=payload), tempfile.TemporaryDirectory() as td:
                path = Path(td) / "1.zip"
                with self.assertRaises(ValueError):
                    collector.download(workflows()[0]["artifacts"][0], path, Opener(payload))
                self.assertFalse(path.exists())

    def test_existing_archive_is_never_overwritten_or_removed(self):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "1.zip"
            path.write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                collector.download(workflows()[0]["artifacts"][0], path, Opener(b"zip"))
            self.assertEqual(path.read_bytes(), b"existing")

    def test_pending_gate_waits_but_failed_gate_does_not(self):
        pending = [{"workflow": "verify.yml", "passed": False, "reason": "Latest exact-commit run is not completed"}]
        responses = iter([pending, workflows()])
        sleeps = []
        self.assertEqual(collector.await_gate(COMMIT, 60, lambda _: next(responses), lambda: 0, sleeps.append), workflows())
        self.assertEqual(sleeps, [60])
        failed = [{**pending[0], "reason": "Latest exact-commit run is not successful"}]
        with self.assertRaises(ValueError):
            collector.await_gate(COMMIT, 60, lambda _: failed, lambda: 0, sleeps.append)
        self.assertEqual(sleeps, [60])
        with self.assertRaises(ValueError):
            collector.await_gate(COMMIT, 0, lambda _: pending)

    def exercise_collection(self, destination, gate=None, mutate_report=None, failed_download=False):
        data = workflows()

        def download(meta, path):
            path.write_bytes(b"zip")
            if failed_download:
                raise ValueError("download rejected")

        def verify(raw, path):
            self.assertEqual(len(list(raw.glob("*.zip"))), 11)
            report = {"sourceCommit": COMMIT, "ciArtifactIntegrityVerified": True, "artifactContentsChecked": True,
                      "publicFundLifecycleVerified": False, "independentAudit": False, "productionApproved": False,
                      "artifacts": [{**a, "runId": w["runId"], "workflow": w["workflow"]} for w in data for a in w["artifacts"]]}
            if mutate_report:
                mutate_report(report)
            path.write_text(json.dumps(report))

        with patch.object(collector.subprocess, "run"), patch.object(collector, "git", return_value=COMMIT):
            collector.collect(destination, fetch_gate=gate or (lambda _: copy.deepcopy(data)), downloader=download, verifier=verify)

    def test_complete_collection_contains_originals_and_completion_report(self):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "packet"
            self.exercise_collection(path)
            self.assertEqual(len(list((path / "raw").glob("*.zip"))), 11)
            self.assertTrue((path / "audit-packet.json").is_file())
            with self.assertRaises(ValueError):
                self.exercise_collection(path)

    def test_failed_download_or_false_scope_never_publishes(self):
        for kwargs in ({"failed_download": True}, {"mutate_report": lambda r: r.update(productionApproved=True)},
                       {"mutate_report": lambda r: r.update(sourceCommit="b" * 40)},
                       {"mutate_report": lambda r: r["artifacts"][0].update(runId=999)}):
            with self.subTest(kwargs=kwargs), tempfile.TemporaryDirectory() as td:
                path = Path(td) / "packet"
                with self.assertRaises(ValueError):
                    self.exercise_collection(path, **kwargs)
                self.assertFalse(path.exists())
                self.assertEqual(list(Path(td).iterdir()), [])

    def test_changed_run_after_verification_never_publishes(self):
        data = workflows()
        changed = copy.deepcopy(data)
        changed[0]["runId"] += 1
        responses = iter([data, changed])
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "packet"
            with self.assertRaises(ValueError):
                self.exercise_collection(path, gate=lambda _: next(responses))
            self.assertFalse(path.exists())
            self.assertEqual(list(Path(td).iterdir()), [])


if __name__ == "__main__":
    unittest.main()
