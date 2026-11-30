import Foundation

/// A dedicated single-profile manual-weight file. No WorkoutStore, diary, pilot or archive mutation.
/// Use one serial owner per instance; independent connections serialize writes through SQLite.
public final class BodyWeightStore {
    static let applicationID = 0x50425754  // PBWT: not a workout, diary or pilot database.
    static let schemaVersion = 1
    private let database: SQLiteDatabase
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder

    public init(file: URL) throws {
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        database = try SQLiteDatabase(file: file)
        try prepareSchema()
    }
    /// No schema creation/migration or seed writes. Reuses the exact snapshot and decoder.
    public init(existingReadOnlyFile file: URL) throws {
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        database = try SQLiteDatabase(existingReadOnlyFile: file)
        try database.transaction(deferred: true) {
            let identity = try database.rows("PRAGMA application_id") { $0.integer(0) }.first
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first
            guard identity == Self.applicationID, version == Self.schemaVersion else {
                throw WorkoutError(
                    "unsupported-body-weight-schema",
                    "The existing file is not a supported weight journal.")
            }
            func normalized(_ text: String) -> String {
                text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
            let actual = try database.rows(
                "SELECT sql FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'",
                map: { normalized(try $0.text(0)) }
            ).sorted()
            let expected = Self.schema.split(separator: ";").map { normalized(String($0)) }.filter {
                !$0.isEmpty
            }.sorted()
            guard actual == expected else {
                throw WorkoutError(
                    "unsupported-body-weight-schema",
                    "The existing weight schema differs from this reader.")
            }
            let count = try database.rows("SELECT COUNT(*) FROM weight_revisions") { $0.integer(0) }
                .first!
            guard count <= 2_048 else {
                throw WorkoutError(
                    "body-weight-read-bound", "The existing history exceeds this bounded reader.")
            }
        }
        try verifyIntegrity()
    }

    public init(inMemory: ()) throws {
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        database = try SQLiteDatabase(inMemory: ())
        try prepareSchema()
    }
    public func apply(_ command: BodyWeightCommand, recordedAt: String) throws -> BodyWeightReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(recordedAt), beforeCommit: {})
    }
    public func apply(_ command: BodyWeightCommand, recordedAt: Date = Date()) throws
        -> BodyWeightReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(date: recordedAt), beforeCommit: {})
    }
    /// Same-module synthetic harness seam; a receipt is returned only after the transaction commits.
    func apply(
        _ command: BodyWeightCommand, recordedAt: EvidenceInstant,
        beforeCommit: () throws -> Void
    ) throws -> BodyWeightReceipt {
        let fingerprint = command.fingerprint
        let bytes = try encoder.encode(command)
        guard bytes.count <= 16 * 1024 else {
            throw WorkoutError(
                "body-weight-command-too-large",
                "The weight command exceeds its local payload bound.")
        }
        return try database.transaction {
            if let receipt = try database.rows(
                """
                SELECT c.command_hash,r.measurement_id,r.revision,r.sequence,r.recorded_at
                FROM weight_receipts c JOIN weight_revisions r ON r.sequence=c.sequence WHERE c.action_id=?
                """, [.text(command.actionID)],
                map: { row in
                    guard try row.blob(0) == fingerprint else {
                        throw WorkoutError(
                            "body-weight-action-conflict",
                            "This action ID belongs to a different weight request.")
                    }
                    return BodyWeightReceipt(
                        measurementID: try row.text(1), revision: row.integer(2),
                        sequence: row.integer(3),
                        recordedAt: try EvidenceInstant(row.text(4)), replay: true)
                }
            ).first {
                return receipt
            }

            if let last = try database.rows(
                "SELECT recorded_at_key FROM weight_revisions ORDER BY sequence DESC LIMIT 1",
                map: { try $0.text(0) }
            ).first {
                guard recordedAt.sortKey >= last else {
                    throw WorkoutError(
                        "body-weight-backdated-availability",
                        "The recorded time precedes the last accepted weight action. Check the clock before retrying."
                    )
                }
            }
            let prior = try latest(id: command.measurementID, sequence: Int.max)
            let entry: BodyWeightEntry
            let revision: Int
            switch command.kind {
            case .record:
                guard prior == nil else {
                    throw WorkoutError(
                        "body-weight-exists",
                        "This measurement ID already exists. Correct its current revision.")
                }
                entry = command.entry!; revision = 1
                try database.run(
                    "INSERT INTO weight_measurements(measurement_id) VALUES (?)",
                    [.text(command.measurementID)])
            case .correct, .void:
                guard let prior else {
                    throw WorkoutError(
                        "body-weight-not-found", "The weight measurement was not found.")
                }
                guard command.expectedRevision == prior.revision else {
                    throw WorkoutError(
                        "stale-body-weight-revision",
                        "Reload the current reading before changing it.")
                }
                guard !prior.isVoided else {
                    throw WorkoutError(
                        "body-weight-voided",
                        "A voided measurement cannot be changed or restored. Record a new reading instead."
                    )
                }
                entry = command.entry ?? prior.entry; revision = prior.revision + 1
            }
            guard try EvidenceInstant(entry.measuredAt) <= recordedAt else {
                throw WorkoutError(
                    "body-weight-future-measurement",
                    "A measurement cannot occur after its recorded availability.")
            }
            try database.run(
                """
                INSERT INTO weight_revisions(measurement_id,revision,action_id,kind,recorded_at_key,recorded_at,
                    measured_at_key,measured_day,payload) VALUES (?,?,?,?,?,?,?,?,?)
                """,
                [
                    .text(command.measurementID), .integer(revision), .text(command.actionID),
                    .text(command.kind.rawValue),
                    .text(recordedAt.sortKey), .text(recordedAt.original),
                    .text(try EvidenceInstant(entry.measuredAt).sortKey),
                    .text(entry.measuredDay), .blob(try encoder.encode(entry)),
                ])
            let sequence = try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
            try database.run(
                """
                INSERT INTO weight_receipts(action_id,command_hash,command,measurement_id,revision,sequence) VALUES (?,?,?,?,?,?)
                """,
                [
                    .text(command.actionID), .blob(fingerprint), .blob(bytes),
                    .text(command.measurementID), .integer(revision), .integer(sequence),
                ])
            try beforeCommit()
            return BodyWeightReceipt(
                measurementID: command.measurementID, revision: revision, sequence: sequence,
                recordedAt: recordedAt, replay: false)
        }
    }

    /// Returns the latest revision including an explicit void, so a removed reading is distinguishable from no record.
    public func record(for measurementID: String, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> BodyWeightRevision?
    {
        try weightID(measurementID)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            try latest(
                id: measurementID,
                sequence: effectiveSequence(cutoff: cutoff, requested: asOfSequence))
        }
    }
    public func history(for measurementID: String, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> [BodyWeightRevision]
    {
        try weightID(measurementID)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            let sequence = try effectiveSequence(cutoff: cutoff, requested: asOfSequence)
            return try database.rows(
                Self.select + " WHERE measurement_id=? AND sequence<=? ORDER BY revision",
                [.text(measurementID), .integer(sequence)], map: decodeRevision)
        }
    }
    /// Inclusive local date labels. Every row retains its own named timezone; no missing-date value is invented.
    public func snapshot(
        fromDay: String, throughDay: String, asOf: String? = nil,
        asOfSequence: Int? = nil
    ) throws -> BodyWeightSnapshot {
        try BodyWeightCalendar.validate(day: fromDay);
        try BodyWeightCalendar.validate(day: throughDay)
        guard fromDay <= throughDay else {
            throw WorkoutError(
                "invalid-body-weight-range", "The weight history date range is reversed.")
        }
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            let sequence = try effectiveSequence(cutoff: cutoff, requested: asOfSequence)
            let records = try database.rows(
                Self.select + """
                    WHERE sequence IN (SELECT MAX(sequence) FROM weight_revisions WHERE sequence<=? GROUP BY measurement_id)
                    AND kind!='void' AND measured_day>=? AND measured_day<=?
                    ORDER BY measured_at_key,measurement_id COLLATE BINARY
                    """, [.integer(sequence), .text(fromDay), .text(throughDay)],
                map: decodeRevision)
            let appliedAt = try database.rows(
                "SELECT recorded_at FROM weight_revisions WHERE sequence<=? ORDER BY sequence DESC LIMIT 1",
                [.integer(sequence)]
            ) {
                try EvidenceInstant($0.text(0))
            }.first
            return BodyWeightSnapshot(
                fromDay: fromDay, throughDay: throughDay, records: records,
                asOf: cutoff ?? appliedAt, asOfSequence: sequence)
        }
    }

    public func verifyIntegrity() throws {
        try database.transaction(deferred: true) {
            guard try database.rows("PRAGMA integrity_check", map: { try $0.text(0) }) == ["ok"],
                try database.rows("PRAGMA foreign_key_check", map: { _ in true }).isEmpty
            else {
                throw WorkoutError(
                    "invalid-body-weight-state", "Weight database integrity checks failed.")
            }
            let records = try database.rows(Self.select + " ORDER BY sequence", map: decodeRevision)
            var heads: [Data: BodyWeightRevision] = [:]
            var previousTime: EvidenceInstant?
            for record in records {
                let key = Data(record.entry.measurementID.utf8),
                    prior = heads[Data(record.entry.measurementID.utf8)]
                guard previousTime == nil || record.recordedAt >= previousTime!,
                    record.revision == (prior?.revision ?? 0) + 1, prior?.isVoided != true,
                    record.kind == (record.revision == 1 ? .record : record.kind),
                    record.revision == 1 || record.kind != .record,
                    try EvidenceInstant(record.entry.measuredAt) <= record.recordedAt
                else {
                    throw WorkoutError(
                        "invalid-body-weight-state",
                        "The weight revision or availability chain is invalid.")
                }
                let receipts = try database.rows(
                    "SELECT command_hash,command,measurement_id,revision FROM weight_receipts WHERE sequence=? AND action_id=?",
                    [.integer(record.sequence), .text(record.actionID)]
                ) {
                    (
                        try $0.blob(0),
                        try decoder.decode(BodyWeightCommand.self, from: $0.blob(1)),
                        try $0.text(2), $0.integer(3)
                    )
                }
                guard receipts.count == 1, let receipt = receipts.first,
                    receipt.0 == receipt.1.fingerprint,
                    weightSameID(receipt.1.actionID, record.actionID),
                    receipt.1.kind == record.kind,
                    weightSameID(receipt.1.measurementID, record.entry.measurementID),
                    weightSameID(receipt.2, record.entry.measurementID),
                    receipt.3 == record.revision,
                    receipt.1.expectedRevision == (record.revision == 1 ? nil : record.revision - 1)
                else {
                    throw WorkoutError(
                        "invalid-body-weight-state", "A weight receipt disagrees with its revision."
                    )
                }
                let expectedEntry = receipt.1.entry ?? prior?.entry
                guard let expectedEntry,
                    try encoder.encode(expectedEntry) == encoder.encode(record.entry)
                else {
                    throw WorkoutError(
                        "invalid-body-weight-state",
                        "A weight revision differs from its accepted request.")
                }
                heads[key] = record; previousTime = record.recordedAt
            }
            let receipts = try database.rows("SELECT COUNT(*) FROM weight_receipts") {
                $0.integer(0)
            }.first!
            let measurements = try database.rows("SELECT COUNT(*) FROM weight_measurements") {
                $0.integer(0)
            }.first!
            guard receipts == records.count, measurements == heads.count else {
                throw WorkoutError(
                    "invalid-body-weight-state",
                    "The weight journal has orphaned measurements or receipts.")
            }
        }
    }
    private static let select =
        "SELECT payload,revision,sequence,recorded_at,action_id,kind,measurement_id,recorded_at_key,measured_at_key,measured_day FROM weight_revisions "
    private func latest(id: String, sequence: Int) throws -> BodyWeightRevision? {
        try database.rows(
            Self.select + " WHERE measurement_id=? AND sequence<=? ORDER BY sequence DESC LIMIT 1",
            [.text(id), .integer(sequence)], map: decodeRevision
        ).first
    }
    private func effectiveSequence(cutoff: EvidenceInstant?, requested: Int?) throws -> Int {
        let maximum = try database.rows("SELECT COALESCE(MAX(sequence),0) FROM weight_revisions") {
            $0.integer(0)
        }.first!
        let ceiling = requested ?? maximum
        guard ceiling >= 0, ceiling <= maximum else {
            throw WorkoutError(
                "invalid-body-weight-cutoff",
                "The sequence cutoff is outside accepted weight history.")
        }
        guard let cutoff else { return ceiling }
        return try database.rows(
            "SELECT COALESCE(MAX(sequence),0) FROM weight_revisions WHERE sequence<=? AND recorded_at_key<=?",
            [.integer(ceiling), .text(cutoff.sortKey)]
        ) { $0.integer(0) }.first!
    }
    private func decodeRevision(_ row: SQLiteStatement) throws -> BodyWeightRevision {
        let entry = try decoder.decode(BodyWeightEntry.self, from: row.blob(0))
        let recordedAt = try EvidenceInstant(row.text(3))
        guard weightSameID(entry.measurementID, try row.text(6)),
            recordedAt.sortKey == (try row.text(7)),
            (try EvidenceInstant(entry.measuredAt).sortKey) == (try row.text(8)),
            entry.measuredDay == (try row.text(9)), row.integer(1) > 0, row.integer(2) > 0,
            let kind = BodyWeightAction(rawValue: try row.text(5))
        else {
            throw WorkoutError(
                "invalid-body-weight-state",
                "A weight revision differs from its stored identity or time.")
        }
        return BodyWeightRevision(
            entry: entry, revision: row.integer(1), sequence: row.integer(2),
            recordedAt: recordedAt,
            actionID: try row.text(4), kind: kind)
    }
    private func prepareSchema() throws {
        try database.transaction {
            let identity = try database.rows("PRAGMA application_id") { $0.integer(0) }.first!
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first!
            if identity == Self.applicationID, version == Self.schemaVersion { return }
            guard identity == 0, version == 0,
                try database.rows(
                    "SELECT COUNT(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'",
                    map: { $0.integer(0) }
                ).first == 0
            else {
                throw WorkoutError(
                    "unsupported-body-weight-schema",
                    "This file is not a supported dedicated Pulse body-weight journal.")
            }
            try database.execute(Self.schema)
            try database.execute(
                "PRAGMA application_id=\(Self.applicationID); PRAGMA user_version=\(Self.schemaVersion);"
            )
        }
    }
    private static let schema = """
        CREATE TABLE weight_measurements(measurement_id TEXT PRIMARY KEY NOT NULL COLLATE BINARY);
        CREATE TABLE weight_revisions(
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            measurement_id TEXT NOT NULL COLLATE BINARY REFERENCES weight_measurements(measurement_id),
            revision INTEGER NOT NULL CHECK(revision>0), action_id TEXT NOT NULL UNIQUE COLLATE BINARY,
            kind TEXT NOT NULL CHECK(kind IN ('record','correct','void')),
            recorded_at_key TEXT NOT NULL, recorded_at TEXT NOT NULL,
            measured_at_key TEXT NOT NULL, measured_day TEXT NOT NULL, payload BLOB NOT NULL,
            UNIQUE(measurement_id,revision)
        );
        CREATE INDEX weight_availability ON weight_revisions(recorded_at_key,sequence);
        CREATE INDEX weight_measurement_history ON weight_revisions(measurement_id,sequence);
        CREATE TABLE weight_receipts(
            action_id TEXT PRIMARY KEY NOT NULL COLLATE BINARY,
            command_hash BLOB NOT NULL CHECK(length(command_hash)=32), command BLOB NOT NULL,
            measurement_id TEXT NOT NULL COLLATE BINARY, revision INTEGER NOT NULL,
            sequence INTEGER NOT NULL UNIQUE REFERENCES weight_revisions(sequence),
            FOREIGN KEY(measurement_id,revision) REFERENCES weight_revisions(measurement_id,revision)
        );
        """
}
