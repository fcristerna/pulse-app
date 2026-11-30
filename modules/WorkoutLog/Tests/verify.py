#!/usr/bin/env python3
"""Independent black-box acceptance checks for the synthetic WorkoutLog CLI.

Python 3.9 standard library only. No application modules are imported. Every
ordinary command starts a fresh process; all databases live in TemporaryDirectory.
"""

import argparse
from copy import deepcopy
from datetime import datetime
import json
import os
from pathlib import Path
import selectors
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time


TIMEOUT = 12


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def instant(value):
    require(isinstance(value, str), "timestamp must be a string")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    require(
        parsed.tzinfo is not None and parsed.utcoffset() is not None,
        "timestamp must preserve an explicit offset",
    )
    return parsed


def payload(**changes):
    result = {
        "activity": "strength",
        "startedAt": "2035-02-15T09:00:00-07:00",
        "durationMinutes": None,
        "exercises": [{"name": "Dumbbell row", "loadKg": None, "reps": None}],
        "feeling": None,
    }
    result.update(changes)
    return result


def save(command_id="create-manual", session_id="manual-one", **changes):
    return {
        "kind": "save-manual",
        "commandId": command_id,
        "sessionId": session_id,
        "payload": payload(**changes),
    }


def correction(command_id, session_id, revision, details):
    return {
        "kind": "correct",
        "commandId": command_id,
        "sessionId": session_id,
        "expectedRevision": revision,
        "payload": details,
    }


def observation(**changes):
    result = {
        "source": "apple-watch",
        "externalId": "synthetic-watch-one",
        "activity": "strength",
        "startedAt": "2035-02-16T10:00:00-07:00",
        "durationMinutes": 75,
    }
    result.update(changes)
    return result


def receive(command_id="receive-watch", session_id="watch-one", sample=None):
    return {
        "kind": "receive",
        "commandId": command_id,
        "sessionId": session_id,
        "observation": sample if sample is not None else observation(),
    }


def read_json(stdout, label):
    try:
        value = json.loads(stdout.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as error:
        raise AssertionError(
            "{} did not return one JSON document: {!r}".format(label, stdout[:1000])
        ) from error
    require(isinstance(value, dict), "{} must return a JSON object".format(label))
    return value


def find_entry(view, session_id, section=None):
    sections = [section] if section else ["history", "inbox"]
    matches = [entry for name in sections for entry in view[name] if entry.get("id") == session_id]
    require(
        len(matches) == 1,
        "expected exactly one {} entry for {}".format(section or "log", session_id),
    )
    return matches[0]


def assert_optional_unknowns(revision):
    require(revision.get("durationMinutes") is None, "unknown duration became a measured value")
    require(revision.get("feeling") is None, "unknown feeling became a supplied feeling")
    exercises = revision.get("exercises")
    require(
        isinstance(exercises, list) and len(exercises) == 1, "manual exercise was not preserved"
    )
    require(exercises[0].get("name") == "Dumbbell row", "exercise name changed")
    require(exercises[0].get("loadKg") is None, "unknown load became zero or another value")
    require(exercises[0].get("reps") is None, "unknown repetitions became zero or another value")


def assert_watch_summary(entry, original):
    require(entry.get("observation") == original, "original Watch observation changed")
    revision = entry["revision"]
    require(revision["activity"] == original["activity"], "Watch activity summary changed")
    require(
        instant(revision["startedAt"]) == instant(original["startedAt"]),
        "Watch start instant changed",
    )
    require(
        revision.get("durationMinutes") == original["durationMinutes"],
        "Watch duration summary changed",
    )


class CLI:
    def __init__(self, binary, database):
        self.binary = binary
        self.database = str(database)

    def arguments(self, *arguments):
        return [self.binary, self.database] + list(arguments)

    def call(self, *arguments, command=None):
        encoded = None if command is None else json.dumps(command, allow_nan=False).encode("utf-8")
        result = subprocess.run(
            self.arguments(*arguments),
            input=encoded,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=TIMEOUT,
        )
        value = read_json(result.stdout, " ".join(arguments))
        require(
            result.returncode in (0, 1),
            "unexpected CLI exit {}: {}".format(
                result.returncode, result.stderr.decode("utf-8", "replace")[:1000]
            ),
        )
        return result.returncode, value

    def apply(self, command, expected_error=None):
        code, value = self.call("apply", command=command)
        if expected_error is not None:
            require(code == 1 and value.get("ok") is False, "a rejected command was acknowledged")
            error = value.get("error", {})
            require(
                isinstance(error.get("code"), str) and bool(error["code"]),
                "failure has no error code",
            )
            require(isinstance(error.get("message"), str), "failure has no error message")
            if expected_error != "any":
                require(
                    error["code"] == expected_error,
                    "expected {}, received {}".format(expected_error, error["code"]),
                )
        else:
            require(code == 0 and value.get("ok") is True, "valid command failed: {}".format(value))
            require(
                value.get("sessionId") == command["sessionId"],
                "unexpected success identity for a command without a source-identity alias",
            )
            self.validate_receipt(value)
        return value

    @staticmethod
    def validate_receipt(value):
        require(
            type(value.get("revision")) is int and value["revision"] > 0,
            "success revision must be a positive integer",
        )
        require(
            isinstance(value.get("replay"), bool), "success must identify whether it is a replay"
        )

    def receive_alias(self, command, existing_id):
        code, value = self.call("apply", command=command)
        require(
            code == 0 and value.get("ok") is True,
            "matching source identity was rejected: {}".format(value),
        )
        require(
            value.get("sessionId") == existing_id, "source retry created another logical session"
        )
        self.validate_receipt(value)
        return value

    def view(self):
        code, value = self.call("history")
        require(code == 0, "history could not reopen the database")
        require(
            isinstance(value.get("history"), list) and isinstance(value.get("inbox"), list),
            "history has an invalid projection shape",
        )
        return value

    def revisions(self, session_id):
        code, value = self.call("revisions", session_id)
        require(
            code == 0 and isinstance(value.get("revisions"), list),
            "revision history could not be read",
        )
        return value["revisions"]

    def check(self):
        code, value = self.call("check")
        require(
            code == 0 and value.get("ok") is True, "database integrity/foreign-key check failed"
        )


class Acceptance:
    def __init__(self, binary, scratch):
        self.binary = binary
        self.scratch = Path(scratch)
        self.results = []
        self.kills = 0

    def run(self, name, function):
        cli = CLI(self.binary, self.scratch / (name + ".sqlite"))
        started = time.monotonic()
        try:
            details = function(cli) or {}
            result = {"name": name, "status": "PASS", "details": details}
        except Exception as error:
            result = {"name": name, "status": "FAIL", "error": str(error)}
        result["elapsed_seconds"] = round(time.monotonic() - started, 4)
        self.results.append(result)
        print("{} {}".format(result["status"], name), flush=True)

    def fresh_reopen(self, cli):
        require(
            cli.view() == {"history": [], "inbox": []},
            "a fresh database contains unsupplied sample data",
        )
        item = save()
        receipt = cli.apply(item)
        require(receipt["replay"] is False, "first manual command was labeled a replay")
        first = cli.view()
        require(
            len(first["history"]) == 1 and not first["inbox"],
            "manual creation changed the wrong collection",
        )
        entry = find_entry(first, "manual-one", "history")
        require(entry["origin"] == "manual", "manual origin changed")
        require(
            entry.get("observation") is None, "manual data acquired a fabricated device observation"
        )
        require(entry["revision"]["phase"] == "saved", "manual creation was not saved")
        require(entry["revision"]["action"] == "create", "manual create action was lost")
        assert_optional_unknowns(entry["revision"])
        require(cli.view() == first, "reopening changed the saved projection")
        revisions = cli.revisions("manual-one")
        require(len(revisions) == 1, "manual create produced multiple revisions")
        cli.check()

    def command_replay(self, cli):
        item = save()
        original = cli.apply(item)
        before = cli.view()
        replay = cli.apply(deepcopy(item))
        require(replay["replay"] is True, "exact command retry was not recognized")
        require(replay["revision"] == original["revision"], "retry changed its receipt revision")
        require(
            cli.view() == before and len(cli.revisions("manual-one")) == 1,
            "command retry repeated its effect",
        )

    def correction_history(self, cli):
        created = cli.apply(save())
        old_revisions = cli.revisions("manual-one")
        details = payload(
            durationMinutes=90,
            feeling="hard",
            exercises=[{"name": "Dumbbell row", "loadKg": 0, "reps": 8}],
        )
        change = correction("correct-manual", "manual-one", created["revision"], details)
        updated = cli.apply(change)
        require(
            updated["revision"] == created["revision"] + 1,
            "correction did not advance the same revision sequence",
        )
        revisions = cli.revisions("manual-one")
        require(
            len(revisions) == 2 and revisions[:-1] == old_revisions,
            "correction replaced or duplicated old revisions",
        )
        latest = find_entry(cli.view(), "manual-one", "history")["revision"]
        require(
            latest["action"] == "correct" and latest["version"] == updated["revision"],
            "correction is absent from the view",
        )
        require(
            latest["exercises"][0].get("name") == "Dumbbell row",
            "the corrected exercise name was lost",
        )
        require(latest["exercises"][0].get("loadKg") == 0, "an explicit zero load was lost")
        require(
            latest["exercises"][0].get("reps") == 8 and latest.get("feeling") == "hard",
            "corrected details were lost",
        )
        corrected = cli.view()
        require(len(corrected["history"]) == 1, "correction created another session identity")
        replay = cli.apply(change)
        require(
            replay["replay"] is True and replay["revision"] == updated["revision"],
            "retry did not return the acknowledged correction",
        )
        require(
            cli.view() == corrected and cli.revisions("manual-one") == revisions,
            "retry appended a duplicate session or revision",
        )
        cli.check()

    def rejected_changes(self, cli):
        item = save()
        first = cli.apply(item)
        before = cli.view()
        conflicting = deepcopy(item)
        conflicting["payload"]["feeling"] = "hard"
        cli.apply(conflicting, "command-conflict")
        require(cli.view() == before, "conflicting command changed stored work")
        cli.apply(
            correction(
                "correct-current", "manual-one", first["revision"], payload(feeling="steady")
            )
        )
        current = cli.view()
        current_revisions = cli.revisions("manual-one")
        cli.apply(
            correction("correct-stale", "manual-one", first["revision"], payload(feeling="easy")),
            "stale-revision",
        )
        require(
            cli.view() == current and cli.revisions("manual-one") == current_revisions,
            "stale correction caused partial work",
        )

    def receipt_after_later_change(self, cli):
        creation = save()
        first = cli.apply(creation)
        change = correction(
            "original-correction", "manual-one", first["revision"], payload(feeling="steady")
        )
        second = cli.apply(change)
        third = cli.apply(
            correction(
                "later-correction", "manual-one", second["revision"], payload(feeling="hard")
            )
        )
        before = cli.view()
        for old_command, expected in [(creation, first), (change, second)]:
            receipt = cli.apply(deepcopy(old_command))
            require(
                receipt["replay"] is True and receipt["revision"] == expected["revision"],
                "a durable receipt was recomputed from the latest revision",
            )
        require(
            cli.view() == before and len(cli.revisions("manual-one")) == 3,
            "replaying an older command reverted or appended later work",
        )
        require(
            find_entry(cli.view(), "manual-one")["revision"]["version"] == third["revision"],
            "current revision changed after an older replay",
        )

    def distinct_overlap(self, cli):
        cli.apply(save("create-a", "manual-a"))
        cli.apply(save("create-b", "manual-b"))
        view = cli.view()
        require(
            len(view["history"]) == 2 and not view["inbox"],
            "overlapping manual entries were merged",
        )
        for session_id in ["manual-a", "manual-b"]:
            require(len(cli.revisions(session_id)) == 1, "manual source identity was conflated")

    def exact_timestamp_order(self, cli):
        # The ID tie break intentionally disagrees with the true chronological order.
        # Do not parse these through Python datetime: its microsecond resolution would
        # erase precisely the difference this regression must preserve.
        cli.apply(
            save(
                "save-exact-earlier", "a-earlier", startedAt="2035-02-05T16:30:00.1234567891-07:00"
            )
        )
        cli.apply(
            save("save-exact-later", "z-later", startedAt="2035-02-05T16:30:00.1234567892-07:00")
        )
        view = cli.view()
        require(
            [entry["id"] for entry in view["history"]] == ["z-later", "a-earlier"],
            "history collapsed distinct supported instants into a floating-point tie",
        )
        require(not view["inbox"], "manual timestamp ordering created an inbox entry")

    def watch_identity(self, cli):
        raw = observation()
        cli.apply(receive(sample=raw))
        before = cli.view()
        require(
            len(before["inbox"]) == 1 and not before["history"],
            "new Watch observation is not awaiting review",
        )
        assert_watch_summary(find_entry(before, "watch-one", "inbox"), raw)
        cli.receive_alias(
            receive("watch-repeat", "different-proposed-id", deepcopy(raw)), "watch-one"
        )
        require(
            cli.view() == before and len(cli.revisions("watch-one")) == 1,
            "repeated Watch source created or revised a session",
        )
        equivalent = observation(startedAt="2035-02-16T17:00:00Z")
        cli.receive_alias(
            receive("watch-equivalent-offset", "another-proposed-id", equivalent), "watch-one"
        )
        require(cli.view() == before, "equivalent timestamp offsets changed the source observation")
        require(
            find_entry(cli.view(), "watch-one")["observation"]["startedAt"] == raw["startedAt"],
            "normalization overwrote the original observation timestamp string",
        )
        cli.apply(
            receive("watch-distinct", "watch-two", observation(externalId="synthetic-watch-two"))
        )
        require(
            len(cli.view()["inbox"]) == 2, "distinct Watch source identities were merged by overlap"
        )
        cli.apply(
            save(
                "manual-watch-overlap",
                "manual-overlap",
                startedAt=raw["startedAt"],
                durationMinutes=raw["durationMinutes"],
            )
        )
        require(
            len(cli.view()["history"]) == 1 and len(cli.view()["inbox"]) == 2,
            "manual overlap was treated as device identity",
        )

    def watch_conflict(self, cli):
        raw = observation()
        cli.apply(receive(sample=raw))
        before = cli.view()
        cli.apply(
            receive(
                "watch-conflicting-facts",
                "conflicting-proposed-id",
                observation(durationMinutes=76),
            ),
            "source-conflict",
        )
        require(
            cli.view() == before and len(cli.revisions("watch-one")) == 1,
            "conflicting Watch facts changed accepted source data",
        )

    def watch_review_and_correct(self, cli):
        raw = observation()
        first = cli.apply(receive(sample=raw))
        review = {
            "kind": "review",
            "commandId": "review-watch",
            "sessionId": "watch-one",
            "expectedRevision": first["revision"],
            "payload": {
                "exercises": [{"name": "Goblet squat", "loadKg": None, "reps": None}],
                "feeling": "steady",
            },
        }
        second = cli.apply(review)
        view = cli.view()
        require(
            not view["inbox"] and len(view["history"]) == 1,
            "review did not move the same Watch identity to history",
        )
        entry = find_entry(view, "watch-one", "history")
        assert_watch_summary(entry, raw)
        require(
            entry["revision"]["action"] == "review" and entry["revision"]["phase"] == "saved",
            "review revision was not saved",
        )
        require(
            entry["revision"]["exercises"][0].get("loadKg") is None
            and entry["revision"]["exercises"][0].get("reps") is None,
            "review invented optional strength quantities",
        )
        old_revisions = cli.revisions("watch-one")
        changed = {
            "exercises": [{"name": "Goblet squat", "loadKg": 12.5, "reps": 8}],
            "feeling": "hard",
        }
        third = cli.apply(correction("correct-watch", "watch-one", second["revision"], changed))
        revisions = cli.revisions("watch-one")
        require(
            len(revisions) == 3 and revisions[:-1] == old_revisions,
            "Watch correction replaced imported/review revisions",
        )
        entry = find_entry(cli.view(), "watch-one", "history")
        assert_watch_summary(entry, raw)
        require(
            entry["revision"]["exercises"] == changed["exercises"]
            and entry["revision"].get("feeling") == "hard",
            "Watch correction did not store user annotations",
        )
        require(
            entry["revision"]["version"] == third["revision"], "Watch correction version mismatch"
        )
        before_repeat = cli.view()
        cli.receive_alias(receive("watch-after-review", "new-proposed-id", raw), "watch-one")
        require(
            cli.view() == before_repeat and len(cli.revisions("watch-one")) == 3,
            "reimport after correction reset the saved session or duplicated revisions",
        )
        replay = cli.apply(deepcopy(review))
        require(
            replay["replay"] is True and replay["revision"] == second["revision"],
            "review replay was rejected as stale or returned a later receipt",
        )
        require(cli.view() == before_repeat, "review replay altered later corrections")
        cli.check()

    def invalid_inputs(self, cli):
        baseline = cli.view()
        variants = [
            ("missing-offset", {"startedAt": "2035-02-15T09:00:00"}),
            ("zero-duration", {"durationMinutes": 0}),
            ("blank-name", {"exercises": [{"name": "   ", "loadKg": None, "reps": None}]}),
            ("negative-load", {"exercises": [{"name": "Row", "loadKg": -1, "reps": None}]}),
            ("zero-reps", {"exercises": [{"name": "Row", "loadKg": None, "reps": 0}]}),
            ("fractional-reps", {"exercises": [{"name": "Row", "loadKg": None, "reps": 1.5}]}),
        ]
        for name, changes in variants:
            cli.apply(save("invalid-" + name, "bad-" + name, **changes), "any")
            require(cli.view() == baseline, "invalid {} left partial work".format(name))
        cli.check()
        return {"independent_invalid_inputs": len(variants)}

    def assert_unsupported_schema(self, cli):
        original = Path(cli.database).read_bytes()
        for arguments, item in [
            (('history',), None),
            (('apply',), save('schema-probe', 'must-not-exist')),
        ]:
            code, value = cli.call(*arguments, command=item)
            require(
                code == 1 and value.get('ok') is False,
                'unsupported database was opened as a valid log',
            )
            require(
                value.get('error', {}).get('code') == 'unsupported-schema',
                'unsupported database did not return unsupported-schema',
            )
            require(
                Path(cli.database).read_bytes() == original,
                'unsupported database bytes changed while checking or rejecting it',
            )

    def unrelated_sqlite(self, cli):
        connection = sqlite3.connect(cli.database)
        try:
            connection.execute(
                'CREATE TABLE unrelated_data (id INTEGER PRIMARY KEY, value TEXT NOT NULL)'
            )
            connection.execute(
                'INSERT INTO unrelated_data VALUES (?, ?)', (1, 'synthetic-unrelated-value')
            )
            connection.commit()
        finally:
            connection.close()
        self.assert_unsupported_schema(cli)
        connection = sqlite3.connect('file:' + cli.database + '?mode=ro', uri=True)
        try:
            require(
                connection.execute('SELECT value FROM unrelated_data WHERE id=1').fetchone()
                == ('synthetic-unrelated-value',),
                'unrelated SQLite content changed',
            )
        finally:
            connection.close()

    def future_schema(self, cli):
        cli.apply(save())
        cli.check()
        connection = sqlite3.connect(cli.database)
        try:
            connection.execute('PRAGMA user_version=2147483647')
            connection.commit()
        finally:
            connection.close()
        self.assert_unsupported_schema(cli)

    def competing_corrections(self, cli):
        first = cli.apply(save())
        commands = [
            correction(
                "race-a",
                "manual-one",
                first["revision"],
                payload(feeling="easy", durationMinutes=31),
            ),
            correction(
                "race-b",
                "manual-one",
                first["revision"],
                payload(feeling="hard", durationMinutes=32),
            ),
        ]
        processes = []
        outputs = []
        try:
            for item in commands:
                process = subprocess.Popen(
                    cli.arguments("apply"),
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                )
                processes.append(process)
            for process, item in zip(processes, commands):
                process.stdin.write(json.dumps(item).encode("utf-8"))
                process.stdin.close()
                process.stdin = None
            for process in processes:
                stdout, stderr = process.communicate(timeout=TIMEOUT)
                outputs.append((process.returncode, read_json(stdout, "competing correction")))
        finally:
            for process in processes:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=TIMEOUT)
        winners = [
            (index, value)
            for index, (code, value) in enumerate(outputs)
            if code == 0 and value.get("ok") is True
        ]
        losers = [(code, value) for code, value in outputs if value.get("ok") is False]
        require(
            len(winners) == 1 and len(losers) == 1,
            "competing corrections did not have exactly one accepted command",
        )
        require(
            losers[0][0] == 1 and losers[0][1].get("error", {}).get("code") == "stale-revision",
            "competing correction did not receive the agreed stale-revision result",
        )
        winner_index, winner = winners[0]
        require(
            winner["revision"] == first["revision"] + 1,
            "winning correction advanced the wrong version",
        )
        require(
            len(cli.revisions("manual-one")) == 2,
            "competing writers appended more than one correction",
        )
        entry = find_entry(cli.view(), "manual-one", "history")
        require(
            entry["revision"].get("feeling") == commands[winner_index]["payload"]["feeling"],
            "winner receipt and persisted annotation disagree",
        )
        require(
            entry["revision"].get("durationMinutes")
            == commands[winner_index]["payload"]["durationMinutes"],
            "competing writes mixed partial fields",
        )
        cli.check()

    def crash(self, cli, boundary, update):
        old_view = {"history": [], "inbox": []}
        old_revisions = []
        if update:
            first = cli.apply(save())
            old_view = cli.view()
            old_revisions = cli.revisions("manual-one")
            item = correction(
                "crashed-correction",
                "manual-one",
                first["revision"],
                payload(durationMinutes=85, feeling="hard"),
            )
            target_revision = first["revision"] + 1
        else:
            item = save("crashed-create", "manual-one")
            target_revision = 1
        process = subprocess.Popen(
            cli.arguments("apply", "--pause", boundary),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        marker = ("pulse-fault-ready " + boundary).encode("utf-8")
        selector = selectors.DefaultSelector()
        buffer = b""
        try:
            process.stdin.write(json.dumps(item).encode("utf-8"))
            process.stdin.close()
            process.stdin = None
            selector.register(process.stderr, selectors.EVENT_READ)
            deadline = time.monotonic() + TIMEOUT
            reached = False
            while time.monotonic() < deadline and not reached:
                events = selector.select(max(0, deadline - time.monotonic()))
                if not events:
                    break
                chunk = os.read(process.stderr.fileno(), 4096)
                if not chunk:
                    break
                buffer += chunk
                reached = marker in [line.rstrip(b"\r") for line in buffer.split(b"\n")[:-1]]
            require(
                reached,
                "process did not signal the named crash boundary: {!r}".format(buffer[:1000]),
            )
            process.kill()
            stdout, stderr = process.communicate(timeout=TIMEOUT)
            require(
                process.returncode == -signal.SIGKILL,
                "process did not actually terminate by SIGKILL",
            )
            self.kills += 1
            require(
                not stdout.strip(),
                "the paused operation returned an acknowledgment before the fault",
            )
        finally:
            selector.close()
            if process.poll() is None:
                process.kill()
                process.wait(timeout=TIMEOUT)
        reopened = cli.view()
        if boundary == "before-commit":
            require(reopened == old_view, "before-commit crash exposed partial work")
            if update:
                require(
                    cli.revisions("manual-one") == old_revisions,
                    "before-commit crash modified revision history",
                )
        else:
            entry = find_entry(reopened, "manual-one", "history")
            require(
                entry["revision"]["version"] == target_revision,
                "committed work was absent after process termination",
            )
            if update:
                require(
                    entry["revision"].get("feeling") == "hard"
                    and entry["revision"].get("durationMinutes") == 85,
                    "committed correction reopened as mixed or old fields",
                )
        cli.check()
        receipt = cli.apply(deepcopy(item))
        require(receipt["revision"] == target_revision, "retry returned the wrong durable revision")
        require(
            receipt["replay"] is (boundary == "after-commit"),
            "retry did not distinguish committed and rolled-back work",
        )
        require(
            len(cli.revisions("manual-one")) == (2 if update else 1),
            "crash retry duplicated a revision",
        )
        final = find_entry(cli.view(), "manual-one", "history")["revision"]
        require(final["version"] == target_revision, "retry lost the intended final version")
        if update:
            require(
                final.get("feeling") == "hard" and final.get("durationMinutes") == 85,
                "retry lost corrected fields",
            )
        else:
            assert_optional_unknowns(final)
        cli.check()
        return {
            "boundary": boundary,
            "operation": "correction" if update else "create",
            "actual_signal": "SIGKILL",
            "retry_replay": receipt["replay"],
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", help="Absolute path to the compiled synthetic pulse-log CLI")
    args = parser.parse_args()
    binary = Path(args.binary)
    if not binary.is_absolute() or not binary.is_file() or not os.access(str(binary), os.X_OK):
        parser.error("binary must be an existing executable absolute path")
    with tempfile.TemporaryDirectory(prefix="pulse-store-blackbox-") as scratch:
        suite = Acceptance(str(binary), scratch)
        checks = [
            ("fresh-save-and-reopen", suite.fresh_reopen),
            ("same-command-replay", suite.command_replay),
            ("correction-keeps-history", suite.correction_history),
            ("conflicting-and-stale-commands", suite.rejected_changes),
            ("original-receipt-after-later-change", suite.receipt_after_later_change),
            ("distinct-manual-overlap", suite.distinct_overlap),
            ("history-order-sub-double-precision", suite.exact_timestamp_order),
            ("watch-identity-and-equivalent-offsets", suite.watch_identity),
            ("watch-source-conflict", suite.watch_conflict),
            ("watch-review-and-detail-correction", suite.watch_review_and_correct),
            ("invalid-inputs-no-partial-work", suite.invalid_inputs),
            ("unrelated-sqlite-file-unchanged", suite.unrelated_sqlite),
            ("future-schema-rejected-unchanged", suite.future_schema),
            ("competing-corrections-one-winner", suite.competing_corrections),
        ]
        for name, function in checks:
            suite.run(name, function)
        for update in (False, True):
            for boundary in ("before-commit", "after-commit"):
                name = "crash-{}-{}".format("correction" if update else "create", boundary)
                suite.run(name, lambda cli, b=boundary, u=update: suite.crash(cli, b, u))
        failures = [result for result in suite.results if result["status"] != "PASS"]
        report = {
            "status": "FAIL" if failures else "PASS",
            "named_checks": len(suite.results),
            "passed": len(suite.results) - len(failures),
            "failed": len(failures),
            "actual_sigkill_runs": suite.kills,
            "results": suite.results,
            "limits": [
                "Synthetic black-box CLI checks only; no personal data, Apple capture, network or UI.",
                "Every ordinary command reopens through a separate process.",
                "Two competing corrections are a bounded concurrency case, not general concurrency certification.",
                "SIGKILL cases cover named local transaction boundaries, not power loss or disk failure.",
            ],
        }
        print(json.dumps(report, indent=2), flush=True)
        return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
