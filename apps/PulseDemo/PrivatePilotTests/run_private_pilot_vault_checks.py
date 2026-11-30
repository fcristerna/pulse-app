#!/usr/bin/env python3
"""Build and test the encrypted synthetic pilot with temporary generated keys/data."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import time


def run(args):
    process = subprocess.run([str(x) for x in args], text=True, capture_output=True, timeout=180)
    if process.returncode:
        raise RuntimeError(f"Native command failed:\n{process.stdout}\n{process.stderr}")
    return json.loads(process.stdout)


def check_process_race(binary, folder):
    folder.mkdir()
    workers = [
        subprocess.Popen(
            [str(binary), "race-worker", str(folder), label, str(value)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        for label, value in [("left", 2), ("right", 5)]
    ]
    try:
        deadline = time.monotonic() + 20
        while not all((folder / ("ready-" + label)).exists() for label in ["left", "right"]):
            if any(worker.poll() is not None for worker in workers):
                raise RuntimeError("Race worker exited before the barrier")
            if time.monotonic() > deadline:
                raise RuntimeError("Race barrier timed out")
            time.sleep(0.02)
        (folder / "go").touch()
        outcomes = []
        for worker in workers:
            out, err = worker.communicate(timeout=20)
            if worker.returncode:
                raise RuntimeError(f"Race worker failed: {out}\n{err}")
            outcomes.append(json.loads(out))
        accepted = [row for row in outcomes if row["outcome"] == "accepted"]
        rejected = [row for row in outcomes if row["outcome"] == "rejected"]
        assert len(accepted) == len(rejected) == 1 and rejected[0]["code"] == "diary-day-exists", (
            outcomes
        )
        return {
            "accepted": 1,
            "rejected": 1,
            "code": rejected[0]["code"],
            "recovery": run([binary, "verify-race", folder]),
        }
    finally:
        for worker in workers:
            if worker.poll() is None:
                worker.kill()
                worker.communicate(timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument(
        "--race-repeats",
        type=int,
        default=1,
        help="Run fresh two-process cases, including cold lock creation.",
    )
    args = parser.parse_args()
    if not 1 <= args.race_repeats <= 100:
        parser.error("--race-repeats must be between 1 and 100")
    here = Path(__file__).resolve().parent
    sources = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    with tempfile.TemporaryDirectory(prefix="pulse-private-pilot-") as temporary:
        scratch = Path(temporary)
        binary = scratch / "vault-checks"
        captured = scratch / "sources"
        captured.mkdir()
        hashes = {}
        for source in sorted(sources.glob("*.swift")):
            data = source.read_bytes()
            (captured / source.name).write_bytes(data)
            hashes[source.name] = hashlib.sha256(data).hexdigest()
        process = subprocess.run(
            [
                "xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-O",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, sorted(captured.glob("*.swift"))),
                str(here / "PrivatePilotVaultChecks.swift"),
                "-o",
                str(binary),
            ],
            text=True,
            capture_output=True,
            timeout=180,
        )
        if process.returncode:
            raise RuntimeError(f"Swift build failed:\n{process.stdout}\n{process.stderr}")
        cases = scratch / "cases"
        cases.mkdir()
        result = {
            "native": run([binary, "checks", cases]),
            "process_crashes": [],
            "source_sha256": hashes,
        }
        for boundary, expected in [
            ("before-publish", "empty"),
            ("after-publish-before-ack", "present"),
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
            try:
                deadline = time.monotonic() + 20
                while not (folder / "boundary").exists():
                    if worker.poll() is not None:
                        out, err = worker.communicate()
                        raise RuntimeError(f"Worker failed: {out}\n{err}")
                    if time.monotonic() > deadline:
                        raise RuntimeError("Publication checkpoint timed out")
                    time.sleep(0.02)
                worker.kill()
                out, err = worker.communicate(timeout=10)
                if boundary == "after-ack":
                    assert json.loads(out)["acknowledged"]
                else:
                    assert not out.strip(), "Acknowledged an unpublished operation"
                result["process_crashes"].append(
                    {
                        "boundary": boundary,
                        "expected": expected,
                        "recovery": run([binary, "verify-crash", folder, expected]),
                    }
                )
            finally:
                if worker.poll() is None:
                    worker.kill()
                    worker.communicate(timeout=10)
        for index in range(args.race_repeats):
            result["process_race"] = check_process_race(binary, scratch / f"race-{index}")
        if args.race_repeats > 1:
            result["process_race"]["verified_trials"] = args.race_repeats
        result["status"] = "PASS"
        result["limits"] = [
            "synthetic generated records and fixture keys",
            "no real Keychain or personal collection",
            "no power-loss, memory-zeroization or physical-erasure certification",
        ]
    text = json.dumps(result, indent=2, sort_keys=True)
    if args.output:
        args.output.write_text(text + "\n", encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
