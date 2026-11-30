import Foundation

private struct MealPayload: Codable {
    let entry: MealEntry?
    let lineage: MealRepeatLineage?
}

/// Separate PMEA sample file; actor confinement owns the non-Sendable SQLite connection.
public actor MealJournalStore {
    private let core: MealPersistence
    public init(file: URL) throws { core = try MealPersistence(file: file) }
    public func apply(_ command: MealCommand, recordedAt: String) throws -> MealReceipt {
        try core.apply(command, recordedAt: recordedAt)
    }
    func apply(
        _ command: MealCommand, recordedAt: String, beforeCommit: @Sendable () throws -> Void
    ) throws -> MealReceipt {
        try core.apply(command, recordedAt: recordedAt, beforeCommit: beforeCommit)
    }
    public func entry(id: String, includeRemoved: Bool = false) throws -> MealRevision? {
        try core.database.transaction(deferred: true) {
            let result = try core.latest(id)
            return result?.isRemoved == true && !includeRemoved ? nil : result
        }
    }
    public func history(entryID: String, limit: Int = 256) throws -> [MealRevision] {
        try mealIdentity(entryID); try core.bound(limit, maximum: 4096)
        return try core.database.transaction(deferred: true) {
            let rows = try core.database.rows(
                "SELECT \(MealPersistence.columns) FROM meal_revisions r WHERE r.entry_id = ? ORDER BY r.revision LIMIT ?",
                [.text(entryID), .integer(limit + 1)], map: core.decode)
            guard rows.count <= limit else { throw MealPersistence.boundError }
            return rows
        }
    }
    public func entries(startUTC: String, endUTC: String, limit: Int = 200) throws -> [MealRevision]
    {
        let start = try EvidenceInstant(startUTC), end = try EvidenceInstant(endUTC)
        guard start < end else {
            throw WorkoutError("meal-window", "Choose a nonempty physical time window.")
        }
        try core.bound(limit, maximum: 512)
        return try core.database.transaction(deferred: true) {
            let rows = try core.database.rows(
                """
                SELECT \(MealPersistence.columns) FROM meal_entries e JOIN meal_revisions r
                  ON r.entry_id=e.id AND r.revision=e.current_revision
                WHERE r.kind != 'remove' AND r.occurred_key >= ? AND r.occurred_key < ?
                ORDER BY r.occurred_key DESC,r.entry_id COLLATE BINARY LIMIT ?
                """, [.text(start.sortKey), .text(end.sortKey), .integer(limit + 1)],
                map: core.decode)
            guard rows.count <= limit else { throw MealPersistence.boundError }
            return rows
        }
    }
    public func frequent(limit: Int = 6) throws -> [MealFrequentEntry] {
        try core.bound(limit, maximum: 20)
        return try core.database.transaction(deferred: true) {
            let rows = try core.database.rows(
                """
                SELECT \(MealPersistence.columns) FROM meal_entries e JOIN meal_revisions r
                  ON r.entry_id=e.id AND r.revision=e.current_revision
                WHERE r.kind != 'remove' ORDER BY r.occurred_key DESC,r.entry_id COLLATE BINARY LIMIT 1001
                """, map: core.decode)
            guard rows.count <= 1000 else { throw MealPersistence.boundError }
            var groups: [Data: MealFrequentEntry] = [:]
            for row in rows {
                guard let entry = row.entry else { throw MealPersistence.stateError }
                let key = try JSONSerialization.data(
                    withJSONObject: ["text": entry.text, "slot": entry.slot.rawValue],
                    options: [.sortedKeys])
                if let previous = groups[key] {
                    groups[key] = MealFrequentEntry(
                        source: previous.source, useCount: previous.useCount + 1)
                } else {
                    groups[key] = MealFrequentEntry(source: row, useCount: 1)
                }
            }
            return Array(
                groups.values.sorted { a, b in
                    if a.useCount != b.useCount { return a.useCount > b.useCount }
                    let x = try! EvidenceInstant(a.source.entry!.occurredAt),
                        y = try! EvidenceInstant(b.source.entry!.occurredAt)
                    if x != y { return x > y }
                    return a.source.id.utf8.lexicographicallyPrecedes(b.source.id.utf8)
                }.prefix(limit))
        }
    }
    public func verifyIntegrity() throws { try core.verifyIntegrity() }
}

private final class MealPersistence {
    static let columns =
        "r.entry_id,r.revision,r.sequence,r.kind,r.recorded_at,r.recorded_key,r.payload,r.action_id,r.occurred_key,r.source_id,r.source_revision"
    let database: SQLiteDatabase
    private let decoder = JSONDecoder()
    private let encoder = MealCommand.encoder
    static var boundError: WorkoutError {
        WorkoutError("meal-query-bound", "The meal query exceeds its complete-read limit.")
    }
    static var stateError: WorkoutError {
        WorkoutError("meal-state", "The stored meal history could not be verified.")
    }

    init(file: URL) throws {
        guard file.isFileURL else {
            throw WorkoutError("meal-location", "A dedicated local sample file is required.")
        }
        database = try SQLiteDatabase(file: file)
        try database.transaction {
            let application = try database.rows("PRAGMA application_id") { $0.integer(0) }.first!
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first!
            let objects = Set(
                try database.rows(
                    "SELECT name || ':' || type FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'"
                ) { try $0.text(0) })
            let expected: Set<String> = [
                "meal_entries:table", "meal_revisions:table", "meal_receipts:table",
                "meal_time:index", "meal_recorded:index",
            ]
            if application == 0x504D4541 && version == 1 {
                guard objects == expected else { throw Self.stateError }
                return
            }
            guard application == 0, version == 0, objects.isEmpty else {
                throw WorkoutError(
                    "meal-schema", "This file is not a supported dedicated meal journal.")
            }
            try database.execute(Self.schema)
            try database.execute("PRAGMA application_id=1347241281; PRAGMA user_version=1;")
        }
    }
    func bound(_ value: Int, maximum: Int) throws {
        guard (1...maximum).contains(value) else { throw Self.boundError }
    }
    func latest(_ id: String) throws -> MealRevision? {
        try mealIdentity(id)
        return try database.rows(
            "SELECT \(Self.columns) FROM meal_entries e JOIN meal_revisions r ON r.entry_id=e.id AND r.revision=e.current_revision WHERE e.id=?",
            [.text(id)], map: decode
        ).first
    }
    func decode(_ row: SQLiteStatement) throws -> MealRevision {
        let payload = try decoder.decode(MealPayload.self, from: row.blob(6))
        guard let kind = MealAction(rawValue: try row.text(3)), row.integer(1) > 0,
            row.integer(2) > 0,
            (kind == .remove) == (payload.entry == nil)
        else { throw Self.stateError }
        let recordedAt = try EvidenceInstant(row.text(4))
        guard recordedAt.sortKey == (try row.text(5)) else { throw Self.stateError }
        if let entry = payload.entry {
            guard try EvidenceInstant(entry.occurredAt).sortKey == row.text(8) else {
                throw Self.stateError
            }
        } else if case .null = try row.value(8) {
        } else {
            throw Self.stateError
        }
        if let lineage = payload.lineage {
            guard try mealSame(row.text(9), lineage.sourceEntryID),
                row.integer(10) == lineage.sourceRevision
            else { throw Self.stateError }
        } else {
            guard case .null = try row.value(9), case .null = try row.value(10) else {
                throw Self.stateError
            }
        }
        return MealRevision(
            id: try row.text(0), revision: row.integer(1), sequence: row.integer(2), kind: kind,
            entry: payload.entry, lineage: payload.lineage, recordedAt: recordedAt,
            actionID: try row.text(7))
    }
    func apply(_ command: MealCommand, recordedAt raw: String, beforeCommit: () throws -> Void = {})
        throws -> MealReceipt
    {
        let recordedAt = try EvidenceInstant(raw)
        let bytes = try encoder.encode(command)
        guard bytes.count <= 16 * 1024 else {
            throw WorkoutError("meal-command-bound", "The meal command is too large.")
        }
        return try database.transaction {
            if let replay = try database.rows(
                "SELECT command_hash,entry_id,revision,sequence,recorded_at FROM meal_receipts WHERE action_id=?",
                [.text(command.actionID)],
                map: { row in
                    guard try row.blob(0) == command.fingerprint else {
                        throw WorkoutError(
                            "meal-action-conflict",
                            "This action identity belongs to another meal request.")
                    }
                    return MealReceipt(
                        entryID: try row.text(1), revision: row.integer(2),
                        sequence: row.integer(3), recordedAt: try EvidenceInstant(row.text(4)),
                        replay: true)
                }
            ).first {
                return replay
            }
            if let last = try database.rows(
                "SELECT recorded_key FROM meal_revisions ORDER BY sequence DESC LIMIT 1",
                map: { try $0.text(0) }
            ).first,
                recordedAt.sortKey < last
            {
                throw WorkoutError(
                    "meal-backdated-availability",
                    "Check the clock before recording an earlier availability time.")
            }
            let prior = try latest(command.entryID)
            if prior?.isRemoved == true {
                throw WorkoutError(
                    "meal-removed",
                    "This meal was removed and cannot be changed or reused under its identity.")
            }
            let entry: MealEntry?
            let lineage: MealRepeatLineage?
            switch command.kind {
            case .record, .repeatEntry:
                guard prior == nil else {
                    throw WorkoutError(
                        "meal-entry-exists", "This meal identity already has a history.")
                }
                if command.kind == .record {
                    entry = command.entry!; lineage = nil
                } else {
                    let source = command.source!
                    guard let original = try latest(source.sourceEntryID), !original.isRemoved,
                        let originalEntry = original.entry
                    else {
                        throw WorkoutError(
                            "meal-repeat-unavailable",
                            "The source meal is unavailable. Reload frequent entries.")
                    }
                    guard original.revision == source.sourceRevision else {
                        throw WorkoutError(
                            "meal-stale-source",
                            "The source meal changed. Reload frequent entries before reusing it.")
                    }
                    entry = try MealEntry(
                        text: originalEntry.text, slot: command.repeatedSlot!,
                        occurredAt: command.repeatedAt!, timeZone: command.repeatedZone!)
                    lineage = source
                }
            case .correct, .remove:
                guard let prior else {
                    throw WorkoutError("meal-not-found", "This meal was not found.")
                }
                guard prior.revision == command.expectedRevision else {
                    throw WorkoutError(
                        "meal-stale-revision",
                        "Reload the current meal revision before changing it.")
                }
                entry = command.kind == .remove ? nil : command.entry!
                lineage = prior.lineage
            }
            if let entry, try EvidenceInstant(entry.occurredAt) > recordedAt {
                throw WorkoutError(
                    "meal-future-event",
                    "A logged meal cannot occur after its recorded availability.")
            }
            let revision = (prior?.revision ?? 0) + 1
            if prior == nil {
                try database.run(
                    "INSERT INTO meal_entries VALUES (?,?)",
                    [.text(command.entryID), .integer(revision)])
            }
            let payload = try encoder.encode(MealPayload(entry: entry, lineage: lineage))
            try database.run(
                "INSERT INTO meal_revisions(entry_id,revision,kind,recorded_at,recorded_key,payload,action_id,occurred_key,source_id,source_revision) VALUES (?,?,?,?,?,?,?,?,?,?)",
                [
                    .text(command.entryID), .integer(revision), .text(command.kind.rawValue),
                    .text(recordedAt.original), .text(recordedAt.sortKey),
                    .blob(payload), .text(command.actionID),
                    entry.map { .text(try! EvidenceInstant($0.occurredAt).sortKey) } ?? .null,
                    lineage.map { .text($0.sourceEntryID) } ?? .null,
                    lineage.map { .integer($0.sourceRevision) } ?? .null,
                ])
            let sequence = try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
            try database.run(
                "UPDATE meal_entries SET current_revision=? WHERE id=?",
                [.integer(revision), .text(command.entryID)])
            try database.run(
                "INSERT INTO meal_receipts VALUES (?,?,?,?,?,?,?)",
                [
                    .text(command.actionID), .blob(command.fingerprint), .blob(bytes),
                    .text(command.entryID), .integer(revision), .integer(sequence),
                    .text(recordedAt.original),
                ])
            try beforeCommit()
            return MealReceipt(
                entryID: command.entryID, revision: revision, sequence: sequence,
                recordedAt: recordedAt, replay: false)
        }
    }
    func verifyIntegrity() throws {
        try database.transaction(deferred: true) {
            guard try database.rows("PRAGMA integrity_check", map: { try $0.text(0) }) == ["ok"],
                try database.rows("PRAGMA foreign_key_check", map: { _ in true }).isEmpty
            else { throw Self.stateError }
            let rows = try database.rows(
                "SELECT \(Self.columns) FROM meal_revisions r ORDER BY sequence", map: decode)
            var heads: [Data: MealRevision] = [:]
            var previous: EvidenceInstant?
            for row in rows {
                let key = Data(row.id.utf8), prior = heads[key]
                guard row.revision == (prior?.revision ?? 0) + 1, prior?.isRemoved != true,
                    previous == nil || row.recordedAt >= previous!
                else { throw Self.stateError }
                let receipt = try database.rows(
                    "SELECT command_hash,command,entry_id,revision,recorded_at FROM meal_receipts WHERE sequence=? AND action_id=?",
                    [.integer(row.sequence), .text(row.actionID)]
                ) {
                    (
                        try $0.blob(0), try decoder.decode(MealCommand.self, from: $0.blob(1)),
                        try $0.text(2), $0.integer(3), try $0.text(4)
                    )
                }
                guard let proof = receipt.first, receipt.count == 1, proof.0 == proof.1.fingerprint,
                    mealSame(proof.2, row.id), mealSame(proof.1.entryID, row.id),
                    mealSame(proof.1.actionID, row.actionID),
                    proof.3 == row.revision, proof.1.kind == row.kind,
                    mealSame(proof.4, row.recordedAt.original),
                    proof.1.expectedRevision
                        == (row.kind == .correct || row.kind == .remove ? row.revision - 1 : nil)
                else { throw Self.stateError }
                if row.kind == .record || row.kind == .correct {
                    guard proof.1.entry == row.entry, row.lineage == prior?.lineage else {
                        throw Self.stateError
                    }
                } else if row.kind == .repeatEntry {
                    guard prior == nil, row.lineage == proof.1.source, let entry = row.entry,
                        entry.slot == proof.1.repeatedSlot,
                        mealSame(entry.occurredAt, proof.1.repeatedAt!),
                        mealSame(entry.timeZone, proof.1.repeatedZone!), let source = row.lineage
                    else { throw Self.stateError }
                    let original = try database.rows(
                        "SELECT \(Self.columns) FROM meal_revisions r WHERE r.entry_id=? AND r.revision=?",
                        [.text(source.sourceEntryID), .integer(source.sourceRevision)], map: decode
                    ).first
                    guard let original, original.sequence < row.sequence,
                        let text = original.entry?.text,
                        mealSame(text, entry.text)
                    else { throw Self.stateError }
                } else if row.lineage != prior?.lineage {
                    throw Self.stateError
                }
                if let entry = row.entry, try EvidenceInstant(entry.occurredAt) > row.recordedAt {
                    throw Self.stateError
                }
                heads[key] = row; previous = row.recordedAt
            }
            let count = try database.rows("SELECT COUNT(*) FROM meal_receipts") { $0.integer(0) }
                .first!
            let storedHeads = try database.rows("SELECT id,current_revision FROM meal_entries") {
                (try $0.text(0), $0.integer(1))
            }
            guard count == rows.count, storedHeads.count == heads.count,
                storedHeads.allSatisfy({ heads[Data($0.0.utf8)]?.revision == $0.1 })
            else { throw Self.stateError }
        }
    }
    private static let schema = """
        CREATE TABLE meal_entries(id TEXT PRIMARY KEY COLLATE BINARY,current_revision INTEGER NOT NULL,
          FOREIGN KEY(id,current_revision) REFERENCES meal_revisions(entry_id,revision) DEFERRABLE INITIALLY DEFERRED);
        CREATE TABLE meal_revisions(sequence INTEGER PRIMARY KEY AUTOINCREMENT,entry_id TEXT NOT NULL REFERENCES meal_entries(id),
          revision INTEGER NOT NULL CHECK(revision>0),kind TEXT NOT NULL CHECK(kind IN('record','correct','repeat','remove')),
          recorded_at TEXT NOT NULL,recorded_key TEXT NOT NULL,payload BLOB NOT NULL,action_id TEXT NOT NULL UNIQUE,
          occurred_key TEXT,source_id TEXT,source_revision INTEGER,UNIQUE(entry_id,revision),
          FOREIGN KEY(source_id,source_revision) REFERENCES meal_revisions(entry_id,revision),
          CHECK((source_id IS NULL AND source_revision IS NULL) OR (source_id IS NOT NULL AND source_revision>0)));
        CREATE TABLE meal_receipts(action_id TEXT PRIMARY KEY COLLATE BINARY,command_hash BLOB NOT NULL CHECK(length(command_hash)=32),
          command BLOB NOT NULL,entry_id TEXT NOT NULL,revision INTEGER NOT NULL,sequence INTEGER NOT NULL UNIQUE REFERENCES meal_revisions(sequence),
          recorded_at TEXT NOT NULL,FOREIGN KEY(entry_id,revision) REFERENCES meal_revisions(entry_id,revision));
        CREATE INDEX meal_time ON meal_revisions(occurred_key,entry_id);
        CREATE INDEX meal_recorded ON meal_revisions(recorded_key,sequence);
        """
}
