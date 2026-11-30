#!/usr/bin/env python3
"""Run the active migration and archive code against generated v4 fixtures."""

from hashlib import sha256
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
from tempfile import TemporaryDirectory


def read_rows(file: Path):
    with sqlite3.connect(file.as_uri() + "?mode=ro", uri=True) as connection:
        version = connection.execute("PRAGMA user_version").fetchone()[0]
        names = [
            row[0]
            for row in connection.execute(
                "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name"
            )
        ]
        data = {}
        for name in names:
            assert name.replace("_", "").isalnum()
            values = connection.execute(f'SELECT * FROM "{name}"').fetchall()
            data[name] = sorted(values, key=repr)
    return version, data


def main():
    here = Path(__file__).resolve().parent
    core = here.parents[2] / "modules/WorkoutLog/Sources"
    fixture = here / "Fixtures"
    source = json.loads((fixture / "manifest.json").read_bytes())
    assert source["generated_only"] and (source["old_schema"], source["old_archive"]) == (4, 3)
    assert set(source["files_sha256"]) == {"workouts-v4.sqlite", "archive-v3.json"}
    assert all(
        sha256((fixture / name).read_bytes()).hexdigest() == value
        for name, value in source["files_sha256"].items()
    )
    inputs = [
        core / f"{name}.swift"
        for name in (
            "WorkoutDomain",
            "WorkoutArchive",
            "WorkoutImport",
            "WorkoutStore",
            "WorkoutPayloadCapability",
            "WorkoutSetTypes",
            "WorkoutTargets",
            "SQLite",
            "ExistingSQLitePrimary",
            "HealthEvidence",
            "HealthEvidenceStore",
            "HealthEvidenceArchive",
            "TrainingPlanStore",
            "TrainingPlanArchive",
            "SampleHealthEvidence",
        )
    ] + [here / "LegacyV4Fixture.swift", here / "UpgradeChecks.swift"]
    original = {path.name: sha256(path.read_bytes()).hexdigest() for path in inputs}
    with TemporaryDirectory(prefix="pulse-frozen-upgrade-") as directory:
        folder = Path(directory)
        binary = folder / "verify-workout-upgrade"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(folder / "cache"),
                *map(str, inputs),
                "-o",
                str(binary),
            ],
            check=True,
            timeout=180,
        )

        def run(mode, *paths):
            return subprocess.check_output(
                [str(binary), mode, *map(str, paths)], text=True, timeout=90
            )

        original_db = fixture / "workouts-v4.sqlite"
        migrated_db = folder / "upgraded.sqlite"
        archive_v3 = fixture / "archive-v3.json"
        archive_v4 = folder / "archive-v4.json"
        shutil.copyfile(original_db, migrated_db)
        old_schema, old_rows = read_rows(migrated_db)
        assert old_schema == 4 and len(old_rows) > 0
        assert "MIGRATED_LEGACY_REPLAY" in run("migrate", migrated_db)
        assert read_rows(migrated_db) == (5, old_rows)

        legacy_restore = folder / "legacy-restored.sqlite"
        assert "RESTORED_ATOMIC_REPLAY" in run("restore-legacy", legacy_restore, archive_v3)
        assert read_rows(legacy_restore) == (5, old_rows)

        assert "SET_SAVE_CORRECT_RETRY_CONFLICT_EXPORT" in run("flow", migrated_db, archive_v4)
        assert "REOPEN_IDS_NILS_REPLAY" in run("reopen", migrated_db)
        new_rows = read_rows(migrated_db)
        recovered = folder / "recovered.sqlite"
        assert "RESTORED_ATOMIC_REPLAY" in run("restore-new", recovered, archive_v4)
        assert read_rows(recovered) == new_rows
    assert all(sha256(path.read_bytes()).hexdigest() == original[path.name] for path in inputs)
    print(
        json.dumps(
            {
                "status": "PASS",
                "synthetic_only": True,
                "checks": [
                    "v4-row-byte-preservation",
                    "legacy-receipt-replay",
                    "v3-archive-recovery",
                    "v5-set-correction-and-reopen",
                    "v4-archive-exact-round-trip",
                ],
                "fixture_sha256": source["files_sha256"],
                "source_sha256": original,
            }
        )
    )


if __name__ == "__main__":
    main()
