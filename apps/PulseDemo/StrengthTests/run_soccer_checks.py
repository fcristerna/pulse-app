#!/usr/bin/env python3
"""Verify soccer through the native workout store and the current archive format."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--core-source-dir", type=Path, default=here.parents[2] / "modules/WorkoutLog/Sources"
    )
    parser.add_argument("--overlay-source-dir", type=Path)
    args = parser.parse_args()
    inputs = []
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
    ):
        file = args.core_source_dir / f"{name}.swift"
        if args.overlay_source_dir is not None and (args.overlay_source_dir / file.name).is_file():
            file = args.overlay_source_dir / file.name
        inputs.append(file)
    inputs.append(here / "SoccerMigrationChecks.swift")
    hashes = {p.name: sha256(p.read_bytes()).hexdigest() for p in inputs}
    with TemporaryDirectory(prefix="pulse-soccer-check-") as directory:
        scratch = Path(directory)
        binary = scratch / "run"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, inputs),
                "-o",
                str(binary),
            ],
            check=True,
            timeout=180,
        )
        output = subprocess.check_output([str(binary), str(scratch)], text=True, timeout=90).strip()
        assert output.startswith("PASS:")
    assert all(sha256(p.read_bytes()).hexdigest() == hashes[p.name] for p in inputs)
    print(
        json.dumps(
            {"check": output, "status": "PASS", "synthetic_only": True, "source_sha256": hashes}
        )
    )


if __name__ == "__main__":
    main()
