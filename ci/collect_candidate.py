#!/usr/bin/env python3
"""Collect original CI archives and publish a verified packet, with read-only access.

GitHub authentication is sent only to the fixed API origin. Storage redirects are
followed explicitly without credentials. A failed collection leaves no packet.
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from audit_packet import MAX_ARCHIVE, verified_raw
from candidate_gate import REPO, evaluate, git, positive_id, require
from release_bundle import ROOT

PENDING = {"No exact-head push or workflow_dispatch runs", "Latest exact-commit run is not completed"}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def storage_url(url):
    require(isinstance(url, str) and 0 < len(url) <= 16384 and not any(ord(c) < 33 for c in url), "Invalid artifact storage URL")
    try:
        u = urlsplit(url)
        host, port = u.hostname or "", u.port
    except ValueError:
        raise ValueError("Malformed artifact storage URL") from None
    require(u.scheme == "https" and not u.username and not u.password and port in (None, 443) and not u.fragment,
            "Unsafe artifact storage URL")
    # GitHub's documented artifact storage endpoints. Changes require review.
    require(host.endswith(".blob.core.windows.net") or host.endswith(".actions.githubusercontent.com"),
            "Unexpected artifact storage host")
    return url


def download(meta, destination, opener=None):
    ident = positive_id(meta["id"])
    require(type(meta["bytes"]) is int and 0 < meta["bytes"] <= MAX_ARCHIVE, "Invalid artifact size")
    opener = opener or build_opener(NoRedirect())
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
               "User-Agent": "FundKit-candidate-collector"}
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = "Bearer " + token
    req = Request(f"https://api.github.com/repos/{REPO}/actions/artifacts/{ident}/zip", headers=headers)
    try:
        with opener.open(req, timeout=30):
            raise ValueError("GitHub did not return an artifact redirect")
    except HTTPError as exc:
        try:
            require(exc.code == 302, "GitHub artifact download request failed")
            location = storage_url(exc.headers.get("Location"))
        finally:
            exc.close()

    # No Authorization, cookies or API-specific headers reach blob storage.
    for attempt in range(4):
        try:
            response = opener.open(Request(location, headers={"User-Agent": "FundKit-candidate-collector"}), timeout=30)
            break
        except HTTPError as exc:
            try:
                require(attempt < 3 and exc.code in (301, 302, 303, 307, 308), "Artifact storage request failed")
                location = storage_url(exc.headers.get("Location"))
            finally:
                exc.close()
    else:
        raise ValueError("Too many artifact redirects")
    created = False
    try:
        with response:
            require(response.status == 200, "Artifact storage did not return ZIP bytes")
            fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            created = True
            count = 0
            digest = hashlib.sha256()
            with os.fdopen(fd, "wb") as out:
                while True:
                    chunk = response.read(min(1024 * 1024, meta["bytes"] - count + 1))
                    if not chunk:
                        break
                    count += len(chunk)
                    require(count <= meta["bytes"], "Artifact download exceeds declared size")
                    digest.update(chunk)
                    out.write(chunk)
                out.flush()
                os.fsync(out.fileno())
            require(count == meta["bytes"] and "sha256:" + digest.hexdigest() == meta["digest"], "Artifact download digest or size mismatch")
        verified_raw(Path(destination), meta)
    except BaseException:
        if created:
            Path(destination).unlink(missing_ok=True)
        raise


def await_gate(commit, seconds, fetch_gate=evaluate, clock=time.monotonic, pause=time.sleep):
    require(type(seconds) is int and 0 <= seconds <= 3300, "Wait must be between 0 and 3300 seconds")
    deadline = clock() + seconds
    while True:
        rows = fetch_gate(commit)
        failed = [r for r in rows if not r["passed"]]
        if not failed:
            require(len(rows) == 4, "Incomplete workflow gate")
            return rows
        require(all(r.get("reason") in PENDING for r in failed), "Required CI gate failed; inspect exact-commit workflows")
        remaining = deadline - clock()
        require(remaining > 0, "Required CI gate still pending")
        print("Waiting for exact-commit CI: " + ", ".join(r["workflow"] for r in failed), flush=True)
        pause(min(60, remaining))


def collect(destination, seconds=0, fetch_gate=evaluate, downloader=download, verifier=None):
    destination = Path(destination).absolute()
    require(not destination.exists() and not destination.is_symlink(), "Output directory already exists")
    subprocess.run([sys.executable, str(ROOT / "ci/release_bundle.py"), "check"], cwd=ROOT, check=True)
    commit = git("rev-parse", "HEAD")
    workflows = await_gate(commit, seconds, fetch_gate=fetch_gate)
    artifacts = [(w, a) for w in workflows for a in w["artifacts"]]
    require(len(artifacts) == 11 and len({a["id"] for _, a in artifacts}) == 11, "Artifact count or identity mismatch")
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    stage = Path(tempfile.mkdtemp(prefix=".fundkit-collect-", dir=destination.parent))
    published = False
    try:
        raw = stage / "raw"
        raw.mkdir(mode=0o700)
        for _, meta in artifacts:
            downloader(meta, raw / (str(meta["id"]) + ".zip"))
        report = stage / "audit-packet.json"
        if verifier is None:
            subprocess.run([sys.executable, str(ROOT / "ci/audit_packet.py"), str(raw), str(report)], cwd=ROOT, check=True)
        else:
            verifier(raw, report)
        data = json.loads(report.read_bytes())
        expected = {(a["id"], a["name"], a["digest"], a["bytes"], w["runId"], w["workflow"]) for w, a in artifacts}
        actual = {(a["id"], a["name"], a["digest"], a["bytes"], a["runId"], a["workflow"]) for a in data["artifacts"]}
        require(data["sourceCommit"] == commit and actual == expected and len(data["artifacts"]) == 11,
                "Verified packet differs from collected run set")
        require(data["ciArtifactIntegrityVerified"] is True and data["artifactContentsChecked"] is True
                and data["publicFundLifecycleVerified"] is False and data["independentAudit"] is False
                and data["productionApproved"] is False, "Unexpected packet scope")
        require(fetch_gate(commit) == workflows and git("rev-parse", "HEAD") == commit, "Source or CI changed before publication")
        subprocess.run([sys.executable, str(ROOT / "ci/release_bundle.py"), "check"], cwd=ROOT, check=True)
        # mkdir is create-only, including races with another collector. Publish the
        # report last: its presence is the completion marker, never a partial result.
        destination.mkdir(mode=0o700)
        published = True
        os.rename(raw, destination / "raw")
        os.rename(report, destination / "audit-packet.json")
        print("Collected and verified 11 CI artifacts for " + commit)
    except BaseException:
        if published:
            shutil.rmtree(destination)
        raise
    finally:
        shutil.rmtree(stage)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", help="New output directory for raw ZIPs and audit-packet.json")
    parser.add_argument("--wait-seconds", type=int, default=0, help="Wait for pending CI only, at most 3300 seconds")
    args = parser.parse_args()
    collect(args.destination, args.wait_seconds)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as exc:
        # Never print signed storage URLs, authentication headers or HTTP bodies.
        raise SystemExit("Candidate collection rejected: " + type(exc).__name__ +
                         ((": " + str(exc)) if type(exc) is ValueError else ""))
