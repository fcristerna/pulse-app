import Foundation

/// One profile per dedicated diary file. No WorkoutStore mutation, archive or network behavior.
/// Keep this instance on one serial owner; separate SQLite connections coordinate writes.
public final class SleepEnergyStore {
    static let applicationID = 0x50534459  // PSDY, deliberately different from PULS.
    static let schemaVersion = 1
    private let database: SQLiteDatabase
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder

    public init(file: URL) throws {
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        database = try SQLiteDatabase(file: file)
        try prepareSchema()
    }

    /// A private-pilot projection whose database, journal and temporary tables stay in memory.
    public init(inMemory: ()) throws {
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        database = try SQLiteDatabase(inMemory: ())
        try prepareSchema()
    }

    public func apply(_ command: SleepEnergyCommand, recordedAt: Date = Date()) throws
        -> SleepEnergyReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(date: recordedAt), beforeCommit: {})
    }
    /// Exact availability text supports closed synthetic fixtures without a Date roundtrip.
    public func apply(_ command: SleepEnergyCommand, recordedAt: String) throws
        -> SleepEnergyReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(recordedAt), beforeCommit: {})
    }
    public func apply(_ command: SleepEnergyCommand, recordedAt: EvidenceInstant) throws
        -> SleepEnergyReceipt
    {
        try apply(command, recordedAt: recordedAt, beforeCommit: {})
    }
    // Same-module native tests stop or throw at this boundary for process durability checks.
    func apply(
        _ command: SleepEnergyCommand, recordedAt: EvidenceInstant,
        beforeCommit: () throws -> Void
    ) throws -> SleepEnergyReceipt {
        let fingerprint = command.fingerprint
        let bytes = try encoder.encode(command)
        guard bytes.count <= 16 * 1024 else {
            throw WorkoutError(
                "diary-command-too-large", "The diary command exceeds its local payload bound.")
        }
        return try database.transaction {
            if let replay = try database.rows(
                """
                SELECT c.command_hash,r.morning_day,r.revision,r.sequence,r.recorded_at
                FROM diary_receipts c JOIN diary_revisions r ON r.sequence = c.sequence WHERE c.action_id = ?
                """, [.text(command.actionID)],
                map: { row in
                    guard try row.blob(0) == fingerprint else {
                        throw WorkoutError(
                            "diary-action-conflict",
                            "This action ID belongs to a different diary request.")
                    }
                    return SleepEnergyReceipt(
                        morningDay: try row.text(1), revision: row.integer(2),
                        sequence: row.integer(3), recordedAt: try EvidenceInstant(row.text(4)),
                        replay: true)
                }
            ).first {
                return replay
            }

            let entry = command.entry
            let dayStart = try SleepEnergyCalendar.start(
                of: entry.morningDay, timeZone: entry.timeZone)
            guard recordedAt >= dayStart else {
                throw WorkoutError(
                    "diary-before-morning",
                    "The report cannot be recorded before its local morning date begins.")
            }
            for endpoint in [entry.estimatedBedtime, entry.estimatedWakeTime].compactMap({ $0 }) {
                guard try EvidenceInstant(endpoint) <= recordedAt else {
                    throw WorkoutError(
                        "diary-future-endpoint",
                        "An estimated past sleep endpoint cannot occur after the report was recorded."
                    )
                }
            }
            if let last = try database.rows(
                "SELECT recorded_at_key FROM diary_revisions ORDER BY sequence DESC LIMIT 1",
                map: { try $0.text(0) }
            ).first {
                guard recordedAt.sortKey >= last else {
                    throw WorkoutError(
                        "diary-backdated-availability",
                        "The recorded time precedes this diary's last accepted action. Check the clock before retrying."
                    )
                }
            }
            let prior = try latest(morningDay: command.morningDay, cutoff: nil, sequence: nil)
            let revision: Int
            switch command.kind {
            case .record:
                guard prior == nil else {
                    throw WorkoutError(
                        "diary-day-exists",
                        "This morning already has a report. Correct its current revision.")
                }
                revision = 1
                try database.run(
                    "INSERT INTO diary_days(morning_day,time_zone) VALUES (?,?)",
                    [.text(entry.morningDay), .text(entry.timeZone)])
            case .correct:
                guard let prior else {
                    throw WorkoutError("diary-not-found", "The morning report was not found.")
                }
                guard command.expectedRevision == prior.revision else {
                    throw WorkoutError(
                        "stale-diary-revision",
                        "Reload the current morning report before correcting it.")
                }
                guard entry.morningDay == prior.entry.morningDay,
                    entry.timeZone == prior.entry.timeZone
                else {
                    throw WorkoutError(
                        "diary-identity-conflict",
                        "A correction cannot change the original morning date or timezone.")
                }
                revision = prior.revision + 1
            }
            try database.run(
                """
                INSERT INTO diary_revisions(morning_day,revision,action_id,kind,recorded_at_key,recorded_at,payload)
                VALUES (?,?,?,?,?,?,?)
                """,
                [
                    .text(entry.morningDay), .integer(revision), .text(command.actionID),
                    .text(command.kind.rawValue),
                    .text(recordedAt.sortKey), .text(recordedAt.original),
                    .blob(try encoder.encode(entry)),
                ])
            let sequence = try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
            try database.run(
                """
                INSERT INTO diary_receipts(action_id,command_hash,command,morning_day,revision,sequence)
                VALUES (?,?,?,?,?,?)
                """,
                [
                    .text(command.actionID), .blob(fingerprint), .blob(bytes),
                    .text(entry.morningDay), .integer(revision), .integer(sequence),
                ])
            try beforeCommit()
            return SleepEnergyReceipt(
                morningDay: entry.morningDay, revision: revision,
                sequence: sequence, recordedAt: recordedAt, replay: false)
        }
    }

    public func record(for morningDay: String, asOf: String? = nil, asOfSequence: Int? = nil) throws
        -> SleepEnergyRevision?
    {
        _ = try SleepEnergyCalendar.day(morningDay)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction {
            let sequence = try effectiveSequence(cutoff: cutoff, requested: asOfSequence)
            return try latest(morningDay: morningDay, cutoff: cutoff, sequence: sequence)
        }
    }
    public func history(for morningDay: String, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> [SleepEnergyRevision]
    {
        _ = try SleepEnergyCalendar.day(morningDay)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction {
            let sequence = try effectiveSequence(cutoff: cutoff, requested: asOfSequence)
            return try database.rows(
                """
                SELECT r.payload,r.revision,r.sequence,r.recorded_at,r.action_id,r.kind,d.time_zone,r.morning_day,r.recorded_at_key
                FROM diary_revisions r JOIN diary_days d ON d.morning_day = r.morning_day
                WHERE r.morning_day = ? AND r.sequence <= ? ORDER BY r.revision
                """, [.text(morningDay), .integer(sequence)], map: decodeRevision)
        }
    }
    /// Seven calendar labels, including explicit nil records for missing mornings.
    public func week(starting startDay: String, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> SleepEnergyWeek
    {
        _ = try SleepEnergyCalendar.day(startDay)
        let cutoff = try asOf.map(EvidenceInstant.init)
        let days = try (0..<7).map { try SleepEnergyCalendar.nextDay(startDay, adding: $0) }
        return try database.transaction {
            let sequence = try effectiveSequence(cutoff: cutoff, requested: asOfSequence)
            let rows = try days.map { day in
                SleepEnergyDay(
                    morningDay: day,
                    record: try latest(morningDay: day, cutoff: cutoff, sequence: sequence))
            }
            let appliedAt = try database.rows(
                "SELECT recorded_at FROM diary_revisions WHERE sequence <= ? ORDER BY sequence DESC LIMIT 1",
                [.integer(sequence)]
            ) {
                try EvidenceInstant($0.text(0))
            }.first
            return SleepEnergyWeek(
                startDay: startDay, rows: rows, asOf: cutoff ?? appliedAt, asOfSequence: sequence)
        }
    }

    public func verifyIntegrity() throws {
        try database.transaction {
            let integrity = try database.rows("PRAGMA integrity_check") { try $0.text(0) }
            let violations = try database.rows("PRAGMA foreign_key_check") { _ in true }
            guard integrity == ["ok"], violations.isEmpty else {
                throw WorkoutError("invalid-diary-state", "Diary integrity checks failed.")
            }
            let revisions = try database.rows(
                """
                SELECT r.payload,r.revision,r.sequence,r.recorded_at,r.action_id,r.kind,d.time_zone,r.morning_day,r.recorded_at_key
                FROM diary_revisions r JOIN diary_days d ON d.morning_day = r.morning_day ORDER BY r.sequence
                """, map: decodeRevision)
            var heads: [String: SleepEnergyRevision] = [:]
            var previousTime: EvidenceInstant?
            for revision in revisions {
                guard previousTime == nil || revision.recordedAt >= previousTime!,
                    revision.revision == (heads[revision.entry.morningDay]?.revision ?? 0) + 1,
                    revision.kind == (revision.revision == 1 ? .record : .correct),
                    revision.recordedAt
                        >= (try SleepEnergyCalendar.start(
                            of: revision.entry.morningDay, timeZone: revision.entry.timeZone))
                else {
                    throw WorkoutError(
                        "invalid-diary-state",
                        "The diary revision or availability chain is invalid.")
                }
                let receipts = try database.rows(
                    "SELECT command_hash,command,morning_day,revision FROM diary_receipts WHERE sequence = ? AND action_id = ?",
                    [.integer(revision.sequence), .text(revision.actionID)]
                ) {
                    (
                        try $0.blob(0),
                        try decoder.decode(SleepEnergyCommand.self, from: $0.blob(1)),
                        try $0.text(2), $0.integer(3)
                    )
                }
                guard let receipt = receipts.first, receipts.count == 1,
                    receipt.0 == receipt.1.fingerprint, receipt.1.entry == revision.entry,
                    receipt.1.actionID == revision.actionID, receipt.1.kind == revision.kind,
                    receipt.2 == revision.entry.morningDay, receipt.3 == revision.revision,
                    receipt.1.expectedRevision
                        == (revision.revision == 1 ? nil : revision.revision - 1)
                else {
                    throw WorkoutError(
                        "invalid-diary-state", "A diary receipt disagrees with its revision.")
                }
                for endpoint in [revision.entry.estimatedBedtime, revision.entry.estimatedWakeTime]
                    .compactMap({ $0 })
                {
                    guard try EvidenceInstant(endpoint) <= revision.recordedAt else {
                        throw WorkoutError(
                            "invalid-diary-state",
                            "A diary endpoint occurs after its recorded availability.")
                    }
                }
                heads[revision.entry.morningDay] = revision; previousTime = revision.recordedAt
            }
            let receiptCount = try database.rows("SELECT COUNT(*) FROM diary_receipts") {
                $0.integer(0)
            }.first!
            let dayCount = try database.rows("SELECT COUNT(*) FROM diary_days") { $0.integer(0) }
                .first!
            guard receiptCount == revisions.count, dayCount == heads.count else {
                throw WorkoutError(
                    "invalid-diary-state", "The diary contains orphaned dates or receipts.")
            }
        }
    }

    private func effectiveSequence(cutoff: EvidenceInstant?, requested: Int?) throws -> Int {
        let maximum = try database.rows("SELECT COALESCE(MAX(sequence),0) FROM diary_revisions") {
            $0.integer(0)
        }.first!
        let requested = requested ?? maximum
        guard requested >= 0, requested <= maximum else {
            throw WorkoutError(
                "invalid-diary-cutoff", "The diary sequence cutoff is outside accepted history.")
        }
        if let cutoff {
            return try database.rows(
                "SELECT COALESCE(MAX(sequence),0) FROM diary_revisions WHERE sequence <= ? AND recorded_at_key <= ?",
                [.integer(requested), .text(cutoff.sortKey)]
            ) { $0.integer(0) }.first!
        }
        return requested
    }
    private func latest(morningDay: String, cutoff: EvidenceInstant?, sequence: Int?) throws
        -> SleepEnergyRevision?
    {
        // Availability is globally monotonic, so a sequence ceiling also bounds every earlier row.
        try database.rows(
            """
            SELECT r.payload,r.revision,r.sequence,r.recorded_at,r.action_id,r.kind,d.time_zone,r.morning_day,r.recorded_at_key
            FROM diary_revisions r JOIN diary_days d ON d.morning_day = r.morning_day
            WHERE r.morning_day = ? AND r.sequence <= ? AND r.recorded_at_key <= ?
            ORDER BY r.sequence DESC LIMIT 1
            """, [.text(morningDay), .integer(sequence ?? Int.max), .text(cutoff?.sortKey ?? "~")],
            map: decodeRevision
        ).first
    }
    private func decodeRevision(_ row: SQLiteStatement) throws -> SleepEnergyRevision {
        let entry = try decoder.decode(SleepEnergyEntry.self, from: row.blob(0))
        let recordedAt = try EvidenceInstant(row.text(3))
        guard entry.timeZone == (try row.text(6)), entry.morningDay == (try row.text(7)),
            recordedAt.sortKey == (try row.text(8)), row.integer(1) > 0, row.integer(2) > 0,
            let kind = SleepEnergyAction(rawValue: try row.text(5))
        else {
            throw WorkoutError(
                "invalid-diary-state", "A diary revision differs from its stored identity.")
        }
        return SleepEnergyRevision(
            entry: entry, revision: row.integer(1), sequence: row.integer(2),
            recordedAt: recordedAt, actionID: try row.text(4), kind: kind)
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
                    "unsupported-diary-schema",
                    "This file is not a supported dedicated Pulse diary.")
            }
            try database.execute(Self.schema)
            try database.execute(
                "PRAGMA application_id = \(Self.applicationID); PRAGMA user_version = \(Self.schemaVersion);"
            )
        }
    }
    private static let schema = """
        CREATE TABLE diary_days (
            morning_day TEXT PRIMARY KEY NOT NULL,
            time_zone TEXT NOT NULL
        );
        CREATE TABLE diary_revisions (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            morning_day TEXT NOT NULL REFERENCES diary_days(morning_day),
            revision INTEGER NOT NULL CHECK(revision > 0),
            action_id TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL CHECK(kind IN ('record','correct')),
            recorded_at_key TEXT NOT NULL,
            recorded_at TEXT NOT NULL,
            payload BLOB NOT NULL,
            UNIQUE(morning_day,revision)
        );
        CREATE INDEX diary_availability ON diary_revisions(recorded_at_key,sequence);
        CREATE TABLE diary_receipts (
            action_id TEXT PRIMARY KEY NOT NULL,
            command_hash BLOB NOT NULL CHECK(length(command_hash) = 32),
            command BLOB NOT NULL,
            morning_day TEXT NOT NULL,
            revision INTEGER NOT NULL,
            sequence INTEGER NOT NULL UNIQUE REFERENCES diary_revisions(sequence),
            FOREIGN KEY(morning_day,revision) REFERENCES diary_revisions(morning_day,revision)
        );
        """
}
