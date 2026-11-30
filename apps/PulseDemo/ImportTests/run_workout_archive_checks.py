#!/usr/bin/env python3
"""Reproducible Mac-native checks using only generated TemporaryDirectory data."""

import hashlib
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = ROOT / "modules" / "WorkoutLog" / "Sources"
NAMES = sorted(source.name for source in SOURCES.glob("*.swift"))


def main():
    before = {name: hashlib.sha256((SOURCES / name).read_bytes()).hexdigest() for name in NAMES}
    with TemporaryDirectory(prefix="pulse-synthetic-archive-checks-") as temp:
        scratch = Path(temp)
        executable = scratch / "workout-archive-checks"
        args = [
            "swiftc",
            "-swift-version",
            "6",
            "-strict-concurrency=complete",
            "-warnings-as-errors",
            "-parse-as-library",
            "-module-cache-path",
            str(scratch / "module-cache"),
            "-o",
            str(executable),
        ]
        args += [str(SOURCES / name) for name in NAMES]
        args += [str(HERE / "WorkoutArchiveMaintenanceChecks.swift"), "-lsqlite3"]
        build = subprocess.run(args, text=True, capture_output=True, cwd=scratch)
        print(build.stdout, end="")
        print(build.stderr, end="")
        if build.returncode:
            raise SystemExit(build.returncode)
        result = subprocess.run(
            [str(executable), str(scratch)], text=True, capture_output=True, cwd=scratch
        )
        print(result.stdout, end="")
        print(result.stderr, end="")
        if result.returncode:
            raise SystemExit(result.returncode)
    after = {name: hashlib.sha256((SOURCES / name).read_bytes()).hexdigest() for name in NAMES}
    if before != after:
        raise RuntimeError("Source files changed during archive checks")
    report = json.loads(result.stdout.splitlines()[-1])
    print(
        json.dumps(
            {
                "status": "PASS",
                "generated_data": "temporary-only",
                "schema_version": report["schema_version"],
                "source_sha256": after,
            }
        ),
        flush=True,
    )


if __name__ == "__main__":
    main()
