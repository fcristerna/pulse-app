#!/usr/bin/env python3
"""Build the native body progress model and check a generated isolated file."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    module = here.parents[2] / "modules" / "WorkoutLog" / "Sources"
    sources = [
        *sorted(module.glob("*.swift")),
        here.parent / "Sources" / "BodyProgressModel.swift",
        here / "BodyProgressModelChecks.swift",
    ]
    hashes = {source: sha256(source.read_bytes()).hexdigest() for source in sources}
    with TemporaryDirectory(prefix="pulse-body-progress-model-") as temporary:
        root = Path(temporary)
        code = root / "sources"
        code.mkdir()
        for source in sources:
            (code / source.name).write_bytes(source.read_bytes())
        binary = root / "body-progress-model-checks"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-module-cache-path",
                str(root / "cache"),
                *map(str, sorted(code.glob("*.swift"))),
                "-o",
                str(binary),
            ],
            check=True,
        )
        report = json.loads(subprocess.check_output([str(binary), str(root)], text=True, cwd=root))
        assert report["status"] == "PASS" and len(report["checks"]) == 9
    assert all(
        sha256(source.read_bytes()).hexdigest() == digest for source, digest in hashes.items()
    )
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
