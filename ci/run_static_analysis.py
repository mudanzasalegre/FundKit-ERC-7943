#!/usr/bin/env python3
"""Analyze an exact production-source copy, excluding Foundry-generated test helpers.

Foundry 1.10 can emit virtual foundry-pp/DeployHelper sources while compiling tests.
Crytic-compile expects physical files for those helpers. Isolating production sources
avoids that tool incompatibility and preserves the SDK's current build artifacts.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    report = root / "reports" / "slither.json"
    log = root / "reports" / "slither.log"
    analyzer = os.environ.get("SLITHER_BIN", "slither")
    if "/" in analyzer or "\\" in analyzer:
        analyzer = str(Path(analyzer).resolve())
    with tempfile.TemporaryDirectory(prefix="fundkit-static-") as temporary:
        isolated = Path(temporary)
        shutil.copytree(root / "src", isolated / "src")
        for name in ["foundry.toml", "slither.config.json"]:
            shutil.copy2(root / name, isolated / name)
        source_hashes = {
            str(path.relative_to(root)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted((root / "src").rglob("*.sol"))
        }
        for relative, digest in source_hashes.items():
            if hashlib.sha256((isolated / relative).read_bytes()).hexdigest() != digest:
                raise SystemExit("Isolated analysis source mismatch")
        report.unlink(missing_ok=True)
        with log.open("w") as output:
            result = subprocess.run([analyzer, ".", "--json", str(report)], cwd=isolated,
                                    stdout=output, stderr=subprocess.STDOUT, check=False)
        if result.returncode != 0 or not report.exists():
            raise SystemExit(f"Static analysis failed ({result.returncode}); inspect reports/slither.log")
        data = json.loads(report.read_text())
        if data.get("success") is not True or data.get("error"):
            raise SystemExit("Static analyzer did not produce a successful complete report")
        (root / "reports" / "static-source-provenance.json").write_text(json.dumps({
            "productionOnly": True, "sameCompilerConfiguration": True,
            "source_sha256": source_hashes,
            "reason": "Avoid virtual test-helper incompatibility; copies are byte-identical, not modified contracts."
        }, indent=2) + "\n")
        print(f"Analyzed {len(source_hashes)} exact production sources; {len(data['results']['detectors'])} tool alerts.")


if __name__ == "__main__":
    main()
