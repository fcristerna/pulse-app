#!/usr/bin/env python3
"""Exercise the Apple Health preview service with generated reader output on Mac."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    sources = [here.parent / "Sources/HealthPreview.swift", here / "HealthPreviewChecks.swift"]
    with TemporaryDirectory(prefix="pulse-health-preview-") as directory:
        scratch = Path(directory)
        executable = scratch / "check"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-parse-as-library",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, sources),
                "-o",
                str(executable),
            ],
            check=True,
            timeout=180,
        )
        result = subprocess.check_output([str(executable)], text=True, timeout=60).strip()
        assert result.startswith("PASS:")
    print(
        json.dumps(
            {
                "status": "PASS",
                "synthetic_only": True,
                "check": result,
                "source_sha256": {
                    path.name: sha256(path.read_bytes()).hexdigest() for path in sources
                },
            }
        )
    )


if __name__ == "__main__":
    main()
