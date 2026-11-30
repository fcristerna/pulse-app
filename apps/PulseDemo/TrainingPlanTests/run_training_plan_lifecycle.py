#!/usr/bin/env python3
"""Exercise the current Pulse store against a frozen v3 store, in disposable native processes."""

from hashlib import sha256
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[2] / "modules" / "WorkoutLog" / "Sources"
FIXTURES = HERE / "Fixtures"
OLD_TABLES = {
    "sessions": "id",
    "revisions": "session_id,version",
    "command_receipts": "id",
    "evidence_feeds": "id",
    "evidence_pages": "sequence",
    "evidence_objects": "object_key",
    "evidence_tombstones": "object_key",
    "workout_evidence_links": "session_id",
}


def snapshot(connection):
    return {
        table: connection.execute(f"SELECT * FROM {table} ORDER BY {order}").fetchall()
        for table, order in OLD_TABLES.items()
    }


def verify(connection, version):
    assert connection.execute("PRAGMA user_version").fetchone() == (version,)
    assert connection.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
    assert not connection.execute("PRAGMA foreign_key_check").fetchall()


def main():
    receipt = json.loads((FIXTURES / "p3d-fixture-provenance.json").read_text())
    for name, digest in receipt["sha256"].items():
        assert sha256((FIXTURES / name).read_bytes()).hexdigest() == digest
    with TemporaryDirectory(prefix="pulse-planning-lifecycle-") as directory:
        root = Path(directory)
        migrated = root / "migrate.sqlite"
        with sqlite3.connect(migrated) as database:
            database.executescript((FIXTURES / "p3d-store-v3.sql").read_text())
            verify(database, 3)
            before = snapshot(database)
            assert {table: len(rows) for table, rows in before.items()} == receipt["counts"]

        executable = root / "training-plan-checks"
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
                str(root / "cache"),
                "-o",
                executable,
                *sorted(SOURCE.glob("*.swift")),
                HERE.parent / "Sources" / "TrainingPlanningContext.swift",
                HERE / "TrainingPlanLifecycleChecks.swift",
                "-lsqlite3",
            ],
            cwd=root,
            check=True,
        )
        subprocess.run(
            [executable, "suite", root, FIXTURES / "p3d-format2.pulsearchive"], cwd=root, check=True
        )
        with sqlite3.connect(migrated) as database:
            verify(database, 5)
            assert snapshot(database) == before, "Migration changed legacy row values"
        with sqlite3.connect(root / "restored-v3.sqlite") as database:
            verify(database, 5)
            assert snapshot(database) == before, "Format 2 restore changed legacy row values"
        print(
            json.dumps(
                {
                    "status": "PASS",
                    "schema": 5,
                    "original_tables_verified": len(before),
                    "format2_restore_exact": True,
                    "fixture_counts": receipt["counts"],
                }
            ),
            flush=True,
        )


if __name__ == "__main__":
    main()
