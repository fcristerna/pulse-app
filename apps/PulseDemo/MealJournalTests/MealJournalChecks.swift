import Darwin
import Foundation

private struct Failure: Error { let label: String; init(_ label: String) { self.label = label } }
private enum Fault: Error { case beforeCommit }
private func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try value() else { throw Failure(label) }
}
private func reject(_ code: String, _ operation: () async throws -> Void) async throws {
    do { try await operation(); throw Failure("accepted-invalid-" + code) } catch let error
        as WorkoutError
    { try check(error.code == code, "expected-" + code + "-got-" + error.code) }
}
private func meal(
    _ text: String = "Frijoles con arroz", slot: MealSlot = .lunch,
    time: String = "2035-02-19T12:00:00-07:00"
) throws -> MealEntry {
    try MealEntry(text: text, slot: slot, occurredAt: time, timeZone: "America/Mazatlan")
}
private let firstTime = "2035-02-20T07:00:00Z"
private let laterTime = "2035-02-21T07:00:00Z"
private let finalTime = "2035-02-22T07:00:00Z"
private func stopAtHook() throws -> Never {
    guard Darwin.kill(getpid(), SIGKILL) == 0 else { throw Failure("sigkill-send-failed") }
    // Do not race pending signal delivery with an immediate fallback exit.
    while true { _ = Darwin.pause() }
}

@main
private struct MealJournalChecks {
    static func record(_ store: MealJournalStore, id: String, text: String = "Frijoles con arroz")
        async throws -> MealReceipt
    {
        try await store.apply(
            .record(actionID: "sample." + id, entryID: id, entry: meal(text)), recordedAt: firstTime
        )
    }
    static func run(_ root: URL) async throws -> [String: Any] {
        var groups: [String] = []
        let raw = "  Tacos de frijol, cafe\u{0301}\nSin queso  "
        let exact = try meal(
            raw, slot: .dinner, time: "2035-02-19T23:59:59.999999999999999999-07:00")
        try check(exact.localDay == "2035-02-19", "fraction-rounded-across-local-day")
        try check(
            exact.occurredAtUTC == "2035-02-20T06:59:59.999999999999999999Z",
            "exact-utc-not-retained")
        let file = root.appendingPathComponent("journal.sqlite")
        let store = try MealJournalStore(file: file)
        let create = try MealCommand.record(
            actionID: "sample.create", entryID: "meal-one", entry: exact)
        let first = try await store.apply(create, recordedAt: firstTime)
        try check(first.revision == 1 && first.sequence == 1 && !first.replay, "first-receipt")
        let reopened = try MealJournalStore(file: file)
        let persisted = try await reopened.entry(id: "meal-one")
        try check(Data(persisted!.entry!.text.utf8) == Data(raw.utf8), "entered-text-bytes-changed")
        try check(persisted?.entry?.occurredAt == exact.occurredAt, "entered-time-spelling-changed")
        let replay = try await reopened.apply(create, recordedAt: "2030-01-01T00:00:00Z")
        try check(
            replay.replay && replay.recordedAt == first.recordedAt
                && replay.sequence == first.sequence, "reopen-receipt-replay")
        do {
            try await reject("meal-action-conflict") {
                _ = try await store.apply(
                    .record(actionID: "sample.create", entryID: "meal-one", entry: meal("changed")),
                    recordedAt: firstTime)
            }
        }
        groups.append("entered-language-text-and-exact-time-preserved-reopen-receipt-replay")

        let correction = try MealCommand.correct(
            actionID: "sample.correct", entryID: "meal-one", expectedRevision: 1,
            entry: meal("Sopa de verduras", slot: .dinner))
        let corrected = try await store.apply(correction, recordedAt: laterTime)
        try check(corrected.revision == 2, "correction-revision")
        try await reject("meal-stale-revision") {
            _ = try await store.apply(
                .correct(
                    actionID: "sample.stale", entryID: "meal-one", expectedRevision: 1,
                    entry: meal("stale")), recordedAt: laterTime)
        }
        let copied = try MealCommand.repeatEntry(
            actionID: "sample.repeat", entryID: "meal-copy", sourceEntryID: "meal-one",
            sourceRevision: 2, slot: .dinner, occurredAt: "2035-02-20T20:00:00-07:00",
            timeZone: "America/Mazatlan")
        _ = try await store.apply(copied, recordedAt: laterTime)
        let frequent = try await store.frequent()
        try check(
            frequent.first?.useCount == 2 && frequent.first?.source.id == "meal-copy",
            "frequent-exact-group-latest-source")
        let lineage = try await store.entry(id: "meal-copy")
        try check(
            lineage?.lineage?.sourceEntryID == "meal-one" && lineage?.lineage?.sourceRevision == 2,
            "repeat-lineage")
        _ = try await store.apply(
            .correct(
                actionID: "sample.source-change", entryID: "meal-one", expectedRevision: 2,
                entry: meal("Ensalada")), recordedAt: finalTime)
        try await reject("meal-stale-source") {
            _ = try await store.apply(
                .repeatEntry(
                    actionID: "sample.repeat-stale", entryID: "meal-stale",
                    sourceEntryID: "meal-one", sourceRevision: 2,
                    slot: .lunch, occurredAt: "2035-02-21T12:00:00-07:00",
                    timeZone: "America/Mazatlan"), recordedAt: finalTime)
        }
        let stableCopy = try await store.entry(id: "meal-copy")
        try check(
            stableCopy?.entry?.text == "Sopa de verduras"
                && stableCopy?.lineage?.sourceRevision == 2, "source-change-rewrote-copy")
        groups.append("versioned-correction-stale-source-and-frequent-repeat-lineage")

        let remove = try MealCommand.remove(
            actionID: "sample.remove", entryID: "meal-one", expectedRevision: 3)
        let removal = try await store.apply(remove, recordedAt: finalTime)
        let hidden = try await store.entry(id: "meal-one")
        let tombstone = try await store.entry(id: "meal-one", includeRemoved: true)
        try check(
            hidden == nil && tombstone?.isRemoved == true && tombstone?.entry == nil
                && removal.revision == 4, "terminal-removal")
        let originalReplay = try await store.apply(create, recordedAt: firstTime)
        let repeatedReplay = try await store.apply(copied, recordedAt: laterTime)
        try check(
            originalReplay.replay && repeatedReplay.replay,
            "old-receipts-do-not-require-live-source")
        let stillRemoved = try await store.entry(id: "meal-one")
        try check(stillRemoved == nil, "replay-resurrected-removed-meal")
        try await reject("meal-removed") {
            _ = try await store.apply(
                .record(actionID: "sample.resurrect", entryID: "meal-one", entry: meal()),
                recordedAt: finalTime)
        }
        try await reject("meal-removed") {
            _ = try await store.apply(
                .correct(
                    actionID: "sample.after-remove", entryID: "meal-one", expectedRevision: 4,
                    entry: meal()), recordedAt: finalTime)
        }
        try await reject("meal-repeat-unavailable") {
            _ = try await store.apply(
                .repeatEntry(
                    actionID: "sample.repeat-removed", entryID: "meal-removed-copy",
                    sourceEntryID: "meal-one", sourceRevision: 4,
                    slot: .lunch, occurredAt: "2035-02-21T12:00:00-07:00",
                    timeZone: "America/Mazatlan"), recordedAt: finalTime)
        }
        let history = try await store.history(entryID: "meal-one")
        try check(
            history.count == 4 && history[0].entry?.text == raw, "logical-removal-lost-history")
        groups.append("terminal-removal-retained-history-and-no-resurrection-on-retry")

        let active = try await store.entries(
            startUTC: "2035-02-21T03:00:00Z", endUTC: "2035-02-21T03:00:00.000000000000000001Z")
        try check(active.count == 1 && active[0].id == "meal-copy", "half-open-exact-event-window")
        let excluded = try await store.entries(
            startUTC: "2035-02-21T02:00:00Z", endUTC: "2035-02-21T03:00:00Z")
        try check(excluded.isEmpty, "exclusive-end-included")
        try await reject("meal-query-bound") {
            _ = try await store.history(entryID: "meal-one", limit: 3)
        }
        try await reject("meal-query-bound") { _ = try await store.frequent(limit: 0) }
        groups.append("half-open-physical-windows-and-complete-read-bounds")

        try await unicodeAndGuards(root)
        groups.append("opaque-unicode-identities-exact-text-groups-and-validation")
        try await rollback(root)
        groups.append("precommit-throw-rolls-back-head-revision-and-receipt")
        try await writerRaces(root)
        groups.append("independent-actor-writer-replay-and-stale-correction-races")
        try await scopeAndFrequentBound(root)
        groups.append("foreign-file-refusal-canary-preservation-and-frequency-bound")
        try await killedProcesses(root)
        groups.append("two-real-process-kills-reopen-and-lost-acknowledgement-replay")
        try await store.verifyIntegrity()
        try await reopened.verifyIntegrity()
        return [
            "status": "PASS", "groups": groups, "synthetic_only": true, "process_kills": 2,
            "actor_writer_races": 2, "nutrition_inference": false, "physical_erasure": false,
            "owner_data": false, "device_test": false,
        ]
    }

    static func unicodeAndGuards(_ root: URL) async throws {
        let store = try MealJournalStore(file: root.appendingPathComponent("unicode.sqlite"))
        _ = try await record(store, id: "caf\u{00e9}", text: "caf\u{00e9}")
        _ = try await record(store, id: "cafe\u{0301}", text: "cafe\u{0301}")
        let entries = try await store.entries(
            startUTC: "2035-02-19T00:00:00Z", endUTC: "2035-02-21T00:00:00Z")
        let groups = try await store.frequent()
        try check(
            entries.count == 2 && Set(entries.map { Data($0.id.utf8) }).count == 2,
            "unicode-source-identities-merged")
        try check(
            groups.count == 2 && groups.allSatisfy({ $0.useCount == 1 }),
            "unicode-text-normalized-or-merged")
        try await reject("meal-query-bound") {
            _ = try await store.entries(
                startUTC: "2035-02-19T00:00:00Z", endUTC: "2035-02-21T00:00:00Z", limit: 1)
        }
        try await reject("meal-text") { _ = try meal("  \n  ") }
        try await reject("meal-text") { _ = try meal(String(repeating: "x", count: 4097)) }
        try await reject("meal-zone") {
            _ = try MealEntry(
                text: "sample", slot: .snack, occurredAt: firstTime, timeZone: "not-a-zone")
        }
        try await reject("meal-offset") {
            _ = try MealEntry(
                text: "sample", slot: .breakfast, occurredAt: "2024-03-10T02:30:00-08:00",
                timeZone: "America/Los_Angeles")
        }
        let foldA = try MealEntry(
            text: "sample", slot: .breakfast, occurredAt: "2024-11-03T01:30:00-07:00",
            timeZone: "America/Los_Angeles")
        let foldB = try MealEntry(
            text: "sample", slot: .breakfast, occurredAt: "2024-11-03T01:30:00-08:00",
            timeZone: "America/Los_Angeles")
        try check(
            foldA.localDay == foldB.localDay && foldA.occurredAtUTC != foldB.occurredAtUTC,
            "explicit-fold-instants-collapsed")
        try await reject("meal-future-event") {
            _ = try await store.apply(
                .record(actionID: "future", entryID: "future", entry: meal(time: finalTime)),
                recordedAt: firstTime)
        }
        try await reject("meal-backdated-availability") {
            _ = try await store.apply(
                .record(actionID: "backdated", entryID: "backdated", entry: meal()),
                recordedAt: "2035-02-20T06:59:59.999999999999999999Z")
        }
        let command = try MealCommand.record(actionID: "wire", entryID: "wire", entry: meal())
        var wire =
            try JSONSerialization.jsonObject(with: MealCommand.encoder.encode(command))
            as! [String: Any]
        wire["calories"] = 700
        do {
            _ = try JSONDecoder().decode(
                MealCommand.self, from: JSONSerialization.data(withJSONObject: wire));
            throw Failure("extra-wire-field-accepted")
        } catch let error as WorkoutError { try check(error.code == "meal-format", "wire-error") }
        try await store.verifyIntegrity()
    }

    static func rollback(_ root: URL) async throws {
        let store = try MealJournalStore(file: root.appendingPathComponent("rollback.sqlite"))
        let cmd = try MealCommand.record(actionID: "rollback", entryID: "rollback", entry: meal())
        do {
            _ = try await store.apply(
                cmd, recordedAt: firstTime, beforeCommit: { throw Fault.beforeCommit });
            throw Failure("fault-did-not-throw")
        } catch Fault.beforeCommit {}
        let absent = try await store.entry(id: "rollback")
        let history = try await store.history(entryID: "rollback")
        try check(absent == nil && history.isEmpty, "rollback-left-partial-history")
        let receipt = try await store.apply(cmd, recordedAt: firstTime)
        try check(
            !receipt.replay && receipt.revision == 1 && receipt.sequence == 1,
            "rollback-left-receipt-or-sequence")
        try await store.verifyIntegrity()
    }

    static func writerRaces(_ root: URL) async throws {
        let file = root.appendingPathComponent("race.sqlite")
        let a = try MealJournalStore(file: file), b = try MealJournalStore(file: file)
        let command = try MealCommand.record(
            actionID: "race.shared", entryID: "race", entry: meal())
        async let first = a.apply(command, recordedAt: firstTime)
        async let second = b.apply(command, recordedAt: firstTime)
        let receipts = try await [first, second]
        try check(
            receipts.filter(\.replay).count == 1
                && receipts.allSatisfy({ $0.revision == 1 && $0.sequence == 1 }), "same-action-race"
        )
        let x = try MealCommand.correct(
            actionID: "race.x", entryID: "race", expectedRevision: 1, entry: meal("A"))
        let y = try MealCommand.correct(
            actionID: "race.y", entryID: "race", expectedRevision: 1, entry: meal("B"))
        let results = await withTaskGroup(of: String.self, returning: [String].self) { group in
            for (store, cmd) in [(a, x), (b, y)] {
                group.addTask {
                    do {
                        _ = try await store.apply(cmd, recordedAt: laterTime); return "saved"
                    } catch let error as WorkoutError { return error.code } catch {
                        return "unexpected"
                    }
                }
            }
            var values: [String] = []
            for await value in group { values.append(value) }
            return values.sorted()
        }
        try check(results == ["meal-stale-revision", "saved"], "stale-writer-race")
        let history = try await a.history(entryID: "race")
        try check(history.count == 2, "race-created-extra-revision")
        try await a.verifyIntegrity()
    }

    static func scopeAndFrequentBound(_ root: URL) async throws {
        let foreign = root.appendingPathComponent("foreign.sqlite")
        do {
            let db = try SQLiteDatabase(file: foreign);
            try db.execute(
                "CREATE TABLE outside(value TEXT); INSERT INTO outside VALUES('synthetic'); PRAGMA application_id=1234;"
            )
        }
        let before = try Data(contentsOf: foreign)
        try await reject("meal-schema") { _ = try MealJournalStore(file: foreign) }
        try check(Data(contentsOf: foreign) == before, "foreign-source-mutated")
        let store = try MealJournalStore(
            file: root.appendingPathComponent("frequency-bound.sqlite"))
        for i in 0...1000 {
            _ = try await record(store, id: "bounded-\(i)", text: "Same exact entry")
        }
        try await reject("meal-query-bound") { _ = try await store.frequent() }
        _ = try await store.apply(
            .remove(actionID: "bounded-remove", entryID: "bounded-1000", expectedRevision: 1),
            recordedAt: laterTime)
        let frequent = try await store.frequent()
        try check(
            frequent.count == 1 && frequent[0].useCount == 1000, "frequency-bound-or-removal-count")
        try await store.verifyIntegrity()
    }

    static func killedProcesses(_ root: URL) async throws {
        for phase in ["before", "after"] {
            let file = root.appendingPathComponent("kill-" + phase + ".sqlite")
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--kill-" + phase, file.path]
            let output = Pipe()
            child.standardOutput = output; child.standardError = FileHandle.nullDevice
            try child.run(); child.waitUntilExit()
            let text = String(
                decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            try check(
                child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                "real-process-kill-hook-\(child.terminationReason.rawValue)-\(child.terminationStatus)-"
                    + text)
            let reopened = try MealJournalStore(file: file)
            let existing = try await reopened.entry(id: "crash")
            try check((existing != nil) == (phase == "after"), "kill-atomic-publication")
            let cmd = try MealCommand.record(
                actionID: "sample.crash", entryID: "crash", entry: meal())
            let receipt = try await reopened.apply(cmd, recordedAt: firstTime)
            try check(
                receipt.replay == (phase == "after") && receipt.revision == 1
                    && receipt.sequence == 1, "kill-replay-lost-ack")
            let revisions = try await reopened.history(entryID: "crash")
            try check(revisions.count == 1, "kill-duplicated-history")
            try await reopened.verifyIntegrity()
        }
    }

    static func main() async {
        do {
            guard CommandLine.arguments.count == 3 else { throw Failure("closed-test-arguments") }
            let mode = CommandLine.arguments[1],
                location = URL(fileURLWithPath: CommandLine.arguments[2])
            let root = mode == "--all" ? location : location.deletingLastPathComponent()
            guard root.lastPathComponent.hasPrefix(".meal-native-"),
                root.path == root.resolvingSymlinksInPath().path
            else { throw Failure("not-disposable-synthetic-scope") }
            if mode == "--kill-before" || mode == "--kill-after" {
                let store = try MealJournalStore(file: location)
                let cmd = try MealCommand.record(
                    actionID: "sample.crash", entryID: "crash", entry: meal())
                if mode == "--kill-before" {
                    _ = try await store.apply(
                        cmd, recordedAt: firstTime, beforeCommit: { try stopAtHook() })
                } else {
                    _ = try await store.apply(cmd, recordedAt: firstTime)
                    try stopAtHook()
                }
                throw Failure("child-did-not-stop")
            }
            guard mode == "--all" else { throw Failure("unknown-test-mode") }
            let result = try await run(root)
            print(
                String(
                    decoding: try JSONSerialization.data(
                        withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
        } catch let error as Failure {
            print("FAIL " + error.label); Darwin.exit(1)
        } catch let error as WorkoutError {
            print("FAIL " + error.code); Darwin.exit(1)
        } catch {
            print("FAIL unexpected-native-error"); Darwin.exit(1)
        }
    }
}
