#!/usr/bin/env python3
"""Compile and run Pulse's Mac-only synthetic health evidence checks."""

import argparse
import hashlib
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
SOURCES = HERE.parents[2] / "modules" / "WorkoutLog" / "Sources"
FIXTURES = {
    "p3c-store-v2.sql": "195b2c5539d209b11ac1e38fea8f551c14519c782eacd643d167f83d1c4cf76f",
    "p3c-format1.pulsearchive": "495fef57bec122d1cd594d7967ebb04e5781a18f1cb7c0974c31a14972fd9b92",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true", help="Also measure bounded scaling")
    options = parser.parse_args()
    fixtures = HERE / "Fixtures"
    for name, expected in FIXTURES.items():
        if hashlib.sha256((fixtures / name).read_bytes()).hexdigest() != expected:
            raise RuntimeError(f"Pinned synthetic fixture checksum changed: {name}")

    with TemporaryDirectory(prefix="pulse-health-evidence-") as temp:
        root = Path(temp)
        previous = root / "legacy.sqlite"
        with sqlite3.connect(previous) as db:
            db.executescript((fixtures / "p3c-store-v2.sql").read_text())
            assert db.execute("PRAGMA user_version").fetchone() == (2,)
            assert db.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
            assert not db.execute("PRAGMA foreign_key_check").fetchall()

        executable = root / "health-evidence-checks"
        subprocess.run(
            [
                "swiftc",
                "-O",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-parse-as-library",
                "-module-cache-path",
                str(root / "module-cache"),
                "-D",
                "P3D_EVIDENCE_CHECKS",
                "-o",
                str(executable),
                *map(str, sorted(SOURCES.glob("*.swift"))),
                *map(str, sorted(HERE.glob("*.swift"))),
                str(HERE.parent / "ImportTests" / "WorkoutArchiveMaintenanceChecks.swift"),
                "-lsqlite3",
            ],
            cwd=root,
            check=True,
        )
        cmd = [executable, root, fixtures / "p3c-format1.pulsearchive"]
        if options.benchmark:
            cmd.append("--benchmark")
        subprocess.run(cmd, cwd=root, check=True)


if __name__ == "__main__":
    main()
