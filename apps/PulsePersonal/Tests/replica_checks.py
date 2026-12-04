"""Checks for the Mac copy job with a simulated phone, disk settings and clock. No phone or network is used."""

import hashlib
import importlib.util
import json
import os
import plistlib
import re
import sqlite3
import stat
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT = Path(
    os.environ.get("PULSE_REPLICA_SCRIPT")
    or Path(__file__).resolve().parents[1] / "Replica/replica.py"
)
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("replica", SCRIPT)
replica = importlib.util.module_from_spec(spec)
spec.loader.exec_module(replica)

START = datetime(2026, 1, 1, 12, tzinfo=timezone.utc)
DEVICE = "SYNTHETIC-DEVICE"
INSTALL = "SYNTHETIC-INSTALL"
IDENTITY = {name: (1000 + index, 1 + index % 3) for index, name in enumerate(replica.STORES)}


def make_store(path, name, rows):
    database = sqlite3.connect(path)
    application, version = IDENTITY[name]
    database.executescript(
        "CREATE TABLE facts(x INTEGER); PRAGMA application_id = %d; PRAGMA user_version = %d;"
        % (application, version)
    )
    database.executemany("INSERT INTO facts VALUES (?)", [(row,) for row in range(rows)])
    database.commit()
    database.close()


class Phone:
    """Pulse's folder on the phone: relative path to bytes."""

    def __init__(self, folder):
        self.folder, self.files, self.generation = Path(folder), {}, 0

    def publish(self, rows=3, enabled=True, install=INSTALL, generation=None, mutate=None):
        self.generation = generation or self.generation + 1
        name = "gen-%06d" % self.generation
        stores = []
        if enabled:
            for store in replica.STORES:
                path = self.folder / ("%s-%s" % (name, store))
                if path.exists():
                    path.unlink()
                make_store(path, store, rows)
                data = path.read_bytes()
                self.files["%s/%s/%s" % (replica.REMOTE, name, store)] = data
                application, version = IDENTITY[store]
                stores.append(
                    {
                        "name": store,
                        "bytes": len(data),
                        "sha256": hashlib.sha256(data).hexdigest(),
                        "applicationID": application,
                        "userVersion": version,
                    }
                )
        manifest = {
            "format": 1,
            "enabled": enabled,
            "generation": self.generation,
            "createdAt": "2026-01-01T11:00:00Z",
            "install": install,
            "app": "0.6.0 (6)",
            "namespace": "synthetic",
            "timeZone": "America/Mazatlan",
            "folder": name if enabled else None,
            "stores": stores,
        }
        if mutate:
            mutate(manifest)
        self.files[replica.REMOTE + "/manifest.json"] = json.dumps(manifest).encode()
        return manifest


class FakeTools:
    def __init__(self, phone):
        self.phone, self.clock, self.calls, self.notes = phone, START, [], []
        self.lock, self.vault, self.fail_on, self.excluded = "unlocked", True, None, []

    def now(self):
        return self.clock

    def lock_state(self, device):
        self.calls.append(("lock", device))
        return self.lock

    def fetch(self, device, source, destination):
        self.calls.append(("fetch", device, source))
        if device != DEVICE or source not in self.phone.files:
            return False
        if self.fail_on and source.endswith(self.fail_on):
            Path(destination).write_bytes(self.phone.files[source][:100])
            return False
        Path(destination).write_bytes(self.phone.files[source])
        return True

    def filevault(self):
        self.calls.append(("filevault",))
        return self.vault

    def exclude_from_backup(self, path):
        self.excluded.append(path)

    def notify(self, message):
        self.notes.append(message)


class ReplicaChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        root = Path(self.temporary.name)
        self.home = root / "Pulse Replica"
        self.phone = Phone(root / "phone")
        self.phone.folder.mkdir()
        self.tools = FakeTools(self.phone)
        self.phone.publish()
        replica.setup(self.home, DEVICE, self.tools)
        self.tools.calls.clear()

    def tearDown(self):
        for path in self.home.rglob("*"):
            if not path.is_symlink():
                path.chmod(0o700 if path.is_dir() else 0o600)
        self.temporary.cleanup()

    def run_once(self):
        return replica.Replica(self.home, self.tools).run()

    def current(self):
        return replica.Replica(self.home, self.tools).current()

    def generations(self):
        data = self.home / "data.noindex"
        return (
            sorted(path.name for path in data.iterdir() if path.name.startswith("gen-"))
            if data.exists()
            else []
        )

    def store_fetches(self):
        return [
            call
            for call in self.tools.calls
            if call[0] == "fetch" and not call[2].endswith("manifest.json")
        ]

    def test_setup_pairs_with_the_install_whose_copy_is_on(self):
        config = json.loads((self.home / "config.json").read_text())
        self.assertEqual(config, {"device": DEVICE, "install": INSTALL})
        self.assertEqual(stat.S_IMODE(self.home.stat().st_mode), 0o700)
        other = Path(self.temporary.name) / "other"
        self.phone.publish(enabled=False)
        with self.assertRaises(SystemExit):
            replica.setup(other, DEVICE, self.tools)
        self.tools.lock = "locked"
        self.phone.publish()
        with self.assertRaises(SystemExit):
            replica.setup(other, DEVICE, self.tools)

    def test_first_copy_is_verified_private_and_read_only(self):
        self.assertEqual(self.run_once(), "copied")
        current = self.current()
        self.assertEqual(
            (current["generation"], current["folder"], current["app"]),
            (1, "gen-000001", "0.6.0 (6)"),
        )
        self.assertEqual(current["copied"], START.isoformat())
        folder = self.home / "data.noindex" / "gen-000001"
        self.assertEqual(
            sorted(path.name for path in folder.iterdir()),
            sorted(replica.STORES + ["manifest.json"]),
        )
        for path in folder.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o400)
            if path.suffix == ".sqlite":
                self.assertEqual(replica.store_identity(path), IDENTITY[path.name])
        self.assertEqual(stat.S_IMODE((self.home / "data.noindex").stat().st_mode), 0o700)
        self.assertEqual(self.tools.excluded, [str(self.home / "data.noindex")])
        self.assertTrue((self.home / "data.noindex").name.endswith(".noindex"))
        self.assertEqual(self.tools.notes, [])

    def test_unchanged_copy_fetches_only_the_manifest(self):
        self.run_once()
        self.tools.calls.clear()
        self.assertEqual(self.run_once(), "current")
        self.assertEqual(self.store_fetches(), [])
        self.assertEqual(
            [
                path
                for path in (self.home / "data.noindex").iterdir()
                if path.name.startswith(".incoming")
            ],
            [],
        )

    def test_interrupted_copy_keeps_the_previous_one_and_resumes(self):
        self.run_once()
        self.phone.publish(rows=9)
        self.tools.fail_on = "classes.sqlite"
        self.assertEqual(self.run_once(), "failed-copy")
        self.assertEqual(self.current()["generation"], 1)
        self.assertEqual(self.generations(), ["gen-000001"])
        self.assertEqual(
            [
                path
                for path in (self.home / "data.noindex").iterdir()
                if path.name.startswith(".incoming")
            ],
            [],
        )
        self.tools.fail_on = None
        self.assertEqual(self.run_once(), "copied")
        self.assertEqual(self.current()["generation"], 2)
        self.assertEqual(self.generations(), ["gen-000001", "gen-000002"])

    def test_a_changed_file_is_refused(self):
        self.run_once()
        self.phone.publish(rows=5)
        key = "%s/gen-000002/metrics.sqlite" % replica.REMOTE
        data = bytearray(self.phone.files[key])
        data[-1] ^= 1
        self.phone.files[key] = bytes(data)
        self.assertEqual(self.run_once(), "refused-check")
        self.assertEqual(self.current()["generation"], 1)
        self.assertEqual(self.tools.notes, [replica.MESSAGES["refused-check"]])

    def test_a_store_from_another_schema_is_refused(self):
        self.phone.publish(mutate=lambda manifest: manifest["stores"][2].update(userVersion=99))
        self.assertEqual(self.run_once(), "refused-check")
        self.assertIsNone(self.current())

    def test_a_manifest_that_names_other_files_is_refused(self):
        def outside(manifest):
            manifest["stores"][0]["name"] = "../../outside.sqlite"

        for mutate in [
            outside,
            lambda manifest: manifest["stores"].append(dict(manifest["stores"][0])),
            lambda manifest: manifest.update(folder="../gen-000009"),
            lambda manifest: manifest.update(folder="gen-000007"),
        ]:
            self.phone.publish(mutate=mutate)
            self.assertEqual(self.run_once(), "refused-check")
            self.assertEqual(self.store_fetches(), [])
        self.assertIsNone(self.current())

    def test_older_generation_other_install_and_unknown_format_are_refused(self):
        self.phone.publish(generation=5)
        self.assertEqual(self.run_once(), "copied")
        self.phone.publish(generation=3)
        self.assertEqual(self.run_once(), "refused-older")
        self.phone.publish(generation=6, install="ANOTHER-INSTALL")
        self.assertEqual(self.run_once(), "refused-install")
        self.phone.publish(generation=7, mutate=lambda manifest: manifest.update(format=2))
        self.assertEqual(self.run_once(), "refused-format")
        self.assertEqual(self.current()["generation"], 5)

    def test_filevault_off_copies_nothing(self):
        self.tools.vault = False
        self.assertEqual(self.run_once(), "refused-filevault")
        self.assertEqual([call for call in self.tools.calls if call[0] in ("fetch", "lock")], [])
        self.assertIsNone(self.current())

    def test_a_locked_or_absent_phone_waits_quietly(self):
        self.tools.lock = "locked"
        self.assertEqual(self.run_once(), "waiting-locked")
        self.tools.lock = "unreachable"
        self.assertEqual(self.run_once(), "waiting-unreachable")
        self.assertEqual(self.store_fetches(), [])
        self.assertEqual(self.tools.notes, [])

    def test_turning_the_copy_off_on_the_phone_removes_it_here(self):
        self.run_once()
        self.phone.publish(rows=4)
        self.run_once()
        opened = self.home / "open.noindex" / "gen-000002" / "PulsePersonal"
        opened.mkdir(parents=True)
        (opened / "metrics.sqlite").write_bytes(b"working copy")
        self.phone.publish(enabled=False)
        self.assertEqual(self.run_once(), "off")
        self.assertEqual(self.generations(), [])
        self.assertFalse((self.home / "open.noindex").exists())
        self.assertIsNone(self.current())
        self.assertNotIn("copied", json.loads((self.home / "state.json").read_text()))
        self.assertEqual(self.tools.notes, [replica.MESSAGES["off"]])

    def test_only_the_two_newest_generations_stay(self):
        for rows in range(4):
            self.phone.publish(rows=rows + 1)
            self.assertEqual(self.run_once(), "copied")
        self.assertEqual(self.generations(), ["gen-000004", "gen-000005"])

    def test_problems_are_notified_at_most_every_six_hours(self):
        self.phone.publish(install="ANOTHER-INSTALL")
        self.run_once()
        self.run_once()
        self.assertEqual(len(self.tools.notes), 1)
        self.tools.clock += timedelta(hours=6)
        self.run_once()
        self.assertEqual(len(self.tools.notes), 2)

    def test_remove_stops_and_erases_everything(self):
        self.run_once()
        agent = self.home.parent / "agent.plist"
        agent.write_bytes(replica.agent(self.home))
        calls = []
        replica.remove(self.home, calls.append, agent)
        self.assertFalse(self.home.exists())
        self.assertFalse(agent.exists())
        self.assertEqual(calls[0][:2], ["/bin/launchctl", "bootout"])

    def test_remove_leaves_the_schedule_of_another_home(self):
        self.run_once()
        agent = self.home.parent / "agent.plist"
        agent.write_bytes(replica.agent(self.home.parent / "elsewhere"))
        calls = []
        replica.remove(self.home, calls.append, agent)
        self.assertFalse(self.home.exists())
        self.assertTrue(agent.exists())
        self.assertEqual(calls, [])

    def test_the_phone_is_only_read(self):
        self.run_once()
        self.phone.publish(rows=2)
        self.run_once()
        self.assertTrue(all(call[0] in ("lock", "fetch", "filevault") for call in self.tools.calls))
        self.assertTrue(
            all(
                call[2].startswith(replica.REMOTE + "/")
                for call in self.tools.calls
                if call[0] == "fetch"
            )
        )
        text = SCRIPT.read_text()
        for word in [
            '"copy", "to"',
            '"install", "app"',
            "uninstall",
            '"process"',
            "http",
            "--remove-existing-content",
        ]:
            self.assertFalse(word in text, word)
        commands = re.findall(r'"devicectl", ((?:"[a-zA-Z]+", )*)', text)
        self.assertEqual(
            sorted(set(commands)),
            sorted(
                {
                    '"device", "info", "lockState", ',
                    '"device", "copy", "from", ',
                    '"list", "devices", ',
                }
            ),
        )

    def test_private_files_and_schedule(self):
        self.run_once()
        for name in ["state.json", "config.json", "replica.py"]:
            self.assertEqual(stat.S_IMODE((self.home / name).stat().st_mode), 0o600)
        agent = plistlib.loads(replica.agent(self.home))
        self.assertEqual(
            agent["ProgramArguments"],
            ["/usr/bin/python3", "-I", str(self.home / "replica.py"), "run"],
        )
        self.assertEqual(agent["StartInterval"], 900)
        self.assertNotIn("KeepAlive", agent)

    def test_store_names_match_the_app(self):
        source = (Path(__file__).resolve().parents[1] / "Sources/PersonalJournal.swift").read_text()
        listed = re.search(r"static let storeNames = \[(.*?)\]", source, re.S).group(1)
        self.assertEqual(re.findall(r'"([^"]+)"', listed), replica.STORES)
        export = (Path(__file__).resolve().parents[1] / "Sources/ReplicaExport.swift").read_text()
        self.assertIn('static let folderName = "%s"' % replica.REMOTE.split("/")[-1], export)
        self.assertIn("static let currentFormat = %d" % replica.FORMAT, export)


if __name__ == "__main__":
    unittest.main()
