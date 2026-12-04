"""Renew the free 7-day signing of the Pulse Personal copy already on the owner's iPhone.

It never installs a different version, never removes an app and never reads app data.
"""

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

BUNDLE = "org.pulseproject.personal"
NAME = "PulsePersonal"
LABEL = "org.pulseproject.renewal"
HOME = Path.home() / "Library/Application Support/Pulse Renewal"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
ENTITLEMENTS = {
    "application-identifier",
    "com.apple.developer.healthkit",
    "com.apple.developer.team-identifier",
    "get-task-allow",
}

DUE = timedelta(days=3)  # start trying when this much is left
IN_USE_WAIT = timedelta(days=1)  # below this, renew even if Pulse is open
WARN = timedelta(days=2)  # tell the owner while only waiting
FRESH = timedelta(days=6)  # a signed copy is reused while it lasts at least this long
NOTIFY_EVERY = timedelta(hours=6)
INTERVAL = 900

MESSAGES = {
    "not-due": "Signing is current.",
    "waiting-unreachable": "The iPhone is not reachable. Bring it to the same Wi-Fi or connect it.",
    "waiting-locked": "Unlock the iPhone near this Mac to renew Pulse.",
    "waiting-in-use": "Pulse is open on the iPhone. Close it to renew.",
    "renewed": "Pulse was renewed. Your data stays in place.",
    "refused-missing": "Pulse Personal is not on the iPhone, so nothing was installed.",
    "refused-version": "The iPhone has a different version of Pulse, so nothing was installed.",
    "refused-signature": "The signed copy did not pass its checks, so nothing was installed.",
    "failed-snapshot": "The saved source does not match its record, so nothing was built.",
    "failed-signing": "Xcode could not sign Pulse. Open Xcode and check the Apple account.",
    "failed-install": "The iPhone did not accept the renewal. Pulse was not removed.",
    "failed-unverified": "The renewal finished but could not be confirmed on the iPhone.",
    "failed-error": "The renewal stopped unexpectedly. Pulse was not removed.",
}


class Stop(Exception):
    def __init__(self, outcome):
        super().__init__(outcome)
        self.outcome = outcome


class Tools:
    """Every contact with the phone, Xcode, the keychain and the screen goes through here."""

    def call(self, *command, timeout=120):
        try:
            done = subprocess.run(
                [str(part) for part in command],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                timeout=timeout,
            )
            return done.returncode, done.stdout.decode(errors="replace")
        except (subprocess.TimeoutExpired, OSError):
            return 1, ""

    def device_json(self, device, *what):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / "out.json"
            code, _ = self.call(
                "/usr/bin/xcrun",
                "devicectl",
                "device",
                "info",
                *what,
                "--device",
                device,
                "--json-output",
                out,
            )
            return json.loads(out.read_text()).get("result") if code == 0 and out.exists() else None

    def lock_state(self, device):
        code, text = self.call(
            "/usr/bin/xcrun", "devicectl", "device", "info", "lockState", "--device", device
        )
        if code == 0 and "passcodeRequired: false" in text:
            return "unlocked"
        return "locked" if code == 0 and "passcodeRequired: true" in text else "unreachable"

    def installed(self, device):
        """(version, build), None when the app is absent. Raises when the phone cannot answer."""
        result = self.device_json(device, "apps")
        if result is None:
            raise Stop("waiting-unreachable")
        for app in result.get("apps", []):
            if app.get("bundleIdentifier") == BUNDLE:
                return app.get("version"), app.get("bundleVersion")
        return None

    def running(self, device):
        result = self.device_json(device, "processes")
        if result is None:
            raise Stop("waiting-unreachable")
        return "/%s.app/" % NAME in json.dumps(result)

    def install(self, device, app):
        code, _ = self.call(
            "/usr/bin/xcrun",
            "devicectl",
            "device",
            "install",
            "app",
            "--device",
            device,
            app,
            timeout=300,
        )
        return code == 0

    def build(self, source, derived, team, log):
        code, text = self.call(
            "/usr/bin/xcodebuild",
            "-project",
            source / "apps" / NAME / (NAME + ".xcodeproj"),
            "-scheme",
            NAME,
            "-configuration",
            "Release",
            "-destination",
            "generic/platform=iOS",
            "-derivedDataPath",
            derived,
            "-allowProvisioningUpdates",
            "DEVELOPMENT_TEAM=" + team,
            "CODE_SIGN_STYLE=Automatic",
            "COMPILER_INDEX_STORE_ENABLE=NO",
            "build",
            timeout=1800,
        )
        write_private(log, text)
        return code == 0

    def profile(self, path):
        done = subprocess.run(
            ["/usr/bin/security", "cms", "-D", "-i", str(path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=60,
        )
        return plistlib.loads(done.stdout)

    def signed(self, app):
        """Entitlements of a validly signed app, or None."""
        if self.call("/usr/bin/codesign", "--verify", "--deep", "--strict", app)[0] != 0:
            return None
        done = subprocess.run(
            ["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=60,
        )
        return plistlib.loads(done.stdout) if done.stdout else None

    def notify(self, message):
        self.call(
            "/usr/bin/osascript",
            "-e",
            'display notification "%s" with title "Pulse Personal"' % message,
        )

    def now(self):
        return datetime.now(timezone.utc)

    def sleep(self, seconds):
        time.sleep(seconds)


def write_private(path, text):
    temporary = path.with_name(path.name + ".new")
    handle = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(handle, "w") as stream:
        stream.write(text)
    os.replace(temporary, path)


def utc(value):
    """Property lists hold UTC dates without a zone."""
    return (
        value.replace(tzinfo=timezone.utc)
        if value.tzinfo is None
        else value.astimezone(timezone.utc)
    )


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class Renewal:
    def __init__(self, home, tools, profiles=PROFILES):
        self.home, self.tools, self.profiles = home, tools, profiles
        self.config = json.loads((home / "config.json").read_text())
        state = home / "state.json"
        self.state = json.loads(state.read_text()) if state.exists() else {}

    @property
    def expiry(self):
        return datetime.fromisoformat(self.state["expiry"])

    def left(self):
        return self.expiry - self.tools.now()

    def save(self):
        write_private(self.home / "state.json", json.dumps(self.state, indent=2, sort_keys=True))

    # Signing

    def own_profiles(self):
        found = []
        for path in self.profiles.glob("*.mobileprovision"):
            try:
                entitlements = self.tools.profile(path).get("Entitlements", {})
            except Exception:
                continue
            if entitlements.get("application-identifier") == self.config["application"]:
                found.append(path)
        return found

    def sign(self):
        snapshot = self.home / "source.tar"
        if not snapshot.exists() or digest(snapshot) != self.config["snapshot"]:
            raise Stop("failed-snapshot")
        aside = self.home / "profile-aside"
        aside.mkdir(mode=0o700, exist_ok=True)
        # Xcode reuses a cached profile until it expires, so a rebuild alone keeps the old date.
        for path in self.own_profiles():
            shutil.move(str(path), str(aside / path.name))
        signed = False
        try:
            with tempfile.TemporaryDirectory(dir=self.home) as folder:
                source = Path(folder) / "source"
                source.mkdir()
                with tarfile.open(snapshot) as archive:
                    archive.extractall(source)
                derived = Path(folder) / "derived"
                if not self.tools.build(
                    source, derived, self.config["team"], self.home / "build.log"
                ):
                    raise Stop("failed-signing")
                product = derived / "Build/Products/Release-iphoneos" / (NAME + ".app")
                self.check(product, self.tools.now() + FRESH)
                staged = self.home / "staged"
                shutil.rmtree(staged, ignore_errors=True)
                shutil.copytree(product, staged / (NAME + ".app"), symlinks=True)
                signed = True
        finally:
            if signed:
                shutil.rmtree(aside, ignore_errors=True)
            else:
                self.restore(aside)

    def restore(self, aside):
        if not aside.exists():
            return
        for path in aside.glob("*.mobileprovision"):
            self.profiles.mkdir(parents=True, exist_ok=True)
            shutil.move(str(path), str(self.profiles / path.name))

    def check(self, app, lasts_until):
        """The copy must be exactly the installed app with a later date. Returns its expiry."""
        try:
            info = plistlib.loads((app / "Info.plist").read_bytes())
            profile = self.tools.profile(app / "embedded.mobileprovision")
            entitlements = self.tools.signed(app)
            expiry = utc(profile["ExpirationDate"])
        except Exception:
            raise Stop("refused-signature")
        ok = (
            entitlements is not None
            and set(entitlements) == ENTITLEMENTS
            and entitlements["application-identifier"] == self.config["application"]
            and info.get("CFBundleIdentifier") == BUNDLE
            and info.get("CFBundleShortVersionString") == self.config["version"]
            and info.get("CFBundleVersion") == self.config["build"]
            and "NSHealthUpdateUsageDescription" not in info
            and profile.get("LocalProvision") is True
            and self.config["udid"] in profile.get("ProvisionedDevices", [])
            and expiry >= lasts_until
            and expiry > self.expiry
        )
        if not ok:
            raise Stop("refused-signature")
        return expiry

    def stage(self):
        app = self.home / "staged" / (NAME + ".app")
        if app.exists():
            try:
                return app, self.check(app, self.tools.now() + FRESH)
            except Stop:
                shutil.rmtree(app.parent, ignore_errors=True)
        self.sign()
        return app, self.check(app, self.tools.now() + FRESH)

    # Phone

    def wait_for_unlock(self, patience):
        waited = 0
        while True:
            lock = self.tools.lock_state(self.config["device"])
            if lock == "unlocked":
                return
            if waited >= patience:
                raise Stop("waiting-locked" if lock == "locked" else "waiting-unreachable")
            self.tools.sleep(10)
            waited += 10

    def confirm_installed(self):
        found = self.tools.installed(self.config["device"])
        if found is None:
            raise Stop("refused-missing")
        if found != (self.config["version"], self.config["build"]):
            raise Stop("refused-version")

    def renew(self, force):
        if not force and self.left() > DUE:
            raise Stop("not-due")
        app, expiry = self.stage()
        urgent = self.left() <= WARN
        if urgent:
            self.notify("waiting-locked")
        self.wait_for_unlock(600 if urgent else 120)
        self.confirm_installed()
        if self.left() > IN_USE_WAIT and self.tools.running(self.config["device"]):
            raise Stop("waiting-in-use")
        if not self.tools.install(self.config["device"], app):
            raise Stop("failed-install")
        try:
            self.confirm_installed()
        except Stop:
            raise Stop("failed-unverified")
        self.state["expiry"] = expiry.isoformat()
        self.state["renewed"] = self.tools.now().isoformat()
        shutil.rmtree(app.parent, ignore_errors=True)
        return "renewed"

    def notify(self, outcome):
        last = self.state.get("notified", {}).get(outcome)
        if last and self.tools.now() - datetime.fromisoformat(last) < NOTIFY_EVERY:
            return
        self.state.setdefault("notified", {})[outcome] = self.tools.now().isoformat()
        self.save()
        self.tools.notify(MESSAGES[outcome])

    def run(self, force=False):
        try:
            outcome = self.renew(force)
        except Stop as stop:
            outcome = stop.outcome
        except Exception:
            outcome = "failed-error"
        self.state["outcome"], self.state["attempted"] = outcome, self.tools.now().isoformat()
        self.save()
        problem = outcome.startswith(("refused", "failed"))
        if (
            problem
            or outcome == "renewed"
            or (outcome.startswith("waiting") and self.left() <= WARN)
        ):
            self.notify(outcome)
        return outcome


# Owner commands


def setup(repo, commit, app, device, home, tools):
    """Record the installed copy: its source, version, identity and phone."""
    entitlements = tools.signed(app)
    profile = tools.profile(app / "embedded.mobileprovision")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if entitlements is None or info["CFBundleIdentifier"] != BUNDLE:
        raise SystemExit("Not a signed Pulse Personal app.")
    if device["udid"] not in profile["ProvisionedDevices"]:
        raise SystemExit("The app is not signed for that iPhone.")
    commit = subprocess.check_output(
        ["/usr/bin/git", "-C", str(repo), "rev-parse", commit + "^{commit}"], text=True
    ).strip()
    home.mkdir(parents=True, exist_ok=True)
    home.chmod(0o700)
    snapshot = home / "source.tar"
    with open(snapshot, "wb") as stream:
        subprocess.check_call(
            ["/usr/bin/git", "-C", str(repo), "archive", commit, "apps", "modules"], stdout=stream
        )
    snapshot.chmod(0o600)
    shutil.rmtree(home / "staged", ignore_errors=True)
    write_private(home / "renew.py", Path(__file__).read_text())
    write_private(
        home / "config.json",
        json.dumps(
            {
                "application": entitlements["application-identifier"],
                "build": info["CFBundleVersion"],
                "commit": commit,
                "device": device["identifier"],
                "snapshot": digest(snapshot),
                "team": entitlements["com.apple.developer.team-identifier"],
                "udid": device["udid"],
                "version": info["CFBundleShortVersionString"],
            },
            indent=2,
            sort_keys=True,
        ),
    )
    write_private(
        home / "state.json",
        json.dumps(
            {"expiry": utc(profile["ExpirationDate"]).isoformat(), "outcome": "not-due"},
            indent=2,
            sort_keys=True,
        ),
    )


def paired_iphone():
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "devices.json"
        subprocess.check_call(
            ["/usr/bin/xcrun", "devicectl", "list", "devices", "--json-output", str(out)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        devices = [
            item
            for item in json.loads(out.read_text())["result"]["devices"]
            if item["hardwareProperties"].get("deviceType") == "iPhone"
        ]
    if len(devices) != 1:
        raise SystemExit("Exactly one paired iPhone is needed.")
    return {
        "identifier": devices[0]["identifier"],
        "udid": devices[0]["hardwareProperties"]["udid"],
    }


def agent(home):
    return plistlib.dumps(
        {
            "Label": LABEL,
            "ProgramArguments": ["/usr/bin/python3", "-I", str(home / "renew.py"), "run"],
            "StartInterval": INTERVAL,
            "RunAtLoad": True,
            "ProcessType": "Background",
            "LowPriorityIO": True,
            "StandardOutPath": "/dev/null",
            "StandardErrorPath": "/dev/null",
        }
    )


def status(home, tools):
    renewal = Renewal(home, tools)
    left = renewal.left()
    print("Pulse Personal %s (%s)" % (renewal.config["version"], renewal.config["build"]))
    print(
        "Signing expires: %s (%.1f days)"
        % (renewal.expiry.astimezone().strftime("%Y-%m-%d %H:%M"), left / timedelta(days=1))
    )
    print("Last result: " + MESSAGES[renewal.state["outcome"]])
    print("Last attempt: " + renewal.state.get("attempted", "none"))
    print("Automatic: " + ("on" if AGENT.exists() else "off"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    record = commands.add_parser("setup", help="record the installed copy")
    record.add_argument(
        "--app", type=Path, required=True, help="the signed .app that was installed"
    )
    record.add_argument("--commit", required=True, help="the commit it was built from")
    once = commands.add_parser("run", help="renew when due")
    once.add_argument("--now", action="store_true", help="renew even when not due")
    commands.add_parser("status", help="show the expiry and the last result")
    commands.add_parser("enable", help="run automatically on this Mac")
    commands.add_parser("disable", help="stop running automatically")
    options = parser.parse_args()
    tools = Tools()
    if options.command == "setup":
        setup(
            Path(__file__).resolve().parents[3],
            options.commit,
            options.app.resolve(),
            paired_iphone(),
            HOME,
            tools,
        )
    if options.command in ("setup", "status"):
        return status(HOME, tools)
    if options.command == "enable":
        AGENT.parent.mkdir(parents=True, exist_ok=True)
        AGENT.write_bytes(agent(HOME))
        return subprocess.check_call(
            ["/bin/launchctl", "bootstrap", "gui/%d" % os.getuid(), str(AGENT)]
        )
    if options.command == "disable":
        subprocess.call(["/bin/launchctl", "bootout", "gui/%d/%s" % (os.getuid(), LABEL)])
        if AGENT.exists():
            AGENT.unlink()
        return 0
    with open(HOME / "lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return 0  # another run is active
        outcome = Renewal(HOME, tools).run(force=options.now)
    print(MESSAGES[outcome])
    return 1 if outcome.startswith(("refused", "failed")) else 0


if __name__ == "__main__":
    sys.exit(main())
