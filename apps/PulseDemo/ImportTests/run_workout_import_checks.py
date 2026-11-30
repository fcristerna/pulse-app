#!/usr/bin/env python3
"""Compile and run native synthetic adapter checks. No simulator, device or HealthKit access."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = ROOT / "modules" / "WorkoutLog" / "Sources"


def main():
    with TemporaryDirectory(prefix="pulse-workout-import-") as folder:
        scratch = Path(folder)
        binary = scratch / "workout-import-checks"
        args = [
            "swiftc",
            "-swift-version",
            "6",
            "-strict-concurrency=complete",
            "-warnings-as-errors",
            "-parse-as-library",
            "-module-cache-path",
            scratch / "module-cache",
            "-o",
            binary,
        ]
        args += sorted(SOURCES.glob("*.swift"))
        args += [HERE / "WorkoutImportChecks.swift", "-lsqlite3"]
        subprocess.run([str(arg) for arg in args], cwd=scratch, check=True)
        subprocess.run([str(binary), str(scratch)], cwd=scratch, check=True)


if __name__ == "__main__":
    main()
