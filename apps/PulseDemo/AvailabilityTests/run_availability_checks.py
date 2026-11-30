#!/usr/bin/env python3
"""Generated-only availability tests, linked with the audited schema5/archive4 workout overlay."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import signal
import subprocess
import tempfile


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args: list[str], timeout: int = 180) -> str:
    result = subprocess.run(args, text=True, capture_output=True, check=False, timeout=timeout)
    if result.returncode:
        raise AssertionError(
            f"Command failed ({result.returncode}): {args[0]}\n{result.stdout}{result.stderr}"
        )
    return result.stdout


def main() -> None:
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    root = here.parents[2]
    core = root / "modules/WorkoutLog/Sources"
    names = [
        "WorkoutDomain.swift",
        "SQLite.swift",
        "ExistingSQLitePrimary.swift",
        "WorkoutStore.swift",
        "WorkoutArchive.swift",
        "HealthEvidence.swift",
        "HealthEvidenceStore.swift",
        "HealthEvidenceArchive.swift",
        "TrainingPlanStore.swift",
        "TrainingPlanArchive.swift",
        "TrainingPlanner.swift",
        "WorkoutImport.swift",
    ]
    sources = [
        core / name
        for name in names
        + [
            "WorkoutSetTypes.swift",
            "WorkoutTargets.swift",
            "WorkoutPayloadCapability.swift",
            "RollingPlanningContext.swift",
            "ManualAvailabilityDomain.swift",
            "ManualAvailabilityStore.swift",
            "ManualAvailabilityArchive.swift",
        ]
    ]
    checked = sources + [
        here / "ManualAvailabilityChecks.swift",
        here / "RollingPlanningChecks.swift",
        Path(__file__),
    ]
    before = {path.relative_to(root).as_posix(): digest(path) for path in checked}
    results = []
    with tempfile.TemporaryDirectory(prefix="pulse-manual-availability-") as temporary:
        scratch = Path(temporary)
        binary = scratch / "availability-checks"
        run(
            [
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(scratch / "module-cache"),
                *map(str, sources + [here / "ManualAvailabilityChecks.swift"]),
                "-o",
                str(binary),
            ],
            timeout=240,
        )
        rolling_binary = scratch / "rolling-checks"
        pure = [
            path
            for path in sources
            if path.name
            in {
                "RollingPlanningContext.swift",
                "TrainingPlanner.swift",
                "WorkoutDomain.swift",
                "WorkoutSetTypes.swift",
                "HealthEvidence.swift",
            }
        ]
        run(
            [
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(scratch / "module-cache"),
                *map(str, pure),
                str(here / "RollingPlanningChecks.swift"),
                "-o",
                str(rolling_binary),
            ],
            timeout=240,
        )
        rolling = json.loads(run([str(rolling_binary)]))
        output = run([str(binary)])
        print(output, end="", flush=True)
        native_groups = int(
            next(line for line in output.splitlines() if line.startswith("NATIVE_GROUPS=")).split(
                "=", 1
            )[1]
        )
        for mode, replay, marker in [
            ("crash-before", 0, "BEFORE_COMMIT"),
            ("crash-after", 1, None),
            ("crash-after-ack", 1, "ACK_COMMITTED"),
        ]:
            file = scratch / f"{mode}.sqlite"
            terminated = subprocess.run(
                [str(binary), mode, str(file)], text=True, capture_output=True, timeout=20
            )
            assert terminated.returncode == -signal.SIGKILL, (mode, terminated)
            if marker:
                assert marker in terminated.stdout, (mode, "required boundary not reached")
            assert f"REPLAY={replay} VERSION=1" in run([str(binary), "retry", str(file)])
            assert "REPLAY=1 VERSION=1" in run([str(binary), "retry", str(file)])
            results.append(
                {
                    "name": mode,
                    "termination": "SIGKILL",
                    "first_retry_replay": bool(replay),
                    "revision_count": 1,
                }
            )
            print(f"PASS process {mode}: reopen/retry exactly one revision", flush=True)
        file = scratch / "race.sqlite"
        run([str(binary), "race-seed", str(file)])
        writers = [
            subprocess.Popen(
                [str(binary), "race", str(file), action],
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            for action in ["writer-a", "writer-b"]
        ]
        outputs = []
        for writer in writers:
            stdout, stderr = writer.communicate(timeout=30)
            assert writer.returncode == 0, (stdout, stderr)
            outputs.append(stdout.strip())
        assert sorted(outputs) == ["STALE_REJECTED", "WINNER"], outputs
        assert "ONE_DURABLE_CORRECTION" in run([str(binary), "race-probe", str(file)])
        results.append(
            {
                "name": "two-process-optimistic-correction",
                "outcomes": sorted(outputs),
                "final_revision": 2,
            }
        )
        print(
            "PASS two-process correction race: one durable winner and one stale rejection",
            flush=True,
        )
    assert before == {path.relative_to(root).as_posix(): digest(path) for path in checked}, (
        "Release source changed during verification."
    )
    report = {
        "passed": True,
        "native_groups": native_groups,
        "process_groups": results,
        "total_groups": native_groups + len(results),
        "rolling": rolling,
        "release_source_sha256": before,
        "storage": {
            "application_id": "0x504D4156",
            "schema_version": 1,
            "independent_availability_archive_version": 1,
            "workout_schema": 5,
            "workout_archive": 4,
            "shared_mutations": False,
        },
        "limits": [
            "Generated dedicated files only, no stage/private/device/network mutation",
            "No recurring windows, live Calendar acquisition, overnight authoring or automatic timezone travel mapping",
            "At most18active confirmed windows per week and one immutable source timezone per local date/week",
            "Synthetic checksummed availability archive is separate, not an encrypted personal backup or atomic multi-store recovery",
            "Process crash and one two-process optimistic race are not power-loss or broad concurrency guarantees",
        ],
    }
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(
        f"PASS {report['total_groups']} durable availability groups; dependencies and stages unchanged",
        flush=True,
    )


if __name__ == "__main__":
    main()
