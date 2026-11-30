#!/bin/bash
set -euo pipefail
umask 077

exec /usr/bin/python3 -I -B -S - "${BASH_SOURCE[0]}" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

test_dir = Path(sys.argv[1]).resolve().parent
source_dir = test_dir.parent / "Sources"
# Compile the whole module: the workout types now span several source files.
sources = sorted(str(path) for path in source_dir.glob("*.swift"))


def sdk_path(name):
    return subprocess.check_output(
        ["/usr/bin/xcrun", "--sdk", name, "--show-sdk-path"], text=True
    ).strip()


with TemporaryDirectory(prefix="pulse-workout-log-") as directory:
    scratch = Path(directory)
    cache = scratch / "cache"
    cache.mkdir()
    flags = ["-swift-version", "6", "-warnings-as-errors", "-module-cache-path", str(cache)]
    subprocess.run(
        ["/usr/bin/xcrun", "--sdk", "iphoneos", "swiftc", *flags, "-sdk", sdk_path("iphoneos"),
         "-target", "arm64-apple-ios17.0", "-parse-as-library", "-emit-module",
         "-module-name", "PulseWorkoutLog", "-emit-module-path", str(scratch / "PulseWorkoutLog.swiftmodule"),
         *sources],
        check=True,
    )
    print("PASS iPhoneOS module build (arm64, deployment target 17.0).", flush=True)

    binary = scratch / "pulse-log"
    subprocess.run(
        ["/usr/bin/xcrun", "--sdk", "macosx", "swiftc", *flags, "-sdk", sdk_path("macosx"),
         *sources, str(test_dir / "ProbeCLI.swift"), "-lsqlite3", "-o", str(binary)],
        check=True,
    )
    subprocess.run(
        ["/usr/bin/python3", "-I", "-B", "-S", str(test_dir / "verify.py"), str(binary)],
        check=True,
        env=dict(os.environ, TMPDIR=directory),
    )
PY
