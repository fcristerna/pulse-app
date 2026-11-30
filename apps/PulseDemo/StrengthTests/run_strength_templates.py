#!/usr/bin/env python3
"""Verify the starter templates against the checked-in app catalog."""

from hashlib import sha256
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=here.parents[2])
    parser.add_argument("--overlay", type=Path)
    args = parser.parse_args()
    app = "apps/PulseDemo/"
    core = "modules/WorkoutLog/Sources/"
    names = [
        *(
            core + name + ".swift"
            for name in ("WorkoutDomain", "WorkoutSetTypes", "WorkoutTargets")
        ),
        *(
            app + "Sources/" + name + ".swift"
            for name in ("ExerciseCatalog", "WorkoutSetDraft", "StrengthTemplates")
        ),
        app + "Resources/ExerciseCatalog.v1.json",
    ]
    sources = [
        args.overlay / rel if args.overlay and (args.overlay / rel).is_file() else args.repo / rel
        for rel in names
    ]
    sources.append(here / "StrengthTemplateChecks.swift")
    original = {path.name: sha256(path.read_bytes()).hexdigest() for path in sources}
    with TemporaryDirectory(prefix="pulse-strength-template-") as directory:
        scratch = Path(directory)
        binary = scratch / "check"
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-swift-version",
                "6",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                "-module-cache-path",
                str(scratch / "cache"),
                *map(str, (source for source in sources if source.suffix == ".swift")),
                "-o",
                str(binary),
            ],
            check=True,
            timeout=180,
        )
        output = subprocess.check_output(
            [str(binary), str(sources[-2])], text=True, timeout=60
        ).strip()
        assert output.startswith("PASS:")
    assert all(sha256(path.read_bytes()).hexdigest() == original[path.name] for path in sources)
    print(
        json.dumps(
            {"status": "PASS", "synthetic_only": True, "check": output, "source_sha256": original}
        )
    )


if __name__ == "__main__":
    main()
