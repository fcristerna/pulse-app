#!/usr/bin/env python3
"""Compile/run only disposable Mac filesystem-boundary checks; stdlib, no owner store.

Usage: python3 -I -B -S apps/PulseDemo/PrivatePilotTests/run_pilot_file_boundary.py
"""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
STAGE = HERE.parents[2]
SOURCES = [
    STAGE / "modules/WorkoutLog/Sources/WorkoutDomain.swift",
    STAGE / "modules/WorkoutLog/Sources/WorkoutSetTypes.swift",
    STAGE / "modules/WorkoutLog/Sources/PilotVaultFiles.swift",
    HERE / "PilotFileBoundaryChecks.swift",
]


def fingerprints():
    return {str(p.relative_to(STAGE)): hashlib.sha256(p.read_bytes()).hexdigest() for p in SOURCES}


def main():
    before = fingerprints()
    with TemporaryDirectory(prefix="pulse-pilot-file-acceptance-") as temporary:
        scratch = Path(temporary)
        executable = scratch / "PilotFileBoundaryChecks"
        environment = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": str(scratch) + "/",
            "LANG": "en_US.UTF-8",
        }
        compiled = subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-parse-as-library",
                "-O",
                "-module-cache-path",
                str(scratch / "module-cache"),
                *map(str, SOURCES),
                "-o",
                str(executable),
            ],
            env=environment,
            capture_output=True,
            text=True,
            timeout=60,
        )
        if compiled.returncode:
            sys.stderr.write(compiled.stderr)
            return compiled.returncode
        completed = subprocess.run(
            [str(executable)], env=environment, capture_output=True, text=True, timeout=45
        )
        if completed.returncode:
            sys.stderr.write(completed.stderr)
            return completed.returncode
        result = json.loads(completed.stdout)
        if before != fingerprints():
            raise AssertionError("Reviewed synthetic test sources changed during execution")
        result["source_sha256"] = before
        result["source_read_only"] = True
        print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
