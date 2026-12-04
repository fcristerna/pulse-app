"""Copy the read-only Pulse snapshot from the owner's iPhone to this Mac.

It only copies from the phone through Xcode's device service and never writes to it. A copy is
accepted only when every store matches its size, digest and schema.
"""
import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import quote

BUNDLE = "org.pulseproject.personal"
LABEL = "org.pulseproject.replica"
HOME = Path.home() / "Library/Application Support/Pulse Replica"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
REMOTE = "Library/Application Support/PulseReplica"
# Must match PersonalJournal.storeNames.
STORES = ["workouts.sqlite", "weight.sqlite", "morning.sqlite", "availability.sqlite", "classes.sqlite",
          "health-sync.sqlite", "metrics.sqlite"]
FORMAT = 1
KEPT = 2
INTERVAL = 900
NOTIFY_EVERY = timedelta(hours=6)
FOLDER = re.compile(r"^gen-(\d{6})$")

MESSAGES = {
    "copied": "This Mac has a new copy from the iPhone.",
    "current": "The copy on this Mac is up to date.",
    "waiting-unreachable": "The iPhone is not reachable. Bring it to the same Wi-Fi or connect it.",
    "waiting-locked": "Unlock the iPhone near this Mac to update the copy.",
    "missing": "Pulse on the iPhone has no copy for this Mac. Turn on Copy to my Mac in Data health.",
    "off": "Copy to my Mac is off on the iPhone, so the copy on this Mac was removed.",
    "refused-install": "The copy comes from another install of Pulse, so it was ignored. Pair again to accept it.",
    "refused-older": "The iPhone offered an older copy than this Mac has, so it was ignored.",
    "refused-format": "The copy uses a format this Mac does not know. Update Pulse for Mac.",
    "refused-check": "The copy did not pass its checks, so this Mac kept the previous one.",
    "refused-filevault": "FileVault is off on this Mac, so nothing was copied.",
    "failed-copy": "The copy from the iPhone was interrupted. It starts over at the next check.",
    "failed-error": "The copy stopped unexpectedly. This Mac kept the previous one.",
}


class Stop(Exception):
    def __init__(self, outcome):
        super().__init__(outcome)
        self.outcome = outcome


class Tools:
    """Every contact with the phone, the disk settings and the screen goes through here."""

    def call(self, *command, timeout=120):
        try:
            done = subprocess.run([str(part) for part in command], stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=timeout)
            return done.returncode, done.stdout.decode(errors="replace")
        except (subprocess.TimeoutExpired, OSError):
            return 1, ""

    def lock_state(self, device):
        code, text = self.call("/usr/bin/xcrun", "devicectl", "device", "info", "lockState", "--device", device)
        if code == 0 and "passcodeRequired: false" in text:
            return "unlocked"
        return "locked" if code == 0 and "passcodeRequired: true" in text else "unreachable"

    def fetch(self, device, source, destination):
        """Copies one file from Pulse's folder on the phone. The device service only reads."""
        code, _ = self.call("/usr/bin/xcrun", "devicectl", "device", "copy", "from", "--device", device,
                            "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE,
                            "--source", source, "--destination", destination, timeout=300)
        return code == 0 and Path(destination).is_file()

    def filevault(self):
        code, text = self.call("/usr/bin/fdesetup", "isactive")
        return code == 0 and text.strip() == "true"

    def exclude_from_backup(self, path):
        self.call("/usr/bin/tmutil", "addexclusion", path)

    def notify(self, message):
        self.call("/usr/bin/osascript", "-e", 'display notification "%s" with title "Pulse for Mac"' % message)

    def now(self):
        return datetime.now(timezone.utc)


class Simulator(Tools):
    """The same contract against a simulator's app folder, for checks with generated data."""

    def __init__(self, udid):
        self.udid = udid

    def lock_state(self, device):
        return "unlocked"

    def fetch(self, device, source, destination):
        code, text = self.call("/usr/bin/xcrun", "simctl", "get_app_container", self.udid, BUNDLE, "data")
        origin = Path(text.strip()) / source
        if code != 0 or not origin.is_file():
            return False
        shutil.copyfile(origin, destination)
        return True


def write_private(path, text):
    temporary = path.with_name(path.name + ".new")
    handle = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(handle, "w") as stream:
        stream.write(text)
    os.replace(temporary, path)


def digest(path):
    hasher = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            hasher.update(chunk)
    return hasher.hexdigest()


def store_identity(path):
    """(application_id, user_version) of an intact SQLite file, or None."""
    try:
        database = sqlite3.connect("file:%s?mode=ro&immutable=1" % quote(str(path)), uri=True)
        try:
            if database.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                return None
            return (database.execute("PRAGMA application_id").fetchone()[0],
                    database.execute("PRAGMA user_version").fetchone()[0])
        finally:
            database.close()
    except sqlite3.Error:
        return None


class Replica:
    def __init__(self, home, tools):
        self.home, self.tools = home, tools
        self.data = home / "data.noindex"
        self.config = json.loads((home / "config.json").read_text())
        state = home / "state.json"
        self.state = json.loads(state.read_text()) if state.exists() else {}

    def save(self):
        write_private(self.home / "state.json", json.dumps(self.state, indent=2, sort_keys=True))

    def current(self):
        pointer = self.data / "current.json"
        return json.loads(pointer.read_text()) if pointer.exists() else None

    # Phone

    def manifest(self, staging):
        lock = self.tools.lock_state(self.config["device"])
        if lock != "unlocked":
            raise Stop("waiting-locked" if lock == "locked" else "waiting-unreachable")
        target = staging / "manifest.json"
        if not self.tools.fetch(self.config["device"], REMOTE + "/manifest.json", str(target)):
            raise Stop("missing")
        try:
            manifest = json.loads(target.read_text())
        except (ValueError, OSError):
            raise Stop("refused-check")
        if manifest.get("format") != FORMAT:
            raise Stop("refused-format")
        if manifest.get("install") != self.config["install"]:
            raise Stop("refused-install")
        return manifest

    def check_manifest(self, manifest):
        stores = manifest.get("stores")
        match = FOLDER.match(manifest.get("folder") or "")
        ok = (manifest.get("enabled") is True and isinstance(stores, list) and match is not None
              and int(match.group(1)) == manifest.get("generation")
              and [entry.get("name") for entry in stores] == STORES
              and all(isinstance(entry.get("bytes"), int) and entry["bytes"] > 0
                      and re.fullmatch(r"[0-9a-f]{64}", str(entry.get("sha256"))) for entry in stores))
        if not ok:
            raise Stop("refused-check")

    def copy(self):
        self.data.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.tools.exclude_from_backup(str(self.data))
        staging = Path(tempfile.mkdtemp(prefix=".incoming-", dir=self.data))
        try:
            manifest = self.manifest(staging)
            current = self.current()
            if manifest.get("enabled") is False:
                self.remove_copy()
                return "off"
            self.check_manifest(manifest)
            if current is not None:
                if manifest["generation"] == current["generation"]:
                    return "current"
                if manifest["generation"] < current["generation"]:
                    raise Stop("refused-older")
            for entry in manifest["stores"]:
                target = staging / entry["name"]
                if not self.tools.fetch(self.config["device"], "%s/%s/%s" % (REMOTE, manifest["folder"], entry["name"]),
                                        str(target)):
                    raise Stop("failed-copy")
                # The digest covers the size too, so the size is not compared on its own.
                if (digest(target) != entry["sha256"]
                        or store_identity(target) != (entry["applicationID"], entry["userVersion"])):
                    raise Stop("refused-check")
            for path in staging.iterdir():
                path.chmod(0o400)
            folder = self.data / manifest["folder"]
            if folder.exists():
                shutil.rmtree(folder)
            staging.rename(folder)
            staging = None
            copied = self.tools.now().replace(microsecond=0).isoformat()
            write_private(self.data / "current.json", json.dumps({
                "folder": manifest["folder"], "generation": manifest["generation"], "copied": copied,
                "created": manifest["createdAt"], "app": manifest["app"], "namespace": manifest["namespace"],
                "timeZone": manifest["timeZone"], "stores": STORES}, indent=2, sort_keys=True))
            self.prune(manifest["folder"])
            self.state["copied"] = copied
            return "copied"
        finally:
            if staging is not None:
                shutil.rmtree(staging, ignore_errors=True)

    def prune(self, newest):
        generations = sorted(path.name for path in self.data.iterdir() if FOLDER.match(path.name))
        keep = set(generations[-KEPT:]) | {newest}
        for name in generations:
            if name not in keep:
                self.discard(self.data / name)

    @staticmethod
    def discard(folder):
        for path in folder.iterdir():
            path.chmod(0o600)
        folder.chmod(0o700)
        shutil.rmtree(folder)

    def remove_copy(self):
        """Removes the accepted copies and the working copy Pulse for Mac opened."""
        shutil.rmtree(self.home / "open.noindex", ignore_errors=True)
        if self.data.exists():
            for path in list(self.data.iterdir()):
                if FOLDER.match(path.name):
                    self.discard(path)
                elif path.name == "current.json":
                    path.unlink()
        self.state.pop("copied", None)

    def notify(self, outcome):
        last = self.state.get("notified", {}).get(outcome)
        if last and self.tools.now() - datetime.fromisoformat(last) < NOTIFY_EVERY:
            return
        self.state.setdefault("notified", {})[outcome] = self.tools.now().isoformat()
        self.tools.notify(MESSAGES[outcome])

    def run(self):
        try:
            outcome = self.copy() if self.tools.filevault() else "refused-filevault"
        except Stop as stop:
            outcome = stop.outcome
        except Exception:
            outcome = "failed-error"
        self.state["outcome"], self.state["attempted"] = outcome, self.tools.now().isoformat()
        if outcome == "off" or outcome.startswith(("refused", "failed")):
            self.notify(outcome)
        self.save()
        return outcome


# Owner commands

def setup(home, device, tools):
    """Pair with the install of Pulse whose copy is on now."""
    home.mkdir(parents=True, exist_ok=True)
    home.chmod(0o700)
    with tempfile.TemporaryDirectory(dir=home) as folder:
        target = Path(folder) / "manifest.json"
        if tools.lock_state(device) != "unlocked" or not tools.fetch(device, REMOTE + "/manifest.json", str(target)):
            raise SystemExit("Unlock the iPhone and turn on Copy to my Mac in Pulse, then try again.")
        manifest = json.loads(target.read_text())
    if manifest.get("format") != FORMAT or manifest.get("enabled") is not True:
        raise SystemExit("Turn on Copy to my Mac in Pulse, then try again.")
    write_private(home / "replica.py", Path(__file__).read_text())
    write_private(home / "config.json", json.dumps({"device": device, "install": manifest["install"]},
                                                   indent=2, sort_keys=True))
    write_private(home / "state.json", json.dumps({"outcome": "missing"}, indent=2, sort_keys=True))


def scheduled(home, agent=AGENT):
    """True when this Mac's schedule runs the job of this home. Other homes, like checks, never touch it."""
    try:
        return plistlib.loads(agent.read_bytes())["ProgramArguments"][2] == str(home / "replica.py")
    except (OSError, KeyError, IndexError, TypeError, plistlib.InvalidFileException):
        return False


def unschedule(home, launchctl, agent=AGENT):
    if scheduled(home, agent):
        launchctl(["/bin/launchctl", "bootout", "gui/%d/%s" % (os.getuid(), LABEL)])
        agent.unlink()


def remove(home, launchctl, agent=AGENT):
    """Stops the schedule and removes the copy, its history and the pairing."""
    unschedule(home, launchctl, agent)
    if home.exists():
        data = home / "data.noindex"
        if data.exists():
            for path in data.iterdir():
                if path.is_dir() and FOLDER.match(path.name):
                    Replica.discard(path)
        shutil.rmtree(home)


def paired_iphone():
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "devices.json"
        subprocess.check_call(["/usr/bin/xcrun", "devicectl", "list", "devices", "--json-output", str(out)],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        devices = [item for item in json.loads(out.read_text())["result"]["devices"]
                   if item["hardwareProperties"].get("deviceType") == "iPhone"]
    if len(devices) != 1:
        raise SystemExit("Exactly one paired iPhone is needed.")
    return devices[0]["identifier"]


def agent(home):
    return plistlib.dumps({
        "Label": LABEL, "ProgramArguments": ["/usr/bin/python3", "-I", str(home / "replica.py"), "run"],
        "StartInterval": INTERVAL, "RunAtLoad": True, "ProcessType": "Background", "LowPriorityIO": True,
        "StandardOutPath": "/dev/null", "StandardErrorPath": "/dev/null"})


def status(home, tools):
    replica = Replica(home, tools)
    current = replica.current()
    if current:
        copied = datetime.fromisoformat(current["copied"]).astimezone().strftime("%Y-%m-%d %H:%M")
        print("Copy from Pulse %s, generation %d, copied %s" % (current["app"], current["generation"], copied))
    else:
        print("No copy on this Mac yet.")
    print("Last result: " + MESSAGES[replica.state["outcome"]])
    print("Last attempt: " + replica.state.get("attempted", "none"))
    print("Automatic: " + ("on" if scheduled(home) else "off"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, default=HOME, help=argparse.SUPPRESS)
    parser.add_argument("--simulator", help=argparse.SUPPRESS)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("setup", help="pair with Pulse on the iPhone")
    commands.add_parser("run", help="copy when the iPhone has a newer snapshot")
    commands.add_parser("status", help="show the copy and the last result")
    commands.add_parser("enable", help="run automatically on this Mac")
    commands.add_parser("disable", help="stop running automatically")
    commands.add_parser("remove", help="stop, and remove the copy and the pairing from this Mac")
    options = parser.parse_args()
    tools = Simulator(options.simulator) if options.simulator else Tools()
    home = options.home
    if options.command == "setup":
        setup(home, options.simulator or paired_iphone(), tools)
    if options.command in ("setup", "status"):
        return status(home, tools)
    if options.command == "enable":
        if options.simulator or home != HOME:
            raise SystemExit("Only the copy from the iPhone runs on a schedule.")
        unschedule(home, subprocess.call)
        AGENT.parent.mkdir(parents=True, exist_ok=True)
        AGENT.write_bytes(agent(home))
        return subprocess.check_call(["/bin/launchctl", "bootstrap", "gui/%d" % os.getuid(), str(AGENT)])
    if options.command == "disable":
        unschedule(home, subprocess.call)
        return 0
    if options.command == "remove":
        remove(home, subprocess.call)
        print("The copy, its history and the pairing were removed from this Mac.")
        return 0
    with open(home / "lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return 0  # another run is active
        outcome = Replica(home, tools).run()
    print(MESSAGES[outcome])
    return 1 if outcome.startswith(("refused", "failed")) else 0


if __name__ == "__main__":
    sys.exit(main())
