#!/usr/bin/env python3
"""Build the bounded sealed-attachment layer against pinned synthetic sources.

All keys and bytes are generated fixtures. No Keychain, network or device access.
Default execution writes no evidence; --output explicitly saves a JSON receipt.
"""

import argparse
import hashlib
import json
from pathlib import Path
import stat
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CORE = ROOT / 'modules/WorkoutLog/Sources'
CORE_NAMES = (
    'HealthEvidence.swift',
    'PilotVaultFiles.swift',
    'WorkoutDomain.swift',
    'WorkoutSetTypes.swift',
)
MARKER = b'PULSE_SYNTHETIC_ATTACHMENT_MARKER_2035_NO_OWNER_DATA'


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def command(binary, *arguments):
    result = subprocess.run(
        [str(binary), *map(str, arguments)], capture_output=True, text=True, timeout=60
    )
    if result.returncode:
        raise RuntimeError('Native command failed:\n' + result.stdout + '\n' + result.stderr)
    return json.loads(result.stdout)


def wait_for(path, workers):
    deadline = time.monotonic() + 20
    while not path.exists():
        if any(worker.poll() is not None for worker in workers):
            raise RuntimeError('Worker exited before its controlled boundary')
        if time.monotonic() > deadline:
            raise RuntimeError('Controlled boundary timed out')
        time.sleep(0.005)


def inspect_ciphertext(directory):
    check(stat.S_IMODE(directory.stat().st_mode) == 0o700, 'Attachment root is not owner-only')
    allowed = {'.vault.lock', '.vault.pending', 'active.pulsevault', 'recovery.pulsevault'}
    for path in directory.iterdir():
        check(
            path.name in allowed and stat.S_IMODE(path.stat().st_mode) == 0o600,
            'Unexpected persistent artifact',
        )
        data = path.read_bytes()
        if path.name == '.vault.lock':
            check(not data, 'Lock has a persistent payload')
        else:
            check(MARKER not in data, 'Cleartext fixture escaped into a persistent file')
            check(
                set(json.loads(data)) == {'format', 'version', 'algorithm', 'sealed'},
                'Unsealed metadata appeared',
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--race-repeats', type=int, default=25)
    args = parser.parse_args()
    check(1 <= args.race_repeats <= 100, 'Use 1 through 100 synthetic race trials')
    sources = [CORE / name for name in (*CORE_NAMES, 'SealedAttachmentStore.swift')] + [
        HERE / 'SealedAttachmentChecks.swift',
        Path(__file__),
    ]
    hashes = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
    with tempfile.TemporaryDirectory(prefix='pulse-sealed-attachment-') as temporary:
        root = Path(temporary)
        captured = root / 'sources'
        captured.mkdir()
        for source in sources[:5]:
            (captured / source.name).write_bytes(source.read_bytes())
        executable = root / 'attachment-checks'
        started = time.perf_counter()
        built = subprocess.run(
            [
                'xcrun',
                'swiftc',
                '-swift-version',
                '6',
                '-strict-concurrency=complete',
                '-warnings-as-errors',
                '-O',
                '-module-cache-path',
                str(root / 'cache'),
                *map(str, sorted(captured.glob('*.swift'))),
                str(HERE / 'SealedAttachmentChecks.swift'),
                '-o',
                str(executable),
            ],
            capture_output=True,
            text=True,
            timeout=180,
        )
        if built.returncode:
            raise RuntimeError('Swift build failed:\n' + built.stderr)
        compile_seconds = time.perf_counter() - started
        cases = root / 'cases'
        cases.mkdir()
        started = time.perf_counter()
        native = command(executable, 'checks', cases)
        native_seconds = time.perf_counter() - started
        crashes = []
        for boundary in ('before-publish', 'after-publish-before-ack'):
            folder = root / boundary
            folder.mkdir()
            worker = subprocess.Popen(
                [str(executable), 'crash-worker', str(folder), boundary],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                wait_for(folder / 'checkpoint', [worker])
                inspect_ciphertext(folder / 'attachment')
                worker.kill()
                out, _ = worker.communicate(timeout=10)
                check(
                    not out.strip(),
                    'The stopped operation acknowledged before the controlled boundary',
                )
                result = command(executable, 'verify-crash', folder, boundary)
                crashes.append({'boundary': boundary, 'recovered': result})
            finally:
                if worker.poll() is None:
                    worker.kill()
                    worker.communicate(timeout=10)
        races = []
        for index in range(args.race_repeats):
            folder = root / ('race-' + str(index))
            folder.mkdir()
            workers = [
                subprocess.Popen(
                    [str(executable), 'race-worker', str(folder), label],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                for label in ('left', 'right')
            ]
            try:
                for label in ('left', 'right'):
                    wait_for(folder / ('ready-' + label), workers)
                (folder / 'go').touch()
                outcomes = []
                for worker in workers:
                    out, err = worker.communicate(timeout=20)
                    check(worker.returncode == 0, 'Race worker failed: ' + err)
                    outcomes.append(json.loads(out))
                accepted = [row for row in outcomes if row['outcome'] == 'accepted']
                rejected = [row for row in outcomes if row['outcome'] == 'rejected']
                check(
                    len(accepted) == len(rejected) == 1
                    and rejected[0]['code'] == 'attachment-exists',
                    'Unexpected immutable-create race outcome: ' + json.dumps(outcomes),
                )
                recovery = command(executable, 'verify-race', folder)
                races.append({'accepted': 1, 'rejected': 1, 'recovery': recovery['status']})
            finally:
                for worker in workers:
                    if worker.poll() is None:
                        worker.kill()
                        worker.communicate(timeout=10)
        report = {
            'status': 'PASS',
            'synthetic_only': True,
            'native': native,
            'process_crashes': crashes,
            'race_trials': len(races),
            'race_accepted': sum(row['accepted'] for row in races),
            'race_rejected': sum(row['rejected'] for row in races),
            'compile_seconds': compile_seconds,
            'native_seconds': native_seconds,
            'release_source_hashes': hashes,
            'limits': [
                '256 KiB payload; not a full-resolution photo pipeline',
                'No body/meal SQLite encryption or migration',
                'No real Keychain or permission operation',
                'Mac process interruption only; no physical protection, power loss, or flash erasure claim',
            ],
        }
    check(
        hashes == {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sources},
        'Release source changed during checks',
    )
    if args.output is not None:
        args.output.write_text(json.dumps(report, sort_keys=True, indent=2, allow_nan=False) + '\n')
    print(json.dumps(report, sort_keys=True, allow_nan=False))


if __name__ == '__main__':
    main()
