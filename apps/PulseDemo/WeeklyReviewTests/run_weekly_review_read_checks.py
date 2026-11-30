#!/usr/bin/env python3
"""Compile and exercise the synthetic weekly reader or projection."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=("read", "projection"), default="read")
    suite = parser.parse_args().suite
    here = Path(__file__).resolve().parent
    module = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    with TemporaryDirectory(prefix="pulse-weekly-read-") as scratch:
        work = Path(scratch)
        copied_sources = work / "sources"
        copied_sources.mkdir()
        source_hashes = {}
        source_files = sorted(module.glob("*.swift"))
        if suite == "read":
            source_files.append(here.parent / "Sources" / "WeeklyReviewFixture.swift")
        for original in source_files:
            data = original.read_bytes()
            source_hashes[original] = sha256(data).hexdigest()
            (copied_sources / original.name).write_bytes(data)
        test_source = here / (
            "WeeklyReviewReadChecks.swift" if suite == "read" else "WeeklyReviewChecks.swift"
        )
        test_bytes = test_source.read_bytes()
        (copied_sources / test_source.name).write_bytes(test_bytes)
        executable = work / "weekly-read"
        swift = [str(path) for path in sorted(copied_sources.glob("*.swift"))]
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-module-cache-path",
                str(work / "cache"),
                *swift,
                "-o",
                str(executable),
            ],
            check=True,
        )
        arguments = [str(executable), scratch] if suite == "read" else [str(executable)]
        observed = subprocess.check_output(arguments, text=True, cwd=work)
        report = json.loads(observed)
        if report["status"] != "PASS" or (suite == "read" and len(report["checks"]) != 10):
            raise RuntimeError("Native weekly review checks did not pass")
        for source, digest in source_hashes.items():
            if sha256(source.read_bytes()).hexdigest() != digest:
                raise RuntimeError("A source changed during native verification: " + source.name)
        if test_source.read_bytes() != test_bytes:
            raise RuntimeError("The test changed during native verification: " + test_source.name)
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
