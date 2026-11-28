#!/usr/bin/env python3
"""Check the delivered files against RELEASE_MANIFEST.json after extraction."""
import hashlib
import json
from pathlib import Path, PurePosixPath


def main():
    root = Path(__file__).resolve().parents[1]
    manifest = json.loads((root / "RELEASE_MANIFEST.json").read_text())
    files = manifest["files"]
    seen = set()
    failures = []
    for entry in files:
        relative = PurePosixPath(entry["path"])
        if relative.is_absolute() or ".." in relative.parts or str(relative) in seen:
            raise SystemExit("Invalid or duplicate manifest path")
        seen.add(str(relative))
        path = root / relative
        if path.is_symlink() or not path.is_file():
            failures.append(f"Missing or non-regular file: {relative}")
            continue
        data = path.read_bytes()
        if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
            failures.append(f"Content changed: {relative}")
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"PASS: {len(files)} delivered files match the SHA-256 release manifest.")
    print("The manifest checks file integrity, not publisher identity or program security.")


if __name__ == "__main__":
    main()
