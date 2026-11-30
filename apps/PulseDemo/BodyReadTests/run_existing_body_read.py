#!/usr/bin/env python3
"""Verify exact cold reads with generated files and an OS read-only boundary."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    module = here.parents[2] / "modules/WorkoutLog/Sources"
    sources = [
        module / f"{name}.swift"
        for name in (
            "WorkoutDomain",
            "WorkoutSetTypes",
            "HealthEvidence",
            "BodyWeightDomain",
            "SQLite",
            "BodyWeightStore",
            "ExistingSQLitePrimary",
            "BodyWeightExistingReader",
        )
    ] + [here / "ExistingBodyWeightChecks.swift"]
    original = {path.name: sha256(path.read_bytes()).hexdigest() for path in sources}
    with TemporaryDirectory(prefix=".read-open-", dir=here) as directory:
        scratch = Path(directory)
        executable = scratch / "verify-cold-reads"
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
                *map(str, sources),
                "-o",
                str(executable),
            ],
            check=True,
            timeout=180,
        )
        fixtures = scratch / "generated-fixtures"
        output = subprocess.check_output(
            [str(executable), "--checks", str(fixtures)], text=True, timeout=60
        )
        probe = subprocess.check_output(
            [
                "/usr/bin/sandbox-exec",
                "-p",
                "(version 1) (allow default) (deny network*) (deny file-write*)",
                str(executable),
                "--read-only-probe",
                str(fixtures),
            ],
            text=True,
            timeout=60,
        )
        assert probe.strip() == "OS_READ_ONLY_PROBE=PASS"
    assert all(sha256(path.read_bytes()).hexdigest() == original[path.name] for path in sources)
    print(
        json.dumps(
            {
                "status": "PASS",
                "synthetic_only": True,
                "native_groups": output.splitlines(),
                "os_deny_writes": True,
                "source_sha256": original,
            }
        )
    )


if __name__ == "__main__":
    main()
