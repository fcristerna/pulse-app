#!/usr/bin/env python3
"""Mac-only generated adapter proof, including actual OS-denied filesystem writes."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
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


def footprint(folder: Path) -> dict:
    return {
        str(path.relative_to(folder)): (
            path.is_dir(),
            path.stat().st_mtime_ns,
            None if path.is_dir() else digest(path),
        )
        for path in folder.rglob("*")
    }


def main() -> None:
    here = Path(__file__).resolve().parent
    root = here.parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    core = root / "modules/WorkoutLog/Sources"
    app = here.parent / "Sources"
    dependencies = [
        core / name
        for name in (
            "SQLite.swift",
            "ExistingSQLitePrimary.swift",
            "WorkoutDomain.swift",
            "WorkoutSetTypes.swift",
            "WorkoutTargets.swift",
            "HealthEvidence.swift",
            "TrainingPlanner.swift",
            "RollingPlanningContext.swift",
            "ManualAvailabilityDomain.swift",
            "ManualAvailabilityStore.swift",
            "ManualAvailabilityArchive.swift",
        )
    ]
    before = {path.relative_to(root).as_posix(): digest(path) for path in dependencies}
    own = [
        app / name
        for name in (
            "ManualAvailabilityRead.swift",
            "ManualAvailabilityRepository.swift",
            "ManualAvailabilityModel.swift",
        )
    ]
    checks = here / "ManualAvailabilityBridgeChecks.swift"
    own_hashes = {
        path.relative_to(root).as_posix(): digest(path) for path in [*own, checks, Path(__file__)]
    }
    with tempfile.TemporaryDirectory(prefix="pulse-availability-bridge-") as temporary:
        scratch = Path(temporary).resolve()
        binary = scratch / "bridge-checks"
        run(
            [
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(scratch / "mac-cache"),
                *map(str, dependencies + own + [checks]),
                "-o",
                str(binary),
            ],
            timeout=240,
        )
        output = run([str(binary)])
        print(output, end="", flush=True)
        native = int(
            next(line for line in output.splitlines() if line.startswith("NATIVE_GROUPS=")).split(
                "=", 1
            )[1]
        )
        with tempfile.TemporaryDirectory(prefix=".readonly-proof-", dir=here) as proof_path:
            proof = Path(proof_path).resolve()
            file = proof / "source.sqlite"
            run([str(binary), "seed", str(file)])
            original = footprint(proof)
            policy = "(version 1) (allow default) (deny file-write*) (deny network*)"
            for mode, target in [
                ("deny-writes-read", file),
                ("deny-writes-missing", proof / "missing-parent/availability.sqlite"),
            ]:
                canary = proof / "canary-must-not-exist"
                result = run(
                    [
                        "/usr/bin/sandbox-exec",
                        "-p",
                        policy,
                        str(binary),
                        mode,
                        str(target),
                        str(canary),
                    ]
                )
                assert "OS_WRITE_DENIED_READ_OK" in result
                assert footprint(proof) == original and not canary.exists(), (
                    "Read mutated source bytes, names or mtimes"
                )
                print(f"PASS {mode}: OS-denied canary and unchanged filesystem", flush=True)
        sdk = run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"]).strip()
        run(
            [
                "xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-typecheck",
                "-target",
                "arm64-apple-ios17.0-simulator",
                "-sdk",
                sdk,
                "-module-cache-path",
                str(scratch / "ios-cache"),
                *map(str, dependencies + own),
            ],
            timeout=240,
        )
        print("PASS real iOS SDK bridge/domain strict typecheck (no simulator launch)", flush=True)
    assert before == {path: digest(root / path) for path in before}, (
        "Frozen registry, context, stage or shared helper changed."
    )
    assert own_hashes == {path: digest(root / path) for path in own_hashes}, (
        "Bridge changed during verification."
    )
    report = {
        "passed": True,
        "native_groups": native,
        "os_write_denial_groups": 2,
        "ios_sdk_typecheck": True,
        "source_sha256": own_hashes,
        "unchanged_dependency_sha256": before,
        "ui_tests_executed": False,
        "device_or_simulator_launched": False,
        "limits": [
            "Generated injected dedicated files and exact synthetic clock only",
            "Shared existing-file reader is rollback-journal-only, no sidecars, regular one-link primary100B..8MiB",
            "Trusted caller binds the URL; no path discovery, ancestor substitution or hostile namespace isolation proof",
            "Read projection is schema1 gated; original frozen registry remains sole writer",
            "No Calendar or accepted-plan authority; no archive/restore UI actions or joint multi-store transaction",
            "Fault-port tests exercise acknowledgement policy; registry process crash/race tests remain separate frozen evidence",
        ],
    }
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(
        f"PASS {native} native groups +2 actual OS write-denial reads +SDK typecheck; frozen sources unchanged",
        flush=True,
    )


if __name__ == "__main__":
    main()
