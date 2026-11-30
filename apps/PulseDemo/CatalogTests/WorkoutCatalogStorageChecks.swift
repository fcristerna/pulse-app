import Foundation

// Compile with LEGACY_FIXTURE_WRITER and the original v1 sources to produce an
// authentic v1 database. The normal build compiles only the new module sources.
// The portable SQL fixture's provenance and SHA-256 are pinned in the Python runner.
private enum LegacyFixture {
    static let commands = [
        #"{"kind":"save-manual","commandId":"legacy-save-manual","sessionId":"legacy-manual","payload":{"activity":"strength","startedAt":"2035-02-03T17:20:00-07:00","durationMinutes":60,"exercises":[{"name":"Goblet squat","loadKg":null,"reps":null},{"name":"Seated row","loadKg":25,"reps":8},{"name":"remo","loadKg":null,"reps":null}],"feeling":null}}"#,
        #"{"kind":"receive","commandId":"legacy-receive-watch","sessionId":"legacy-watch","observation":{"source":"apple-watch","externalId":"synthetic-legacy-watch-2035-02-05","activity":"strength","startedAt":"2035-02-05T17:20:00-07:00","durationMinutes":65}}"#,
        #"{"kind":"review","commandId":"legacy-review-watch","sessionId":"legacy-watch","expectedRevision":1,"payload":{"exercises":[{"name":"remo sentado en polea","loadKg":null,"reps":null}],"feeling":"steady"}}"#,
        #"{"kind":"correct","commandId":"legacy-correct-manual","sessionId":"legacy-manual","expectedRevision":1,"payload":{"activity":"strength","startedAt":"2035-02-03T17:20:00-07:00","durationMinutes":60,"exercises":[{"name":"Goblet squat","loadKg":12,"reps":10},{"name":"Seated row","loadKg":25,"reps":8},{"name":"remo","loadKg":null,"reps":null}],"feeling":"hard"}}"#,
    ]

    static func decode(_ raw: String) throws -> WorkoutCommand {
        try JSONDecoder().decode(WorkoutCommand.self, from: Data(raw.utf8))
    }
}

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw CheckFailure(description: message) }
}

private func reject(_ code: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch let error as WorkoutError {
        try check(error.code == code, "Expected \(code), got \(error.code)")
        return
    }
    throw CheckFailure(description: "Expected rejection: \(code)")
}

private func version(_ file: URL) throws -> Int {
    try SQLiteDatabase(file: file).rows("PRAGMA user_version") { $0.integer(0) }.first!
}

private func emit(_ value: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

#if LEGACY_FIXTURE_WRITER
    @main
    private struct LegacyFixtureWriter {
        static func main() throws {
            guard CommandLine.arguments.count >= 2 else {
                throw CheckFailure(description: "Missing writer mode")
            }
            if CommandLine.arguments[1] == "reject-identified-wire" {
                try reject("invalid-input") {
                    _ = try LegacyFixture.decode(
                        #"{"kind":"save-manual","commandId":"new","sessionId":"new","payload":{"activity":"strength","startedAt":"2035-02-03T17:20:00-07:00","exercises":[{"name":"Seated Cable Row","catalogId":"seated-cable-row"}]}}"#
                    )
                }
                try emit(["legacy_wire_rejects_catalog_id": true])
                return
            }
            guard CommandLine.arguments.count == 3 else {
                throw CheckFailure(description: "Missing database path")
            }
            let file = URL(fileURLWithPath: CommandLine.arguments[2])
            if CommandLine.arguments[1] == "reject-upgraded" {
                let upgraded = try version(file)
                try check(upgraded > 1, "The fixture must have been upgraded")
                try reject("unsupported-schema") { _ = try WorkoutStore(file: file) }
                try check(version(file) == upgraded, "An old reader must not downgrade the file")
                try emit(["legacy_reader_rejected_upgraded_schema": true])
                return
            }
            try check(CommandLine.arguments[1] == "create", "Unknown writer mode")
            let store = try WorkoutStore(file: file)
            for raw in LegacyFixture.commands { _ = try store.apply(LegacyFixture.decode(raw)) }
            try store.verifyIntegrity()
            try check(
                version(file) == 1, "Fixture writer must actually be the old v1 implementation")
            try emit([
                "created_by_original_v1": true, "user_version": 1,
                "legacy_commands": LegacyFixture.commands.count,
            ])
        }
    }
#else
    private struct LegacyBytes: Equatable {
        let revisions: [String: Data]
        let hashes: [String: Data]
        let observations: [String: Data]

        static func read(_ file: URL) throws -> LegacyBytes {
            let database = try SQLiteDatabase(file: file)
            let revisions = try database.rows("SELECT session_id, version, payload FROM revisions")
            {
                (try $0.text(0) + ":" + String($0.integer(1)), try $0.blob(2))
            }
            let hashes = try database.rows("SELECT id, command_hash FROM command_receipts") {
                (try $0.text(0), try $0.blob(1))
            }
            let observations = try database.rows(
                "SELECT id, observation FROM sessions WHERE observation IS NOT NULL"
            ) {
                (try $0.text(0), try $0.blob(1))
            }
            return LegacyBytes(
                revisions: Dictionary(uniqueKeysWithValues: revisions),
                hashes: Dictionary(uniqueKeysWithValues: hashes),
                observations: Dictionary(uniqueKeysWithValues: observations))
        }
    }

    @main
    private struct WorkoutCatalogStorageChecks {
        static func main() throws {
            guard CommandLine.arguments.count == 2 else {
                throw CheckFailure(description: "Supply a synthetic v1 database")
            }
            let file = URL(fileURLWithPath: CommandLine.arguments[1])
            try check(version(file) == 1, "Tests start with a real v1 fixture")
            let original = try LegacyBytes.read(file)
            try check(
                original.revisions.count == 4 && original.hashes.count == 4,
                "Expected original fixture rows")
            var passed: [String] = []

            // Migration must fail atomically on an invalid FK graph, without changing its schema version.
            let bad = file.appendingPathExtension("invalid-v1")
            try FileManager.default.copyItem(at: file, to: bad)
            let badDatabase = try SQLiteDatabase(file: bad)
            try badDatabase.execute("PRAGMA foreign_keys = OFF;")
            try badDatabase.run(
                "INSERT INTO command_receipts VALUES (?, ?, ?, ?, ?)",
                [
                    .text("dangling"), .blob(Data(repeating: 0, count: 32)), .text("missing"),
                    .integer(1), .real(0),
                ])
            try reject("invalid-state") { _ = try WorkoutStore(file: bad) }
            try check(version(bad) == 1, "Failed migration retains its original version")
            passed.append("invalid-v1-migration-rolls-back")

            let store = try WorkoutStore(file: file)
            try check(
                version(file) == WorkoutStore.currentSchemaVersion,
                "Migrate the original v1 schema to the current version")
            try check(
                LegacyBytes.read(file) == original,
                "Migration preserves every old payload/hash/observation byte")
            for raw in LegacyFixture.commands {
                let receipt = try store.apply(LegacyFixture.decode(raw))
                try check(
                    receipt.replay,
                    "All original command kinds replay against their original hashes")
            }
            try check(
                LegacyBytes.read(file) == original, "Replays make no additional historical records")
            passed.append("actual-v1-payload-and-hash-replay")

            for session in try store.log().history {
                try check(
                    session.revision.exercises.allSatisfy { $0.catalogID == nil },
                    "No historical-name backfill")
            }
            try check(
                try store.revisions(sessionId: "legacy-manual")[0].exercises.map(\.name)
                    == ["Goblet squat", "Seated row", "remo"], "Legacy wording remains unchanged")
            passed.append("spanish-and-ambiguous-history-stays-unidentified")

            // Explicit null is canonical absence, keeping the exact old nil-field fingerprint.
            let nullCatalog = LegacyFixture.commands[0].replacingOccurrences(
                of: "\"name\":\"Goblet squat\"",
                with: "\"name\":\"Goblet squat\",\"catalogId\":null")
            try check(
                store.apply(LegacyFixture.decode(nullCatalog)).replay,
                "Null catalog ID encodes like old absence")
            passed.append("nil-catalog-key-does-not-change-v1-fingerprint")

            let explicit = try WorkoutExercise(
                name: "remo sentado en polea", loadKg: nil, reps: nil, catalogID: "seated-cable-row"
            )
            let freeText = try WorkoutExercise(name: "Custom local movement", loadKg: 0, reps: 1)
            let save = try WorkoutCommand.saveManual(
                commandId: "identified-save", sessionId: "identified-manual",
                activity: .strength, startedAt: "2035-02-06T17:20:00-07:00",
                exercises: [explicit, freeText])
            let saved = try store.apply(save)
            try check(saved.revision == 1 && !saved.replay, "Identified save commits once")
            try check(store.apply(save).replay, "Unchanged identified retry reuses its receipt")
            let reopened = try WorkoutStore(file: file)
            let current = try reopened.revisions(sessionId: "identified-manual").last!
            try check(
                current.exercises[0].catalogID == "seated-cable-row", "Identity survives reopening")
            try check(
                current.exercises[0].name == explicit.name && current.exercises[0].loadKg == nil,
                "Identity does not translate names or fabricate quantities")
            try check(
                current.exercises[1].catalogID == nil && current.exercises[1].loadKg == 0,
                "Nil identity and zero load remain distinct")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let encoded =
                try JSONSerialization.jsonObject(with: encoder.encode(current.exercises))
                as! [[String: Any]]
            try check(
                encoded[0]["catalogId"] as? String == "seated-cable-row"
                    && encoded[1]["catalogId"] == nil,
                "Only present IDs use the catalogId wire key")
            passed.append("identified-save-reopen-and-retry")

            let retained = try WorkoutExercise(
                name: explicit.name, loadKg: 20, reps: 10, catalogID: explicit.catalogID)
            let correction = try WorkoutCommand.correctManual(
                commandId: "identified-correct", sessionId: "identified-manual",
                expectedRevision: 1, activity: .strength, startedAt: current.startedAt,
                exercises: [retained, freeText], feeling: .steady)
            _ = try reopened.apply(correction)
            try check(
                reopened.apply(correction).replay, "Correction retries do not append revisions")
            let revised = try reopened.revisions(sessionId: "identified-manual")
            try check(
                revised.count == 2
                    && revised.allSatisfy { $0.exercises[0].catalogID == "seated-cable-row" },
                "Explicit IDs survive full correction and previous revisions stay intact")
            passed.append("manual-correction-preserves-explicit-identity")

            let rawObservation = try reopened.log().history.first { $0.id == "legacy-watch" }!
                .observation!
            let watchCorrection = try WorkoutCommand.correctWatch(
                commandId: "identified-watch-correct", sessionId: "legacy-watch",
                expectedRevision: 2, exercises: [explicit], feeling: .hard)
            _ = try reopened.apply(watchCorrection)
            try check(reopened.apply(watchCorrection).replay, "Watch correction is retry-safe")
            let watch = try reopened.log().history.first { $0.id == "legacy-watch" }!
            try check(
                watch.revision.version == 3
                    && watch.revision.exercises[0].catalogID == explicit.catalogID
                    && watch.observation == rawObservation,
                "Watch identity details do not replace raw observation")
            passed.append("watch-correction-keeps-original-observation")

            let newObservation = try WatchObservation(
                externalId: "synthetic-identified-watch", activity: .strength,
                startedAt: "2035-02-07T17:20:00-07:00", durationMinutes: 65)
            _ = try reopened.apply(
                WorkoutCommand.receive(
                    commandId: "identified-watch-receive", sessionId: "identified-watch",
                    observation: newObservation))
            let newReview = try WorkoutCommand.review(
                commandId: "identified-watch-review", sessionId: "identified-watch",
                expectedRevision: 1, exercises: [explicit])
            _ = try reopened.apply(newReview)
            let newWatchCorrection = try WorkoutCommand.correctWatch(
                commandId: "new-watch-correct", sessionId: "identified-watch",
                expectedRevision: 2, exercises: [retained], feeling: .steady)
            _ = try reopened.apply(newWatchCorrection)
            let newWatch = try WorkoutStore(file: file).log().history.first {
                $0.id == "identified-watch"
            }!
            try check(
                newWatch.revision.version == 3
                    && newWatch.revision.exercises[0].catalogID == "seated-cable-row"
                    && newWatch.observation == newObservation,
                "New Watch review/correction persist identity with its unchanged summary")
            try check(
                reopened.apply(newReview).replay,
                "An already-reviewed ID-bearing command still replays after correction")
            passed.append("identified-watch-review-correction-and-reopen")

            let differentID = try WorkoutExercise(
                name: explicit.name, loadKg: nil, reps: nil, catalogID: "seated-lever-row")
            let conflict = try WorkoutCommand.saveManual(
                commandId: "identified-save", sessionId: "identified-manual",
                activity: .strength, startedAt: "2035-02-06T17:20:00-07:00",
                exercises: [differentID, freeText])
            try reject("command-conflict") { _ = try reopened.apply(conflict) }
            let removedID = try WorkoutExercise(name: explicit.name, loadKg: nil, reps: nil)
            let omittedConflict = try WorkoutCommand.saveManual(
                commandId: "identified-save", sessionId: "identified-manual",
                activity: .strength, startedAt: "2035-02-06T17:20:00-07:00",
                exercises: [removedID, freeText])
            try reject("command-conflict") { _ = try reopened.apply(omittedConflict) }
            let stale = try WorkoutCommand.correctManual(
                commandId: "identified-stale", sessionId: "identified-manual",
                expectedRevision: 1, activity: .strength, startedAt: current.startedAt,
                exercises: [retained])
            try reject("stale-revision") { _ = try reopened.apply(stale) }
            try check(
                reopened.revisions(sessionId: "identified-manual").count == 2,
                "Rejected conflicts do not append work")
            passed.append("identity-changes-conflict-under-reused-command")

            for id in [
                "", "Seated-Cable-Row", "seated--row", "-row", "row-", "row_name", "../row",
                "https://example.invalid/row", "séated-row", "row ", "row\n", "9-row",
                String(repeating: "a", count: 97),
            ] {
                try reject("invalid-input") {
                    _ = try WorkoutExercise(name: "Row", loadKg: nil, reps: nil, catalogID: id)
                }
            }
            let futureID = try WorkoutExercise(
                name: "Unchanged local wording", loadKg: nil, reps: nil,
                catalogID: "future-local-exercise")
            let futureBytes = try encoder.encode(futureID)
            try check(
                JSONDecoder().decode(WorkoutExercise.self, from: futureBytes) == futureID,
                "Well-formed opaque future IDs survive without an app allowlist")
            _ = try reopened.apply(
                WorkoutCommand.saveManual(
                    commandId: "future-local-save", sessionId: "future-local",
                    activity: .strength, startedAt: "2035-02-08T17:20:00-07:00",
                    exercises: [futureID]))
            try check(
                WorkoutStore(file: file).revisions(sessionId: "future-local").last!.exercises[0]
                    .catalogID == futureID.catalogID,
                "An unknown well-formed local ID is durable, not guessed or replaced")
            for raw in [
                #"{"name":"Row","catalogId":3}"#, #"{"name":"Row","catalogID":"seated-cable-row"}"#,
                #"{"name":"Row","catalogId":"seated-cable-row","inferred":true}"#,
            ] {
                try reject("invalid-input") {
                    _ = try JSONDecoder().decode(WorkoutExercise.self, from: Data(raw.utf8))
                }
            }
            passed.append("strict-slug-and-wire-validation")

            for raw in LegacyFixture.commands {
                try check(
                    reopened.apply(LegacyFixture.decode(raw)).replay,
                    "Old receipts still replay after new identified writes")
            }
            let finalBytes = try LegacyBytes.read(file)
            for (key, bytes) in original.revisions {
                try check(finalBytes.revisions[key] == bytes, "An old revision BLOB changed")
            }
            for (key, bytes) in original.hashes {
                try check(finalBytes.hashes[key] == bytes, "An old receipt fingerprint changed")
            }
            try check(
                finalBytes.observations
                    == original.observations.merging([
                        "identified-watch":
                            try SQLiteDatabase(file: file).rows(
                                "SELECT observation FROM sessions WHERE id = 'identified-watch'"
                            ) { try $0.blob(0) }.first!
                    ]) { _, new in new },
                "The old raw Watch observation BLOB changed")
            passed.append("legacy-bytes-and-replay-remain-stable-after-new-writes")

            let futureFile = file.appendingPathExtension("future-version")
            try FileManager.default.copyItem(at: file, to: futureFile)
            let futureDatabase = try SQLiteDatabase(file: futureFile)
            try futureDatabase.execute("PRAGMA user_version = 99;")
            let futureBefore = try LegacyBytes.read(futureFile)
            try reject("unsupported-schema") { _ = try WorkoutStore(file: futureFile) }
            try check(
                version(futureFile) == 99 && LegacyBytes.read(futureFile) == futureBefore,
                "Unknown future schema is not downgraded")
            let freshFile = file.appendingPathExtension("fresh")
            try WorkoutStore(file: freshFile).verifyIntegrity()
            try check(
                version(freshFile) == WorkoutStore.currentSchemaVersion,
                "Fresh files use the current schema")
            try reopened.verifyIntegrity()
            passed.append("fresh-and-future-version-boundaries-and-integrity")
            try emit([
                "status": "PASS", "legacy_receipts_replayed": LegacyFixture.commands.count,
                "user_version": try version(file), "checks": passed,
            ])
        }
    }
#endif
