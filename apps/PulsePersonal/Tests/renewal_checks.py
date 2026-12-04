"""Checks for the signing renewal with a simulated phone, Xcode, keychain and clock."""

import importlib.util
import json
import os
import plistlib
import shutil
import stat
import sys
import tarfile
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT = Path(
    os.environ.get("PULSE_RENEWAL_SCRIPT")
    or Path(__file__).resolve().parents[1] / "Renewal/renew.py"
)
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("renew", SCRIPT)
renew = importlib.util.module_from_spec(spec)
spec.loader.exec_module(renew)

START = datetime(2026, 1, 1, 12, tzinfo=timezone.utc)
APPLICATION = "SYNTHETIC1." + renew.BUNDLE
ENTITLEMENTS = {
    "application-identifier": APPLICATION,
    "com.apple.developer.healthkit": True,
    "com.apple.developer.team-identifier": "SYNTHETIC1",
    "get-task-allow": True,
}


class FakeTools:
    def __init__(self, profiles):
        self.profiles, self.clock, self.calls, self.notes = profiles, START, [], []
        self.lock, self.app, self.open = "unlocked", ("0.4.0", "4"), False
        self.builds, self.installs, self.after = True, True, "same"
        self.entitlements, self.info, self.fields, self.fresh, self.crash = (
            dict(ENTITLEMENTS),
            {},
            {},
            True,
            False,
        )

    def now(self):
        return self.clock

    def sleep(self, seconds):
        self.clock += timedelta(seconds=seconds)

    def lock_state(self, device):
        self.calls.append("lock")
        return self.lock

    def installed(self, device):
        self.calls.append("installed")
        return self.app

    def running(self, device):
        self.calls.append("running")
        return self.open

    def install(self, device, app):
        self.calls.append("install")
        assert (app / "Info.plist").exists()
        if self.installs and self.after != "same":
            self.app = self.after
        return self.installs

    def build(self, source, derived, team, log):
        self.calls.append("build")
        assert (source / "apps/marker").read_text() == "synthetic"
        self.cached = [
            self.profile(path)
            for path in self.profiles.glob("*.mobileprovision")
            if self.profile(path)["Entitlements"]["application-identifier"] == APPLICATION
        ]
        if self.crash:
            raise RuntimeError("synthetic")
        if not self.builds:
            return False
        # Like Xcode: a cached profile is reused, otherwise a new one lasts seven days.
        reused = self.cached or not self.fresh
        expiry = (
            self.cached[0]["ExpirationDate"]
            if self.cached
            else self.clock + timedelta(days=7 if self.fresh else 1)
        )
        app = derived / "Build/Products/Release-iphoneos" / (renew.NAME + ".app")
        app.mkdir(parents=True)
        info = {
            "CFBundleIdentifier": renew.BUNDLE,
            "CFBundleShortVersionString": "0.4.0",
            "CFBundleVersion": "4",
        }
        info.update(self.info)
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        profile = make_profile(expiry)
        profile.update(self.fields)
        (app / "embedded.mobileprovision").write_bytes(plistlib.dumps(profile))
        if not reused:
            (self.profiles / "new.mobileprovision").write_bytes(plistlib.dumps(profile))
        return True

    def profile(self, path):
        return plistlib.loads(path.read_bytes())

    def signed(self, app):
        return self.entitlements

    def notify(self, message):
        self.notes.append(message)


def make_profile(expiry, application=APPLICATION):
    return {
        "ExpirationDate": expiry.astimezone(timezone.utc).replace(tzinfo=None),
        "LocalProvision": True,
        "ProvisionedDevices": ["SYNTHETIC-PHONE"],
        "Entitlements": {"application-identifier": application},
    }


class RenewalChecks(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.home, self.profiles = self.root / "home", self.root / "profiles"
        self.home.mkdir()
        self.profiles.mkdir()
        marker = self.root / "marker"
        marker.write_text("synthetic")
        with tarfile.open(self.home / "source.tar", "w") as archive:
            archive.add(marker, "apps/marker")
        self.expiry = START + timedelta(days=2.5)
        (self.profiles / "old.mobileprovision").write_bytes(
            plistlib.dumps(make_profile(self.expiry))
        )
        (self.profiles / "other.mobileprovision").write_bytes(
            plistlib.dumps(make_profile(self.expiry, "SYNTHETIC1.other"))
        )
        self.tools = FakeTools(self.profiles)
        renew.write_private(
            self.home / "config.json",
            json.dumps(
                {
                    "application": APPLICATION,
                    "build": "4",
                    "version": "0.4.0",
                    "commit": "synthetic",
                    "device": "synthetic",
                    "snapshot": renew.digest(self.home / "source.tar"),
                    "team": "SYNTHETIC1",
                    "udid": "SYNTHETIC-PHONE",
                }
            ),
        )
        self.record(self.expiry)

    def record(self, expiry):
        self.expiry = expiry
        renew.write_private(self.home / "state.json", json.dumps({"expiry": expiry.isoformat()}))
        (self.profiles / "old.mobileprovision").write_bytes(plistlib.dumps(make_profile(expiry)))

    def run_once(self, **options):
        self.tools.calls = []
        return renew.Renewal(self.home, self.tools, self.profiles).run(**options)

    def saved(self):
        return json.loads((self.home / "state.json").read_text())

    def names(self):
        return sorted(path.name for path in self.profiles.iterdir())

    def unchanged(self):
        self.assertNotIn("install", self.tools.calls)
        self.assertEqual(self.saved()["expiry"], self.expiry.isoformat())

    def test_not_due_contacts_nothing(self):
        self.record(START + timedelta(days=3, minutes=1))
        self.assertEqual(self.run_once(), "not-due")
        self.assertEqual((self.tools.calls, self.tools.notes), ([], []))

    def test_renews_when_due(self):
        self.assertEqual(self.run_once(), "renewed")
        self.assertEqual(
            self.tools.calls, ["build", "lock", "installed", "running", "install", "installed"]
        )
        self.assertEqual(self.saved()["expiry"], (START + timedelta(days=7)).isoformat())
        self.assertEqual(self.names(), ["new.mobileprovision", "other.mobileprovision"])
        self.assertFalse((self.home / "staged").exists() or (self.home / "profile-aside").exists())
        self.assertEqual(self.tools.notes, [renew.MESSAGES["renewed"]])
        self.assertEqual(self.run_once(), "not-due")

    def test_manual_run_renews_early(self):
        self.record(START + timedelta(days=5))
        self.assertEqual(self.run_once(force=True), "renewed")

    def test_expired_signing_is_still_renewed(self):
        self.record(START - timedelta(days=1))
        self.assertEqual(self.run_once(), "renewed")

    def test_locked_phone_keeps_the_signed_copy(self):
        self.tools.lock = "locked"
        self.assertEqual(self.run_once(), "waiting-locked")
        self.unchanged()
        self.assertEqual(self.tools.notes, [])
        self.tools.lock = "unlocked"
        self.assertEqual(self.run_once(), "renewed")
        self.assertNotIn("build", self.tools.calls)

    def test_old_signed_copy_is_signed_again(self):
        self.tools.lock = "unreachable"
        self.assertEqual(self.run_once(), "waiting-unreachable")
        self.tools.clock += timedelta(days=1, hours=1)
        self.tools.lock = "unlocked"
        self.assertEqual(self.run_once(), "renewed")
        self.assertIn("build", self.tools.calls)
        self.assertEqual(self.saved()["expiry"], (self.tools.clock + timedelta(days=7)).isoformat())

    def test_missing_app_is_never_installed(self):
        self.tools.app = None
        self.assertEqual(self.run_once(), "refused-missing")
        self.unchanged()

    def test_other_versions_are_never_replaced(self):
        for found in [("0.3.0", "3"), ("0.4.0", "5"), ("0.5.0", "4")]:
            self.tools.app = found
            self.assertEqual(self.run_once(), "refused-version")
            self.unchanged()

    def test_open_app_is_not_interrupted_until_the_last_day(self):
        self.tools.open = True
        self.assertEqual(self.run_once(), "waiting-in-use")
        self.unchanged()
        self.record(START + timedelta(hours=23))
        self.assertEqual(self.run_once(), "renewed")

    def test_failed_signing_restores_the_profile(self):
        self.tools.builds = False
        self.assertEqual(self.run_once(), "failed-signing")
        self.unchanged()
        self.assertEqual(self.names(), ["old.mobileprovision", "other.mobileprovision"])
        self.assertEqual(self.tools.notes, [renew.MESSAGES["failed-signing"]])

    def test_unexpected_error_restores_the_profile(self):
        self.tools.crash = True
        self.assertEqual(self.run_once(), "failed-error")
        self.unchanged()
        self.assertEqual(self.names(), ["old.mobileprovision", "other.mobileprovision"])

    def test_interrupted_run_recovers(self):
        aside = self.home / "profile-aside"
        aside.mkdir()
        shutil.move(str(self.profiles / "old.mobileprovision"), str(aside / "old.mobileprovision"))
        self.tools.builds = False
        self.assertEqual(self.run_once(), "failed-signing")
        self.assertEqual(self.names(), ["old.mobileprovision", "other.mobileprovision"])

    def test_cached_profile_is_not_reused(self):
        self.run_once()
        self.assertEqual(self.tools.cached, [])

    def test_short_signing_is_refused(self):
        self.tools.fresh = False
        self.assertEqual(self.run_once(), "refused-signature")
        self.unchanged()

    def test_changed_identity_or_permissions_are_refused(self):
        changes = [
            (
                "entitlements",
                dict(ENTITLEMENTS, **{"application-identifier": "SYNTHETIC2." + renew.BUNDLE}),
            ),
            (
                "entitlements",
                dict(ENTITLEMENTS, **{"com.apple.developer.icloud-services": ["CloudKit"]}),
            ),
            (
                "entitlements",
                {key: value for key, value in ENTITLEMENTS.items() if "healthkit" not in key},
            ),
            ("entitlements", None),
            ("info", {"CFBundleIdentifier": "org.pulseproject.other"}),
            ("info", {"CFBundleShortVersionString": "0.5.0"}),
            ("info", {"CFBundleVersion": "5"}),
            ("info", {"NSHealthUpdateUsageDescription": "write"}),
            ("fields", {"ProvisionedDevices": ["ANOTHER-PHONE"]}),
            ("fields", {"LocalProvision": False}),
        ]
        for name, value in changes:
            with self.subTest(name=name, value=value):
                before = getattr(self.tools, name)
                setattr(self.tools, name, value)
                self.assertEqual(self.run_once(), "refused-signature")
                self.unchanged()
                setattr(self.tools, name, before)

    def test_changed_source_is_not_built(self):
        with open(self.home / "source.tar", "ab") as stream:
            stream.write(b"changed")
        self.assertEqual(self.run_once(), "failed-snapshot")
        self.assertEqual(self.tools.calls, [])

    def test_refused_install_keeps_the_date(self):
        self.tools.installs = False
        self.assertEqual(self.run_once(), "failed-install")
        self.assertEqual(self.saved()["expiry"], self.expiry.isoformat())

    def test_install_is_confirmed_on_the_phone(self):
        self.tools.after = None
        self.assertEqual(self.run_once(), "failed-unverified")
        self.assertEqual(self.saved()["expiry"], self.expiry.isoformat())

    def test_reminders_start_late_and_do_not_repeat(self):
        self.tools.lock = "locked"
        self.run_once()
        self.assertEqual(self.tools.notes, [])
        self.record(START + timedelta(days=2))
        self.run_once()
        self.run_once()
        self.assertEqual(self.tools.notes, [renew.MESSAGES["waiting-locked"]])
        self.tools.clock += timedelta(hours=6)
        self.run_once()
        self.assertEqual(len(self.tools.notes), 2)

    def test_private_files_and_schedule(self):
        self.run_once()
        for name in ["state.json", "config.json"]:
            self.assertEqual(stat.S_IMODE((self.home / name).stat().st_mode), 0o600)
        agent = plistlib.loads(renew.agent(self.home))
        self.assertEqual(
            agent["ProgramArguments"],
            ["/usr/bin/python3", "-I", str(self.home / "renew.py"), "run"],
        )
        self.assertNotIn("KeepAlive", agent)

    def test_the_script_cannot_remove_apps_or_read_their_data(self):
        text = SCRIPT.read_text()
        for word in ["uninstall", "appDataContainer", "copy from", "http"]:
            self.assertNotIn(word, text)


if __name__ == "__main__":
    unittest.main()
