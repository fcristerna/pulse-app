#!/usr/bin/env python3
"""Check the generated daily habit store in an isolated directory."""

from hashlib import sha256
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core-source-dir", type=Path)
    here = Path(__file__).resolve().parent
    args = parser.parse_args()
    core = args.core_source_dir or here.parents[2] / "modules/WorkoutLog/Sources"
    inputs = [
        core / name
        for name in (
            "WorkoutDomain.swift",
            "WorkoutSetTypes.swift",
            "HealthEvidence.swift",
            "SleepEnergyDomain.swift",
            "SQLite.swift",
            "ExistingSQLitePrimary.swift",
            "HabitJournal.swift",
        )
    ] + [here / "HabitJournalChecks.swift"]
    originals = {source: source.read_bytes() for source in inputs}
    with TemporaryDirectory(prefix="pulse-habit-journal-") as scratch:
        root = Path(scratch)
        sources = root / "sources"
        sources.mkdir()
        for source, content in originals.items():
            (sources / source.name).write_bytes(content)
        binary = root / "habit-journal-checks"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-module-cache-path",
                str(root / "cache"),
                *map(str, sorted(sources.glob("*.swift"))),
                "-o",
                str(binary),
            ],
            check=True,
            timeout=180,
        )
        proof = json.loads(
            subprocess.check_output([str(binary), str(root)], text=True, cwd=root, timeout=60)
        )
        assert proof["status"] == "PASS" and len(proof["groups"]) == 9
    assert all(path.read_bytes() == data for path, data in originals.items())
    proof["source_sha256"] = {
        path.name: sha256(data).hexdigest() for path, data in originals.items()
    }
    print(json.dumps(proof, sort_keys=True))


if __name__ == "__main__":
    main()
