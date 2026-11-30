#!/usr/bin/env python3
"""Generated encrypted owner-journal protocol checks; no device or Keychain use."""

import argparse
import hashlib
import json
from pathlib import Path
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
MARKER = b'OWNER_COORDINATOR_GENERATED_PAYLOAD_NO_PERSONAL_DATA'


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def run(binary, *arguments):
    result = subprocess.run(
        [str(binary), *map(str, arguments)], capture_output=True, text=True, timeout=120
    )
    if result.returncode:
        raise RuntimeError('Native command failed:\n' + result.stdout + '\n' + result.stderr)
    return json.loads(result.stdout)


def wait_for(path, workers):
    deadline = time.monotonic() + 20
    while not path.exists():
        check(
            not any(worker.poll() is not None for worker in workers),
            'Worker exited before its boundary',
        )
        check(time.monotonic() < deadline, 'Worker boundary timed out')
        time.sleep(0.005)


def encrypted_files(root):
    for path in (root / 'owner').rglob('*'):
        if not path.is_file():
            continue
        data = path.read_bytes()
        check(MARKER not in data, 'Persistent plaintext payload found')
        if path.name == '.vault.lock':
            check(not data, 'Lock contains metadata')
        else:
            check(
                set(json.loads(data)) <= {'format', 'version', 'algorithm', 'sealed'},
                'Unsealed journal metadata appeared',
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--race-repeats', type=int, default=10)
    args = parser.parse_args()
    check(1 <= args.race_repeats <= 25, 'Use 1–25 generated revision races')
    sources = [
        CORE / name
        for name in (*CORE_NAMES, 'SealedAttachmentStore.swift', 'OwnerAttachmentCoordinator.swift')
    ]
    measured = sources + [HERE / 'OwnerCoordinatorChecks.swift', Path(__file__)]
    hashes = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in measured}
    with tempfile.TemporaryDirectory(prefix='pulse-owner-coordinator-') as temporary:
        root = Path(temporary)
        captured = root / 'sources'
        captured.mkdir()
        for source in sources:
            (captured / source.name).write_bytes(source.read_bytes())
        binary = root / 'coordinator-checks'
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
                str(HERE / 'OwnerCoordinatorChecks.swift'),
                '-o',
                str(binary),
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
        native = run(binary, 'checks', cases)
        native_seconds = time.perf_counter() - started
        crashes = []
        for boundary in (
            'after-blob-before-link',
            'after-unlink-before-cleanup',
            'after-erase-before-cleanup-journal',
        ):
            folder = root / boundary
            folder.mkdir()
            worker = subprocess.Popen(
                [str(binary), 'crash-worker', str(folder), boundary],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                wait_for(folder / 'checkpoint', [worker])
                encrypted_files(folder)
                worker.kill()
                out, _ = worker.communicate(timeout=10)
                check(not out.strip(), 'Stopped action acknowledged unexpectedly')
                crashes.append(run(binary, 'verify-crash', folder, boundary))
            finally:
                if worker.poll() is None:
                    worker.kill()
                    worker.communicate(timeout=10)
        stale = root / 'stale-writer'
        stale.mkdir()
        run(binary, 'seed', stale)
        worker = subprocess.Popen(
            [str(binary), 'stale-worker', str(stale), 'stale'],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            wait_for(stale / 'ready-stale', [worker])
            run(binary, 'remove', stale)
            (stale / 'go').touch()
            out, err = worker.communicate(timeout=20)
            check(worker.returncode == 0, 'Stale worker failed: ' + err)
            stale_outcome = json.loads(out)
            check(
                stale_outcome['outcome'] == 'rejected'
                and stale_outcome['code'] == 'owner-object-removed',
                'Stale process resurrected an object',
            )
            run(binary, 'verify-terminal', stale)
        finally:
            if worker.poll() is None:
                worker.kill()
                worker.communicate(timeout=10)
        races = []
        for index in range(args.race_repeats):
            folder = root / ('race-' + str(index))
            folder.mkdir()
            run(binary, 'seed', folder)
            workers = [
                subprocess.Popen(
                    [str(binary), 'race-worker', str(folder), label],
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
                for child in workers:
                    out, err = child.communicate(timeout=20)
                    check(child.returncode == 0, 'Revision worker failed: ' + err)
                    outcomes.append(json.loads(out))
                accepted = [row for row in outcomes if row['outcome'] == 'accepted']
                rejected = [row for row in outcomes if row['outcome'] == 'rejected']
                check(
                    len(accepted) == len(rejected) == 1
                    and rejected[0]['code'] == 'owner-stale-revision',
                    'Revision race failed: ' + json.dumps(outcomes),
                )
                races.append(run(binary, 'verify-race', folder))
            finally:
                for child in workers:
                    if child.poll() is None:
                        child.kill()
                        child.communicate(timeout=10)
        report = {
            'status': 'PASS',
            'synthetic_only': True,
            'native': native,
            'process_crashes': crashes,
            'stale_process_outcome': stale_outcome,
            'revision_races': len(races),
            'compile_seconds': compile_seconds,
            'native_seconds': native_seconds,
            'release_source_hashes': hashes,
            'limits': [
                '32 logical identities and 128 payload writes; terminal tombstones retained',
                'Cooperating owner lock protocol only; no hostile whole-store rollback protection',
                'No Keychain/account operation, owner data, staging changes or physical acceptance',
                'Logical removal receipt does not certify all physical cleanup; inspect pending state',
            ],
        }
    check(
        hashes == {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in measured},
        'Release source changed during checks',
    )
    if args.output is not None:
        args.output.write_text(json.dumps(report, sort_keys=True, indent=2, allow_nan=False) + '\n')
    print(json.dumps(report, sort_keys=True, allow_nan=False))


if __name__ == '__main__':
    main()
