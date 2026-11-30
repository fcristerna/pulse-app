import CryptoKit
import Foundation
import SQLite3

private struct ArchiveCheckFailure: Error, CustomStringConvertible { let description: String }

private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw ArchiveCheckFailure(description: message) }
}

private func reject(_ code: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch let error as WorkoutError {
        try check(error.code == code, "Expected \(code), received \(error.code)")
        return
    }
    throw ArchiveCheckFailure(description: "Expected rejection: \(code)")
}

/// Independent C-API snapshot: exact BLOB/text bytes and IEEE-754 REAL bits.
/// It deliberately does not use the new SQLiteStatement.value accessor.
func rawSnapshot(_ file: URL) throws -> Data {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle
    else {
        throw ArchiveCheckFailure(description: "Could not open synthetic snapshot")
    }
    defer { sqlite3_close(handle) }
    var result: [String: [[String]]] = [:]
    for (table, ordering) in [
        ("sessions", "id COLLATE BINARY"), ("revisions", "session_id COLLATE BINARY,version"),
        ("command_receipts", "id COLLATE BINARY"),
    ] {
        var statement: OpaquePointer?
        guard
            sqlite3_prepare_v2(
                handle, "SELECT * FROM \(table) ORDER BY \(ordering)", -1, &statement, nil)
                == SQLITE_OK,
            let statement
        else { throw ArchiveCheckFailure(description: "Snapshot query failed") }
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else {
                throw ArchiveCheckFailure(description: "Snapshot read failed")
            }
            var cells: [String] = []
            for index in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, index) {
                case SQLITE_NULL: cells.append("null")
                case SQLITE_INTEGER:
                    cells.append("integer:" + String(sqlite3_column_int64(statement, index)))
                case SQLITE_FLOAT:
                    cells.append(
                        "real-bits:" + String(sqlite3_column_double(statement, index).bitPattern))
                case SQLITE_TEXT, SQLITE_BLOB:
                    let kind =
                        sqlite3_column_type(statement, index) == SQLITE_TEXT ? "text:" : "blob:"
                    let count = Int(sqlite3_column_bytes(statement, index))
                    let data =
                        count == 0
                        ? Data() : Data(bytes: sqlite3_column_blob(statement, index)!, count: count)
                    cells.append(kind + data.base64EncodedString())
                default: throw ArchiveCheckFailure(description: "Unknown snapshot value")
                }
            }
            rows.append(cells)
        }
        result[table] = rows
    }
    return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
}

func fixtureCommands() throws -> [WorkoutCommand] {
    let prefix = "pulse-synthetic-test."
    let cable = try WorkoutExercise(
        name: "Synthetic cable row", loadKg: nil, reps: nil, catalogID: "seated-cable-row")
    let cableLater = try WorkoutExercise(
        name: cable.name, loadKg: 20, reps: 10, catalogID: cable.catalogID)
    let custom = try WorkoutExercise(name: "Synthetic custom exercise", loadKg: 0, reps: 1)
    let lat = try WorkoutExercise(
        name: "Synthetic jalón", loadKg: nil, reps: nil, catalogID: "lat-pulldown")
    let observation = try WatchObservation(
        externalId: "synthetic-cafe\u{0301}", activity: .strength,
        startedAt: "2035-02-05T17:20:00.123456789123-07:00", durationMinutes: 65)
    let pending = try WatchObservation(
        externalId: "synthetic-pending", activity: .walk,
        startedAt: "2035-02-07T17:20:00-07:00", durationMinutes: nil)
    return [
        try .saveManual(
            commandId: prefix + "manual-create", sessionId: "synthetic-manual", activity: .strength,
            startedAt: "2035-02-03T17:20:00-07:00", exercises: [cable, custom]),
        try .correctManual(
            commandId: prefix + "manual-correct", sessionId: "synthetic-manual",
            expectedRevision: 1,
            activity: .strength, startedAt: "2035-02-03T17:20:00-07:00", durationMinutes: 60,
            exercises: [cableLater, custom], feeling: .hard),
        try .receive(
            commandId: prefix + "watch-receive", sessionId: "synthetic-watch",
            observation: observation),
        try .review(
            commandId: prefix + "watch-review", sessionId: "synthetic-watch", expectedRevision: 1,
            exercises: [lat]),
        try .correctWatch(
            commandId: prefix + "watch-correct", sessionId: "synthetic-watch", expectedRevision: 2,
            exercises: [lat], feeling: .steady),
        try .receive(
            commandId: prefix + "pending-receive", sessionId: "synthetic-pending",
            observation: pending),
        try .receive(
            commandId: prefix + "duplicate-delivery", sessionId: "unused-proposed-id",
            observation: observation),
    ]
}

private func envelope(_ data: Data, edit: (inout [String: Any]) throws -> Void) throws -> Data {
    var value = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    try edit(&value)
    return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
}

private func body(_ data: Data, edit: (inout [String: Any]) throws -> Void) throws -> Data {
    try envelope(data) { outer in
        let raw = Data(base64Encoded: outer["payload"] as! String)!
        var content = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        try edit(&content)
        let changed = try JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
        outer["payload"] = changed.base64EncodedString()
        outer["sha256"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
    }
}

#if !P3D_EVIDENCE_CHECKS
    @main
    private struct WorkoutArchiveMaintenanceChecks {
        static func main() throws {
            guard CommandLine.arguments.count == 2 else {
                throw ArchiveCheckFailure(description: "Supply a dedicated scratch directory")
            }
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let sourceFile = root.appendingPathComponent("source.sqlite")
            let source = try WorkoutStore(file: sourceFile, syntheticMaintenance: .integrationTests)
            let commands = try fixtureCommands()
            for command in commands { _ = try source.apply(command) }
            var checks: [String] = []
            let originalRows = try rawSnapshot(sourceFile)
            let archive = try source.exportArchive()
            let independentFile = root.appendingPathComponent("independent-export.pulsearchive")
            try archive.write(to: independentFile, options: .atomic)
            try check(
                source.exportArchive() == archive && rawSnapshot(sourceFile) == originalRows,
                "Export is deterministic, consistent and read-only")
            checks.append("bounded-versioned-read-only-export")

            let ordinary = try WorkoutStore(file: sourceFile)
            try reject("synthetic-maintenance-not-authorized") { _ = try ordinary.exportArchive() }
            try reject("synthetic-maintenance-not-authorized") {
                try ordinary.clearSyntheticWorkouts()
            }
            try reject("synthetic-maintenance-not-authorized") {
                try ordinary.restoreArchive(archive)
            }
            try check(
                rawSnapshot(sourceFile) == originalRows, "Missing authority cannot mutate source")
            checks.append("explicit-maintenance-authority-required")

            let restoredFile = root.appendingPathComponent("restored.sqlite")
            let destination = try WorkoutStore(
                file: restoredFile, syntheticMaintenance: .integrationTests)
            try destination.restoreArchive(archive)
            try check(
                rawSnapshot(restoredFile) == originalRows,
                "All raw observations, revisions, receipt hashes and metadata round-trip exactly")
            let reopened = try WorkoutStore(
                file: restoredFile, syntheticMaintenance: .integrationTests)
            try check(
                reopened.exportArchive() == archive,
                "Archive survives restore and reopening byte-for-byte")
            for command in commands {
                try check(
                    reopened.apply(command).replay,
                    "Old command receipt replay must survive restore/reopen")
            }
            try check(
                rawSnapshot(restoredFile) == originalRows,
                "Replayed old commands create no new history")
            let log = try reopened.log()
            try check(
                log.history.count == 2 && log.inbox.count == 1,
                "Review state and saved state survive")
            try check(
                reopened.revisions(sessionId: "synthetic-watch").count == 3,
                "All corrections, not only latest, survive")
            try check(
                log.history.first { $0.id == "synthetic-watch" }?.revision.exercises[0].catalogID
                    == "lat-pulldown", "Explicit catalog IDs survive")
            try destination.verifyIntegrity()
            checks.append("exact-row-byte-roundtrip-and-old-retries-after-reopen")

            try reject("restore-destination-not-empty") { try reopened.restoreArchive(archive) }
            try check(
                rawSnapshot(restoredFile) == originalRows, "Nonempty destination is never replaced")
            checks.append("nonempty-destination-refused-without-change")

            let emptyFile = root.appendingPathComponent("invalid-destination.sqlite")
            let empty = try WorkoutStore(file: emptyFile, syntheticMaintenance: .integrationTests)
            let emptyBefore = try rawSnapshot(emptyFile)
            var cases: [(String, String, Data)] = [
                ("invalid-json", "invalid-archive", Data("not JSON".utf8)),
                ("missing-envelope", "invalid-archive", Data("{}".utf8)),
                (
                    "oversized-file", "archive-too-large",
                    Data(repeating: 0, count: 8 * 1024 * 1024 + 1)
                ),
                (
                    "future-archive", "unsupported-archive",
                    try envelope(archive) { $0["archiveVersion"] = 99 }
                ),
                (
                    "future-store", "unsupported-archive",
                    try envelope(archive) { $0["storeVersion"] = 99 }
                ),
                (
                    "wrong-format", "unsupported-archive",
                    try envelope(archive) { $0["format"] = "another-format" }
                ),
                (
                    "wrong-scope", "synthetic-scope-mismatch",
                    try envelope(archive) { $0["scope"] = "pulse-demo" }
                ),
                (
                    "wrong-checksum", "invalid-archive",
                    try envelope(archive) { $0["sha256"] = String(repeating: "0", count: 64) }
                ),
                (
                    "bad-base64", "invalid-archive",
                    try envelope(archive) { $0["payload"] = "not base64!" }
                ),
                ("extra-envelope", "invalid-archive", try envelope(archive) { $0["extra"] = true }),
                ("extra-body", "invalid-archive", try body(archive) { $0["extra"] = true }),
            ]
            cases.append(
                (
                    "duplicate-session", "invalid-archive",
                    try body(archive) { value in
                        var rows = value["sessions"] as! [[String: Any]]; rows.append(rows[0]);
                        value["sessions"] = rows
                    }
                ))
            cases.append(
                (
                    "missing-parent", "invalid-archive",
                    try body(archive) { value in
                        var rows = value["receipts"] as! [[String: Any]];
                        rows[0]["sessionId"] = "missing"; value["receipts"] = rows
                    }
                ))
            cases.append(
                (
                    "short-hash", "invalid-archive",
                    try body(archive) { value in
                        var rows = value["receipts"] as! [[String: Any]];
                        rows[0]["commandHash"] = Data([1]).base64EncodedString();
                        value["receipts"] = rows
                    }
                ))
            cases.append(
                (
                    "invalid-revision-json", "invalid-archive",
                    try body(archive) { value in
                        var rows = value["revisions"] as! [[String: Any]];
                        rows[0]["payload"] = Data([0]).base64EncodedString();
                        value["revisions"] = rows
                    }
                ))
            cases.append(
                (
                    "orphaned-revision", "invalid-archive",
                    try body(archive) { value in
                        let rows = value["receipts"] as! [[String: Any]]
                        value["receipts"] = rows.filter {
                            $0["id"] as? String != "pulse-synthetic-test.manual-correct"
                        }
                    }
                ))
            cases.append(
                (
                    "count-limit", "archive-too-large",
                    try body(archive) { value in
                        let row = (value["sessions"] as! [[String: Any]])[0]
                        value["sessions"] = Array(repeating: row, count: 1_001)
                    }
                ))
            cases.append(
                (
                    "blob-limit", "invalid-archive",
                    try body(archive) { value in
                        var rows = value["revisions"] as! [[String: Any]]
                        rows[0]["payload"] = Data(repeating: 0, count: 256 * 1024 + 1)
                            .base64EncodedString();
                        value["revisions"] = rows
                    }
                ))
            for (name, code, data) in cases {
                try reject(code) { try empty.restoreArchive(data) }
                try check(
                    rawSnapshot(emptyFile) == emptyBefore, "Rejected \(name) changed destination")
            }
            checks.append("unsupported-corrupt-oversized-and-inconsistent-archives-refused")

            let demo = try WorkoutStore(
                file: root.appendingPathComponent("scope-demo.sqlite"),
                syntheticMaintenance: .pulseDemo)
            let relabeled = try envelope(archive) { $0["scope"] = "pulse-demo" }
            try reject("synthetic-scope-violation") { try demo.restoreArchive(relabeled) }
            let mixedFile = root.appendingPathComponent("unscoped.sqlite")
            let mixed = try WorkoutStore(file: mixedFile, syntheticMaintenance: .integrationTests)
            _ = try mixed.apply(
                WorkoutCommand.saveManual(
                    commandId: "unscoped-fixture", sessionId: "synthetic-unscoped",
                    activity: .walk, startedAt: "2035-02-03T17:20:00-07:00"))
            let mixedBefore = try rawSnapshot(mixedFile)
            try reject("synthetic-scope-violation") { _ = try mixed.exportArchive() }
            try reject("synthetic-scope-violation") { try mixed.clearSyntheticWorkouts() }
            try check(
                rawSnapshot(mixedFile) == mixedBefore, "Unknown receipt namespace remains untouched"
            )
            checks.append("receipt-namespace-audit-before-maintenance")

            let atomicFile = root.appendingPathComponent("atomic.sqlite")
            let atomic = try WorkoutStore(file: atomicFile, syntheticMaintenance: .integrationTests)
            let atomicDatabase = try SQLiteDatabase(file: atomicFile)
            let atomicBefore = try rawSnapshot(atomicFile)
            try atomicDatabase.execute(
                "CREATE TRIGGER synthetic_restore_failure BEFORE INSERT ON command_receipts BEGIN SELECT RAISE(ABORT,'synthetic test'); END;"
            )
            try reject("storage-error") { try atomic.restoreArchive(archive) }
            try check(
                rawSnapshot(atomicFile) == atomicBefore,
                "Restore failure rolls back sessions/revisions already inserted")
            try atomicDatabase.execute("DROP TRIGGER synthetic_restore_failure;")
            try atomicDatabase.execute(
                "CREATE TRIGGER synthetic_restore_tamper AFTER INSERT ON command_receipts BEGIN UPDATE command_receipts SET recorded_at=recorded_at+1 WHERE id=NEW.id; END;"
            )
            try reject("invalid-archive") { try atomic.restoreArchive(archive) }
            try check(
                rawSnapshot(atomicFile) == atomicBefore,
                "Pre-commit exact-record verification rolls back altered inserts")
            try atomicDatabase.execute("DROP TRIGGER synthetic_restore_tamper;")
            try atomic.restoreArchive(archive)
            try check(
                rawSnapshot(atomicFile) == originalRows,
                "Restore succeeds after removing synthetic fault")
            checks.append("restore-insertion-and-postcheck-faults-roll-back")

            let sourceDatabase = try SQLiteDatabase(file: sourceFile)
            try sourceDatabase.execute(
                "CREATE TRIGGER synthetic_clear_failure BEFORE DELETE ON revisions BEGIN SELECT RAISE(ABORT,'synthetic test'); END;"
            )
            try reject("storage-error") { try source.clearSyntheticWorkouts() }
            try check(
                rawSnapshot(sourceFile) == originalRows,
                "Failed clear restores receipts deleted earlier in the transaction")
            try sourceDatabase.execute("DROP TRIGGER synthetic_clear_failure;")
            try source.clearSyntheticWorkouts()
            let cleared = try WorkoutStore(
                file: sourceFile, syntheticMaintenance: .integrationTests)
            try check(
                cleared.log().history.isEmpty && cleared.log().inbox.isEmpty,
                "Reopen shows no workouts after clear")
            try check(
                cleared.revisions(sessionId: "synthetic-watch").isEmpty,
                "Clear removes all prior revisions")
            try check(
                Data(contentsOf: independentFile) == archive,
                "Independent export is retained after logical deletion")
            try cleared.verifyIntegrity()
            try cleared.clearSyntheticWorkouts()
            try check(
                cleared.exportArchive() == empty.exportArchive(),
                "Empty logical stores have the same scoped archive")
            checks.append(
                "transactional-logical-delete-empty-reopen-and-independent-export-retained")

            let report: [String: Any] = [
                "status": "PASS", "archive_bytes": archive.count,
                "schema_version": WorkoutStore.currentSchemaVersion,
                "old_commands_replayed": commands.count, "negative_archives": cases.count,
                "checks": checks,
                "scope_limit":
                    "Explicit caller assertion and receipt namespace; not automatic real-data detection.",
                "deletion_limit":
                    "Logical rows only; not physical secure erasure or independent export deletion.",
            ]
            print(
                String(
                    decoding: try JSONSerialization.data(
                        withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
        }
    }
#endif
