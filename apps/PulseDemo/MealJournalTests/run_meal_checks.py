#!/usr/bin/env python3
"""Compile and verify the local meal journal with generated records."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    module = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    sources = [
        module / name
        for name in (
            "WorkoutDomain.swift",
            "WorkoutSetTypes.swift",
            "HealthEvidence.swift",
            "SQLite.swift",
            "ExistingSQLitePrimary.swift",
            "MealJournalDomain.swift",
            "MealJournalStore.swift",
        )
    ]
    sources.append(here / "MealJournalChecks.swift")
    original = {source: source.read_bytes() for source in sources}
    with TemporaryDirectory(prefix=".meal-native-", dir=here) as scratch:
        work = Path(scratch).resolve()
        captured = work / "sources"
        captured.mkdir()
        for source, content in original.items():
            (captured / source.name).write_bytes(content)
        executable = work / "meal-journal-checks"
        environment = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": str(work) + "/",
            "LANG": "en_US.UTF-8",
        }
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-parse-as-library",
                "-O",
                "-module-cache-path",
                str(work / "cache"),
                *map(str, sorted(captured.glob("*.swift"))),
                "-o",
                str(executable),
            ],
            check=True,
            timeout=180,
            env=environment,
        )
        os.chmod(work, 0o700)
        result = subprocess.run(
            [str(executable), "--all", str(work)],
            text=True,
            env=environment,
            timeout=120,
            capture_output=True,
        )
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        report = json.loads(result.stdout)
    assert all(source.read_bytes() == content for source, content in original.items())
    report["source_sha256"] = {
        source.name: sha256(content).hexdigest() for source, content in original.items()
    }
    if args.report:
        args.report.write_text(json.dumps(report, sort_keys=True, indent=2) + "\n")
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
