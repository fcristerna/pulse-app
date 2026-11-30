#!/usr/bin/env python3
"""Compile the native synthetic diary checks and kill real workers at commit boundaries.

All databases and compiler caches live in one TemporaryDirectory. This proves process
interruption/reopen behavior; it does not simulate power loss or collect real data.
"""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time


def execute(args):
    result = subprocess.run([str(x) for x in args], text=True, capture_output=True, timeout=180)
    if result.returncode:
        raise RuntimeError(
            f"Native command failed ({result.returncode}):\n{result.stdout}\n{result.stderr}"
        )
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output", type=Path, help="Optional result JSON path selected by the caller"
    )
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    sources = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    # here=.../apps/PulseDemo/SleepEnergyTests; parents[2] is the synthetic stage.
    with tempfile.TemporaryDirectory(prefix="pulse-diary-native-") as temporary:
        scratch = Path(temporary)
        binary = scratch / "diary-checks"
        compile_result = subprocess.run(
            [
                "xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-O",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, sorted(sources.glob("*.swift"))),
                str(here / "SleepEnergyStorageChecks.swift"),
                "-o",
                str(binary),
            ],
            text=True,
            capture_output=True,
            timeout=180,
        )
        if compile_result.returncode:
            raise RuntimeError(
                f"Swift build failed:\n{compile_result.stdout}\n{compile_result.stderr}"
            )
        cases = scratch / "cases"
        cases.mkdir()
        result = {"native": execute([binary, "checks", cases]), "process_crashes": []}
        for boundary, expected in [
            ("before-commit", "empty"),
            ("after-commit-before-ack", "present"),
            ("after-ack", "present"),
        ]:
            folder = scratch / boundary
            folder.mkdir()
            worker = subprocess.Popen(
                [str(binary), "worker", str(folder), boundary],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            deadline = time.monotonic() + 20
            while not (folder / "boundary").exists():
                if worker.poll() is not None:
                    out, err = worker.communicate()
                    raise RuntimeError(f"Worker exited before {boundary}: {out}\n{err}")
                if time.monotonic() >= deadline:
                    worker.kill()
                    out, err = worker.communicate()
                    raise RuntimeError(f"No boundary marker for {boundary}: {out}\n{err}")
                time.sleep(0.02)
            worker.kill()
            output, errors = worker.communicate(timeout=10)
            if boundary == "after-ack":
                assert json.loads(output)["acknowledged"] is True
            else:
                assert not output.strip(), f"Acknowledged too early at {boundary}"
            recovery = execute([binary, "verify-crash", folder, expected])
            result["process_crashes"].append(
                {
                    "boundary": boundary,
                    "termination": "SIGKILL",
                    "expected_before_retry": expected,
                    "recovery": recovery,
                }
            )
        result["process_races"] = []
        for identity, rejection in [
            ("different-actions", "diary-day-exists"),
            ("same-action", "diary-action-conflict"),
        ]:
            folder = scratch / identity
            folder.mkdir()
            workers = [
                subprocess.Popen(
                    [str(binary), "race-worker", str(folder), label, str(value), identity],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                for label, value in [("left", 2), ("right", 5)]
            ]
            try:
                deadline = time.monotonic() + 20
                while not all(
                    (folder / ("ready-" + label)).exists() for label in ["left", "right"]
                ):
                    if any(worker.poll() is not None for worker in workers):
                        raise RuntimeError("A race worker exited before the start barrier")
                    if time.monotonic() >= deadline:
                        raise RuntimeError("Race start barrier timed out")
                    time.sleep(0.02)
                (folder / "go").touch()
                outputs = []
                for worker in workers:
                    output, errors = worker.communicate(timeout=20)
                    if worker.returncode:
                        raise RuntimeError(f"Race worker failed: {output}\n{errors}")
                    outputs.append(json.loads(output))
                winners = [row for row in outputs if row["outcome"] == "accepted"]
                rejected = [row for row in outputs if row["outcome"] == "rejected"]
                assert len(winners) == 1 and len(rejected) == 1 and rejected[0]["code"] == rejection
                winner = winners[0]
                recovery = execute(
                    [binary, "verify-race", folder, winner["energy"], winner["action_id"]]
                )
                result["process_races"].append(
                    {
                        "identity": identity,
                        "accepted": 1,
                        "rejected": 1,
                        "rejection": rejection,
                        "recovery": recovery,
                    }
                )
            finally:
                for worker in workers:
                    if worker.poll() is None:
                        worker.kill()
                        worker.communicate(timeout=10)
        result["status"] = "PASS"
        result["limits"] = [
            "generated temporary records only",
            "no power-loss simulation",
            "no device, network, privacy or clinical validation",
        ]
    text = json.dumps(result, indent=2, sort_keys=True)
    if args.output:
        args.output.write_text(text + "\n", encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
