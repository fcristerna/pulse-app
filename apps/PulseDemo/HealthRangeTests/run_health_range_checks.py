#!/usr/bin/env python3
"""Verify selectable periods against generated native evidence stores."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    module = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    inputs = [*sorted(module.glob("*.swift")), here / "HealthRangeChecks.swift"]
    captured = {path: path.read_bytes() for path in inputs}
    with TemporaryDirectory(prefix="pulse-health-ranges-") as temporary:
        work = Path(temporary)
        sources = work / "sources"
        sources.mkdir()
        for original, content in captured.items():
            (sources / original.name).write_bytes(content)
        program = work / "health-range-checks"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-O",
                "-module-cache-path",
                str(work / "cache"),
                *map(str, sorted(sources.glob("*.swift"))),
                "-lsqlite3",
                "-o",
                str(program),
            ],
            check=True,
        )
        stores = work / "stores"
        stores.mkdir()
        report = json.loads(
            subprocess.check_output([str(program), str(stores)], text=True, cwd=work)
        )
        assert report["status"] == "PASS" and len(report["groups"]) == 15
    assert all(path.read_bytes() == content for path, content in captured.items())
    report["source_sha256"] = {
        path.name: sha256(content).hexdigest() for path, content in captured.items()
    }
    print(json.dumps(report, sort_keys=True, allow_nan=False))


if __name__ == "__main__":
    main()
