#!/usr/bin/env python3
"""Portable synthetic compatibility checks; all build/database outputs are temporary.

Default: reconstruct the pinned SQL dump written by the actual original Swift v1
compiler. Optional --legacy-source-dir recompiles those original sources, creates
a second authentic v1 database, repeats checks, and runs the old reader against the upgraded fixture.
This runner never reconstructs old hashes using the new implementation.
"""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT_TEST = HERE / "WorkoutCatalogStorageChecks.swift"
NEW_SOURCES = ROOT / "modules" / "WorkoutLog" / "Sources"
FIXTURE = HERE / "Fixtures" / "workout-log-v1.sql"
SOURCE_NAMES = ["WorkoutDomain.swift", "SQLite.swift", "WorkoutStore.swift"]
LEGACY_SHA256 = {
    "WorkoutDomain.swift": "24e6e56c8fb021ce7f92d9bcef859ea048ce3a9f96eab17a03dfddc4b2184af3",
    "WorkoutStore.swift": "bcc25bea6e45091df1d97203b87eac16c817ef7af147476316237daafbf31b85",
    "SQLite.swift": "e8bac554da8af07a50f92b7c8b263e88bc83089faf72c2f4fcbd3ca6bb46b884",
}
# Filled once after native old-source generation; changes require an explicit fixture revision.
FIXTURE_SHA256 = "6d4e46499968a92752b5ca7081f25430ab3092ba854fc08591ef8f5fd93b46dc"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(args, cwd):
    result = subprocess.run([str(a) for a in args], text=True, capture_output=True, cwd=cwd)
    if result.stdout:
        print(result.stdout, end="", flush=True)
    if result.stderr:
        print(result.stderr, end="", flush=True)
    if result.returncode:
        raise RuntimeError(f"Command failed with exit {result.returncode}: {Path(args[0]).name}")


def compile_swift(source_dir, output, scratch, legacy=False):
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
        output,
    ]
    if legacy:
        args += ["-D", "LEGACY_FIXTURE_WRITER"]
    sources = (
        [source_dir / name for name in SOURCE_NAMES]
        if legacy
        else sorted(source_dir.glob("*.swift"))
    )
    args += sources
    execute(args + [SWIFT_TEST, "-lsqlite3"], scratch)


def verify_legacy(source_dir):
    actual = {name: digest(source_dir / name) for name in SOURCE_NAMES}
    if actual != LEGACY_SHA256:
        raise RuntimeError("Original v1 source hashes differ from the pinned provenance")


def source_payloads(connection):
    return {
        "payloads": connection.execute(
            "SELECT session_id,version,payload FROM revisions ORDER BY session_id,version"
        ).fetchall(),
        "hashes": connection.execute(
            "SELECT id,command_hash FROM command_receipts ORDER BY id"
        ).fetchall(),
        "observations": connection.execute(
            "SELECT id,observation FROM sessions ORDER BY id"
        ).fetchall(),
    }


def generate_fixture(old_writer, source_dir, scratch):
    if FIXTURE.exists():
        raise RuntimeError(
            "Refusing to overwrite a pinned fixture; create an explicit fixture revision"
        )
    db = scratch / "native-v1.sqlite"
    execute([old_writer, "create", db], scratch)
    toolchain = subprocess.check_output(["swiftc", "--version"], text=True).splitlines()[0]
    with sqlite3.connect(db) as connection:
        if connection.execute("PRAGMA user_version").fetchone()[0] != 1:
            raise RuntimeError("Authentic writer did not create version 1")
        before = source_payloads(connection)
        # Old source uses wall-clock receipt metadata. Normalize only that metadata
        # for a reproducible synthetic dump, never payload or fingerprint BLOBs.
        stamp = int(datetime(2035, 2, 6, tzinfo=timezone.utc).timestamp())
        connection.execute("UPDATE revisions SET recorded_at=?", (stamp,))
        connection.execute("UPDATE command_receipts SET recorded_at=?", (stamp,))
        connection.execute(
            "UPDATE sessions SET observed_at=? WHERE observed_at IS NOT NULL", (stamp,)
        )
        if source_payloads(connection) != before:
            raise RuntimeError(
                "Metadata normalization changed payload/fingerprint/observation evidence"
            )
        connection.commit()
        dump = "\n".join(connection.iterdump())
        if connection.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise RuntimeError("Original synthetic database failed integrity check")
        if connection.execute("PRAGMA foreign_key_check").fetchall():
            raise RuntimeError("Original synthetic database failed foreign key check")
    header = [
        "-- Synthetic workout-log v1 fixture, revision 1.",
        "-- Generated by compiling the original v1 module, not by the new reader.",
        "-- Toolchain: " + toolchain,
        "-- Only recorded_at / non-null observed_at metadata normalized to 2035-02-06T00:00:00Z.",
        "-- Original revision BLOBs, observation BLOBs and command_hash bytes preserved.",
    ]
    header += [f"-- Original {name} SHA-256: {LEGACY_SHA256[name]}" for name in SOURCE_NAMES]
    text = "\n".join(header) + "\nPRAGMA foreign_keys=OFF;\n" + dump
    text += (
        f"\nPRAGMA application_id={0x50554C53};\nPRAGMA user_version=1;\nPRAGMA foreign_keys=ON;\n"
    )
    FIXTURE.parent.mkdir(parents=True, exist_ok=True)
    FIXTURE.write_text(text)
    print(
        json.dumps(
            {"generated_fixture": str(FIXTURE.relative_to(ROOT)), "sha256": digest(FIXTURE)}
        ),
        flush=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legacy-source-dir", type=Path)
    parser.add_argument(
        "--generate-fixture",
        action="store_true",
        help="One-time authenticated fixture generation; never overwrites",
    )
    args = parser.parse_args()
    if args.generate_fixture and args.legacy_source_dir is None:
        parser.error("--generate-fixture requires --legacy-source-dir")
    if args.legacy_source_dir:
        verify_legacy(args.legacy_source_dir)
    current_sources = {path.name: digest(path) for path in sorted(NEW_SOURCES.glob("*.swift"))}
    with TemporaryDirectory(prefix="pulse-catalog-storage-") as temp:
        scratch = Path(temp)
        old_writer = scratch / "legacy-writer"
        if args.legacy_source_dir:
            compile_swift(args.legacy_source_dir, old_writer, scratch, legacy=True)
        if args.generate_fixture:
            generate_fixture(old_writer, args.legacy_source_dir, scratch)
            return
        if digest(FIXTURE) != FIXTURE_SHA256:
            raise RuntimeError("Pinned v1 fixture SHA-256 mismatch")
        new_checker = scratch / "catalog-storage-checks"
        compile_swift(NEW_SOURCES, new_checker, scratch)
        reconstructed = scratch / "pinned-v1.sqlite"
        with sqlite3.connect(reconstructed) as connection:
            connection.executescript(FIXTURE.read_text())
        execute([new_checker, reconstructed], scratch)
        if args.legacy_source_dir:
            authentic = scratch / "authentic-v1.sqlite"
            execute([old_writer, "create", authentic], scratch)
            execute([new_checker, authentic], scratch)
            execute([old_writer, "reject-upgraded", authentic], scratch)
            execute([old_writer, "reject-identified-wire"], scratch)
        if {
            path.name: digest(path) for path in sorted(NEW_SOURCES.glob("*.swift"))
        } != current_sources:
            raise RuntimeError("Current Swift sources changed during the compatibility check")
        print(
            json.dumps(
                {
                    "status": "PASS",
                    "fixture_sha256": FIXTURE_SHA256,
                    "fixture_provenance": "original-native-v1-compiler",
                    "legacy_source_crosscheck": bool(args.legacy_source_dir),
                    "current_sources_unchanged_during_check": True,
                    "new_source_sha256": current_sources,
                }
            ),
            flush=True,
        )


if __name__ == "__main__":
    main()
