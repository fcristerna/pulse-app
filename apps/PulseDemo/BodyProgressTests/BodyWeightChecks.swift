import Foundation
import Darwin

private struct CheckFailure: Error { let message: String }
private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw CheckFailure(message: message) }
}
private func rejected(_ code: String? = nil, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError {
        if let code { try expect(error.code == code, "Expected \(code), got \(error.code)") };
        return
    } catch {
        if code == nil { return }; throw error
    }
    throw CheckFailure(message: "Expected rejection: \(code ?? "decode or validation")")
}
private func sample(
    _ id: String = "scale-a", value: String = "80.00", unit: BodyWeightUnit = .kg,
    at: String = "2035-02-22T07:00:00-07:00", day: String = "2035-02-22",
    zone: String = "America/Mazatlan",
    resolution: String? = nil, device: String? = nil, context: String? = nil
) throws -> BodyWeightEntry {
    try BodyWeightEntry(
        measurementID: id, measuredAt: at, measuredDay: day, timeZone: zone,
        value: value, unit: unit, resolution: resolution, device: device, context: context)
}
private let learned = "2035-02-22T15:00:00Z"
private func command(_ id: String = "save-a", entry: BodyWeightEntry? = nil) throws
    -> BodyWeightCommand
{
    try .record(actionID: id, entry: entry ?? sample())
}

@main struct BodyWeightChecks {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count > 1 { try processMode(args); return }
        var groups = 0
        func group(_ name: String, _ body: () throws -> Void) throws {
            try body(); groups += 1; print("PASS \(name)")
        }
        try group("exact decimal conversion preserves original units and resolution") {
            let lb = try sample(
                value: "200.000", unit: .lb, resolution: "0.1", device: "Synthetic scale")
            try expect(
                lb.kilograms == "90.718474" && lb.value == "200.000" && lb.unit == .lb,
                "200 lb conversion/raw provenance")
            try expect(
                lb.resolution == "0.1" && lb.context == nil,
                "Resolution is metadata; unknown context remains nil")
            try expect(
                try sample(value: "100.000000001", unit: .lb).kilograms == "45.35923700045359237",
                "17 fraction conversion exact")
            try expect(
                try sample(value: "0.000000001", unit: .lb).kilograms == "0.00000000045359237",
                "Tiny exact conversion")
            try expect(
                try sample(value: "999999999.999999999", unit: .lb).kilograms
                    == "453592369.99999999954640763",
                "Maximum accepted digit precision remains exact")
        }
        try group("strict values, dates, zones, metadata and shapes") {
            for value in [
                "0", "-1", "NaN", "inf", "1e2", "80,2", "1.1234567890", "1000000000000000000",
            ] {
                try rejected { _ = try sample(value: value) }
            }
            try rejected { _ = try sample(resolution: "0") }
            try rejected { _ = try sample(device: "") }
            try rejected { _ = try sample(context: "line\nbreak") }
            try rejected { _ = try sample(day: "2035-02-30") }
            try rejected { _ = try sample(zone: "GMT+7") }
            try rejected { _ = try sample(at: "2035-02-22T07:00:00") }
            try rejected { _ = try sample(at: "2035-02-22T07:00:00-00:00") }
            let encoder = JSONEncoder()
            var object =
                try JSONSerialization.jsonObject(with: encoder.encode(sample())) as! [String: Any]
            object["bodyFat"] = 20
            try rejected {
                _ = try JSONDecoder().decode(
                    BodyWeightEntry.self, from: JSONSerialization.data(withJSONObject: object))
            }
            object.removeValue(forKey: "bodyFat"); object["value"] = 80
            try rejected {
                _ = try JSONDecoder().decode(
                    BodyWeightEntry.self, from: JSONSerialization.data(withJSONObject: object))
            }
        }
        try group("exact local days near midnight and DST folds") {
            _ = try sample(at: "2035-02-22T06:59:59.999999999999999999Z", day: "2035-02-21")
            try rejected("body-weight-day-mismatch") {
                _ = try sample(at: "2035-02-22T06:59:59.999999999999999999Z", day: "2035-02-22")
            }
            let a = try sample(
                at: "2024-11-03T01:30:00-07:00", day: "2024-11-03", zone: "America/Los_Angeles")
            let b = try sample(
                "scale-b", at: "2024-11-03T01:30:00-08:00", day: "2024-11-03",
                zone: "America/Los_Angeles")
            try expect(
                try EvidenceInstant(a.measuredAt) < EvidenceInstant(b.measuredAt),
                "Fold readings are distinct physical instants")
        }
        try group("multiple same-day observations and measurement-order latest") {
            let store = try BodyWeightStore(inMemory: ())
            _ = try store.apply(command(), recordedAt: learned)
            _ = try store.apply(
                command(
                    "save-late",
                    entry: sample(
                        "scale-late", value: "79", at: "2035-02-21T08:00:00-07:00",
                        day: "2035-02-21")), recordedAt: learned)
            _ = try store.apply(
                command(
                    "save-b",
                    entry: sample("scale-b", value: "80.2", at: "2035-02-22T07:30:00-07:00")),
                recordedAt: learned)
            let snapshot = try store.snapshot(fromDay: "2035-02-19", throughDay: "2035-02-25")
            try expect(
                snapshot.records.count == 3 && snapshot.latest?.entry.measurementID == "scale-b",
                "Latest by measured time, not arrival")
            try expect(
                snapshot.records.map(\.entry.measurementID) == [
                    "scale-late", "scale-a", "scale-b",
                ], "Ascending occurrence ordering")
            try store.verifyIntegrity()
        }
        try group("stable replay precedes stale checks and retains first raw payload/time") {
            let store = try BodyWeightStore(inMemory: ())
            let first = try store.apply(command(), recordedAt: learned)
            let equivalent = try sample(value: "80", at: "2035-02-22T14:00:00.000Z")
            let replay = try store.apply(
                command(entry: equivalent), recordedAt: "2035-02-01T00:00:00Z")
            try expect(
                replay.replay && replay.sequence == first.sequence
                    && replay.recordedAt.original == learned, "Retry original durable result")
            let saved = try store.record(for: "scale-a")!
            try expect(
                saved.entry.value == "80.00"
                    && saved.entry.measuredAt == "2035-02-22T07:00:00-07:00",
                "First raw data retained")
            try rejected("body-weight-action-conflict") {
                _ = try store.apply(command(entry: sample(value: "81")), recordedAt: learned)
            }
            try expect(try store.history(for: "scale-a").count == 1, "Conflicting replay is atomic")
        }
        try group("correct, stale rejection, historical availability and immutable identity") {
            let store = try BodyWeightStore(inMemory: ())
            _ = try store.apply(command(), recordedAt: learned)
            let corrected = try sample(
                value: "79.8", at: "2035-02-21T06:00:00-07:00", day: "2035-02-21")
            let correction = try BodyWeightCommand.correct(
                actionID: "fix-a", measurementID: "scale-a", expectedRevision: 1, entry: corrected)
            let receipt = try store.apply(correction, recordedAt: "2035-02-23T00:00:00Z")
            try expect(receipt.revision == 2, "Append second version")
            try expect(
                try store.record(for: "scale-a", asOf: learned)?.entry.value == "80.00",
                "No future correction leaks")
            try expect(
                try store.record(for: "scale-a", asOfSequence: 1)?.entry.value == "80.00",
                "Sequence ceiling")
            try expect(
                try store.snapshot(fromDay: "2035-02-22", throughDay: "2035-02-22").records.isEmpty,
                "Correction moves current day index")
            try rejected("stale-body-weight-revision") {
                _ = try store.apply(
                    .correct(
                        actionID: "stale", measurementID: "scale-a", expectedRevision: 1,
                        entry: corrected), recordedAt: "2035-02-24T00:00:00Z")
            }
            try rejected("body-weight-identity-conflict") {
                _ = try BodyWeightCommand.correct(
                    actionID: "wrong-id", measurementID: "different", expectedRevision: 2,
                    entry: corrected)
            }
            try expect(try store.history(for: "scale-a").count == 2, "Atomic stale/mismatch")
            try expect(
                try store.apply(command(), recordedAt: "2035-02-01T00:00:00Z").replay,
                "Earlier retry after correction still returns original receipt")
            try store.verifyIntegrity()
        }
        try group("void is explicit terminal history; retry remains valid") {
            let store = try BodyWeightStore(inMemory: ())
            let initial = try command()
            _ = try store.apply(initial, recordedAt: learned)
            let remove = try BodyWeightCommand.void(
                actionID: "void-a", measurementID: "scale-a", expectedRevision: 1)
            _ = try store.apply(remove, recordedAt: learned)
            try expect(try store.record(for: "scale-a")?.isVoided == true, "Explicit tombstone")
            try expect(
                try store.snapshot(fromDay: "2035-02-19", throughDay: "2035-02-25").records.isEmpty,
                "No void in current chart")
            try expect(
                try store.record(for: "scale-a", asOfSequence: 1)?.isVoided == false,
                "Old availability remains")
            try expect(
                try store.apply(initial, recordedAt: "2035-02-01T00:00:00Z").replay,
                "Earlier old command retry after void")
            try rejected("body-weight-voided") {
                _ = try store.apply(
                    .correct(
                        actionID: "resurrect", measurementID: "scale-a", expectedRevision: 2,
                        entry: sample()), recordedAt: learned)
            }
            try rejected("body-weight-voided") {
                _ = try store.apply(
                    .void(actionID: "void-again", measurementID: "scale-a", expectedRevision: 2),
                    recordedAt: learned)
            }
            try store.verifyIntegrity()
        }
        try group("unknown measurements and future/backdated availability reject atomically") {
            let store = try BodyWeightStore(inMemory: ())
            try rejected("body-weight-not-found") {
                _ = try store.apply(
                    .void(actionID: "absent", measurementID: "none", expectedRevision: 1),
                    recordedAt: learned)
            }
            try rejected("body-weight-future-measurement") {
                _ = try store.apply(
                    command(), recordedAt: "2035-02-22T13:59:59.999999999999999999Z")
            }
            try expect(
                try store.snapshot(fromDay: "2035-02-19", throughDay: "2035-02-25").asOfSequence
                    == 0, "No partial insert from future failure")
            _ = try store.apply(command(), recordedAt: learned)
            try rejected("body-weight-backdated-availability") {
                _ = try store.apply(
                    command("save-b", entry: sample("scale-b")),
                    recordedAt: "2035-02-22T14:59:59.999999999999999999Z")
            }
            try expect(try store.record(for: "scale-b") == nil, "No partial backdated entry")
        }
        try group("exact availability ties and cutoffs preserve knowledge order") {
            let store = try BodyWeightStore(inMemory: ())
            _ = try store.apply(command(), recordedAt: "2035-02-22T15:00:00.000000000000000001Z")
            _ = try store.apply(
                command("save-b", entry: sample("scale-b")),
                recordedAt: "2035-02-22T15:00:00.000000000000000002Z")
            try expect(
                try store.snapshot(
                    fromDay: "2035-02-22", throughDay: "2035-02-22",
                    asOf: "2035-02-22T15:00:00.000000000000000001Z"
                ).records.count == 1, "One attosecond boundary")
            try expect(
                try store.snapshot(fromDay: "2035-02-22", throughDay: "2035-02-22", asOfSequence: 1)
                    .records.count == 1, "Tied clocks can be bounded by sequence")
            try rejected("invalid-body-weight-cutoff") {
                _ = try store.record(for: "scale-a", asOfSequence: 3)
            }
            try rejected("invalid-body-weight-range") {
                _ = try store.snapshot(fromDay: "2035-02-23", throughDay: "2035-02-22")
            }
        }
        try group("byte-distinct Unicode IDs do not merge") {
            let store = try BodyWeightStore(inMemory: ())
            let composed = "caf\u{e9}", decomposed = "cafe\u{301}"
            try expect(
                composed == decomposed && Data(composed.utf8) != Data(decomposed.utf8),
                "Fixture must exercise Swift canonical equality")
            _ = try store.apply(
                command("action-" + composed, entry: sample(composed)), recordedAt: learned)
            _ = try store.apply(
                command("action-" + decomposed, entry: sample(decomposed, value: "81")),
                recordedAt: learned)
            try expect(
                try store.snapshot(fromDay: "2035-02-22", throughDay: "2035-02-22").records.count
                    == 2, "SQLite binary identities remain separate")
            let ordered = try store.snapshot(fromDay: "2035-02-22", throughDay: "2035-02-22")
                .records.map { Data($0.entry.measurementID.utf8) }
            try expect(
                ordered == [Data(decomposed.utf8), Data(composed.utf8)],
                "Tied instants sort by exact bytes")
            try rejected("body-weight-identity-conflict") {
                _ = try BodyWeightCommand.correct(
                    actionID: "bad", measurementID: composed, expectedRevision: 1,
                    entry: sample(decomposed))
            }
            try store.verifyIntegrity()
        }
        try group("same physical instant can carry different correct local date labels") {
            let store = try BodyWeightStore(inMemory: ())
            let west = try sample(
                "west", at: "2035-02-22T06:30:00Z", day: "2035-02-21", zone: "America/Los_Angeles")
            let east = try sample(
                "east", at: "2035-02-22T06:30:00Z", day: "2035-02-22", zone: "Asia/Tokyo")
            _ = try store.apply(command("west-save", entry: west), recordedAt: learned)
            _ = try store.apply(command("east-save", entry: east), recordedAt: learned)
            try expect(
                try store.snapshot(fromDay: "2035-02-21", throughDay: "2035-02-21").records.first?
                    .entry.measurementID == "west", "West local label preserved")
            try expect(
                try store.snapshot(fromDay: "2035-02-22", throughDay: "2035-02-22").records.first?
                    .entry.measurementID == "east", "East local label preserved")
            try store.verifyIntegrity()
        }
        try group("strict command decode and normalized object-key replay") {
            let store = try BodyWeightStore(inMemory: ())
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let body = try encoder.encode(command())
            var object = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            object["expectedRevision"] = NSNull()
            let decoded = try JSONDecoder().decode(
                BodyWeightCommand.self,
                from: JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]))
            _ = try store.apply(decoded, recordedAt: learned)
            try expect(
                try store.apply(command(), recordedAt: learned).replay,
                "Key order and optional null canonical replay")
            object["calories"] = 200
            try rejected {
                _ = try JSONDecoder().decode(
                    BodyWeightCommand.self, from: JSONSerialization.data(withJSONObject: object))
            }
            try rejected {
                _ = try BodyWeightCommand.void(
                    actionID: "bad", measurementID: "a", expectedRevision: 0)
            }
        }
        try group("separate schema and nonempty foreign/future files are not adopted") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            for identity in [0, 0x50554c53, 0x50534459, BodyWeightStore.applicationID] {
                let file = directory.appendingPathComponent("\(identity).sqlite")
                do {
                    let db = try SQLiteDatabase(file: file)
                    try db.execute(
                        "CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES ('generated fixture'); PRAGMA application_id=\(identity); PRAGMA user_version=99;"
                    )
                }
                let before = try Data(contentsOf: file)
                try rejected("unsupported-body-weight-schema") {
                    _ = try BodyWeightStore(file: file)
                }
                try expect(
                    try Data(contentsOf: file) == before,
                    "Rejected foreign/future database bytes unchanged")
            }
        }
        try group("reopen preserves raw payload, receipt and void history") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(
                "weight-\(UUID().uuidString).sqlite")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                let store = try BodyWeightStore(file: file)
                _ = try store.apply(command(), recordedAt: learned)
                _ = try store.apply(
                    .void(actionID: "remove", measurementID: "scale-a", expectedRevision: 1),
                    recordedAt: learned)
            }
            let reopened = try BodyWeightStore(file: file)
            try expect(
                try reopened.apply(command(), recordedAt: learned).replay,
                "Durable original receipt after reopen")
            try expect(
                try reopened.history(for: "scale-a").count == 2, "Durable append-only history")
            try reopened.verifyIntegrity()
        }
        try group("transaction callback rollback has no orphaned identity or receipt") {
            let store = try BodyWeightStore(inMemory: ())
            try rejected {
                _ = try store.apply(
                    command(), recordedAt: EvidenceInstant(learned),
                    beforeCommit: { throw CheckFailure(message: "synthetic abort") })
            }
            try expect(try store.record(for: "scale-a") == nil, "Rolled back revision")
            try expect(
                try store.apply(command(), recordedAt: learned).replay == false,
                "Retry after rollback is a first write")
            try store.verifyIntegrity()
        }
        try group("semantic corruption is rejected by integrity verification") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(
                "weight-\(UUID().uuidString).sqlite")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = try BodyWeightStore(file: file)
            _ = try store.apply(command(), recordedAt: learned)
            let db = try SQLiteDatabase(file: file)
            try db.execute("UPDATE weight_receipts SET command_hash=zeroblob(32);")
            try rejected("invalid-body-weight-state") { try store.verifyIntegrity() }
        }
        print("NATIVE_GROUPS=\(groups)")
    }

    private static func processMode(_ args: [String]) throws {
        guard args.count >= 3 else {
            throw CheckFailure(message: "Missing generated database path")
        }
        let mode = args[1], store = try BodyWeightStore(file: URL(fileURLWithPath: args[2]))
        let cmd = try command()
        if mode == "crash-before" {
            _ = try store.apply(
                cmd, recordedAt: EvidenceInstant(learned),
                beforeCommit: {
                    FileHandle.standardOutput.write(Data("BEFORE_COMMIT\n".utf8));
                    kill(getpid(), SIGKILL)
                })
        } else if mode == "crash-after" || mode == "crash-after-ack" {
            _ = try store.apply(cmd, recordedAt: learned)
            if mode == "crash-after-ack" {
                FileHandle.standardOutput.write(Data("ACK_COMMITTED\n".utf8))
            }
            kill(getpid(), SIGKILL)
        } else if mode == "retry" {
            let receipt = try store.apply(cmd, recordedAt: learned)
            try store.verifyIntegrity()
            let count = try store.history(for: "scale-a").count
            print("REPLAY=\(receipt.replay ? 1 : 0) COUNT=\(count) SEQUENCE=\(receipt.sequence)")
        } else if mode == "race" {
            guard args.count == 4 else { throw CheckFailure(message: "Missing race action ID") }
            do {
                let receipt = try store.apply(command(args[3]), recordedAt: learned)
                print("WINNER=\(receipt.replay ? 0 : 1)")
            } catch let error as WorkoutError {
                guard error.code == "body-weight-exists" else { throw error }
                print("REJECTED=body-weight-exists")
            }
        } else if mode == "probe-race" {
            try store.verifyIntegrity()
            try expect(try store.history(for: "scale-a").count == 1, "Race has one durable winner")
            print("ONE_DURABLE_WINNER")
        } else {
            throw CheckFailure(message: "Unknown process test mode")
        }
    }
}
