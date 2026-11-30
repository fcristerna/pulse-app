#!/usr/bin/env python3
"""Native generated-only tests. All databases, executable and module cache are temporary."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import signal
import subprocess
import tempfile


def run(args: list[str]) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(args, text=True, capture_output=True, check=False, timeout=180)
    if result.returncode:
        raise AssertionError(
            f"Command failed ({result.returncode}): {args[0]}\n{result.stdout}{result.stderr}"
        )
    return result


def main() -> None:
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--core-source-dir", type=Path, default=here.parents[2] / "modules/WorkoutLog/Sources"
    )
    parser.add_argument("--report", type=Path, help="Optional JSON evidence file")
    args = parser.parse_args()
    core = [
        args.core_source_dir / name
        for name in [
            "WorkoutDomain.swift",
            "WorkoutSetTypes.swift",
            "HealthEvidence.swift",
            "SQLite.swift",
            "ExistingSQLitePrimary.swift",
        ]
    ]
    own = [
        args.core_source_dir / name for name in ["BodyWeightDomain.swift", "BodyWeightStore.swift"]
    ]
    own.append(here / "BodyWeightChecks.swift")
    before = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in core + own}
    report: dict = {
        "scope": "generated manual body-weight fixtures only",
        "source_sha256": before,
        "native_groups": 0,
        "process_groups": [],
        "passed": False,
        "limits": [
            "No real records, device, HealthKit, network or private data access",
            "No power-loss, filesystem corruption recovery or general concurrency guarantee",
            "Dedicated plaintext synthetic SQLite file; not a personal-data encrypted vault",
            "No body composition, nutrition, clinical or efficacy inference",
        ],
    }
    with tempfile.TemporaryDirectory(prefix="pulse-body-weight-") as directory:
        scratch = Path(directory)
        binary = scratch / "body-weight-checks"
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
                *map(str, core + own),
                "-o",
                str(binary),
            ]
        )
        native = run([str(binary)])
        print(native.stdout, end="")
        group_line = next(
            line for line in native.stdout.splitlines() if line.startswith("NATIVE_GROUPS=")
        )
        report["native_groups"] = int(group_line.split("=", 1)[1])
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
                assert marker in terminated.stdout, (mode, "required crash boundary not reached")
            retry = run([str(binary), "retry", str(file)])
            assert f"REPLAY={replay} COUNT=1 SEQUENCE=1" in retry.stdout, retry.stdout
            second = run([str(binary), "retry", str(file)])
            assert "REPLAY=1 COUNT=1 SEQUENCE=1" in second.stdout, second.stdout
            report["process_groups"].append(
                {
                    "name": mode,
                    "termination": "SIGKILL",
                    "first_retry_replay": bool(replay),
                    "durable_revision_count": 1,
                    "second_retry_replay": True,
                }
            )
            print(f"PASS process {mode}: reopen/retry exactly one revision")
        race_file = scratch / "race.sqlite"
        writers = [
            subprocess.Popen(
                [str(binary), "race", str(race_file), action],
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            for action in ["race-a", "race-b"]
        ]
        outputs = []
        for writer in writers:
            stdout, stderr = writer.communicate(timeout=30)
            assert writer.returncode == 0, (stdout, stderr)
            outputs.append(stdout.strip())
        assert sorted(outputs) == ["REJECTED=body-weight-exists", "WINNER=1"], outputs
        assert "ONE_DURABLE_WINNER" in run([str(binary), "probe-race", str(race_file)]).stdout
        report["process_groups"].append(
            {
                "name": "two-process-same-measurement-race",
                "results": sorted(outputs),
                "durable_revision_count": 1,
            }
        )
        print("PASS process race: one durable winner, one explicit identity rejection")
    after = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in core + own}
    assert before == after, "A source changed during verification; result is not frozen."
    report["core_sources_unchanged"] = True
    report["passed"] = True
    report["total_groups"] = report["native_groups"] + len(report["process_groups"])
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"PASS {report['total_groups']} groups; original core source hashes unchanged")


if __name__ == "__main__":
    main()
