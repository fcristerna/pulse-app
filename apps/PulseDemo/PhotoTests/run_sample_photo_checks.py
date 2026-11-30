#!/usr/bin/env python3
"""Check the integrated generated photo lifecycle on Mac, with no device or Keychain."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CORE = ROOT / "modules/WorkoutLog/Sources"
APP = HERE.parent / "Sources"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    sources = (
        [
            CORE / name
            for name in (
                "HealthEvidence.swift",
                "OwnerAttachmentCoordinator.swift",
                "PilotVaultFiles.swift",
                "SealedAttachmentStore.swift",
                "WorkoutDomain.swift",
                "WorkoutSetTypes.swift",
            )
        ]
        + [APP / name for name in ("SamplePhotoContract.swift", "SamplePhotoJournalModel.swift")]
        + [
            HERE / "SamplePhotoLifecycleChecks.swift",
        ]
    )
    checked = [*sources, Path(__file__)]
    hashes = {
        path.relative_to(ROOT).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in checked
    }
    with tempfile.TemporaryDirectory(prefix="pulse-sample-photo-checks-") as temporary:
        scratch = Path(temporary)
        binary = scratch / "sample-photo-checks"
        subprocess.run(
            [
                "xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, sources),
                "-o",
                str(binary),
            ],
            check=True,
            timeout=180,
        )
        cases = scratch / "cases"
        cases.mkdir()
        run = subprocess.run(
            [str(binary), str(cases)], check=True, capture_output=True, text=True, timeout=60
        )
    if any(
        hashlib.sha256((ROOT / name).read_bytes()).hexdigest() != digest
        for name, digest in hashes.items()
    ):
        raise RuntimeError("Release source changed during checks")
    report = (
        json.dumps(
            {"native": json.loads(run.stdout), "source_sha256": hashes, "synthetic_only": True},
            indent=2,
            sort_keys=True,
            allow_nan=False,
        )
        + "\n"
    )
    if args.output:
        args.output.write_text(report)
    print(report, end="")


if __name__ == "__main__":
    main()
