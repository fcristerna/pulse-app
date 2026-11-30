import CryptoKit
import Foundation

public struct WorkoutReceipt: Encodable, Sendable {
    public let ok = true
    public let sessionId: String
    public let revision: Int
    public let replay: Bool
}

public struct WorkoutHistoryEntry: Encodable, Sendable {
    public let id: String
    public let origin: String
    public let revision: WorkoutRevision
    public let observation: WatchObservation?
    public let evidenceTiming: WorkoutEvidenceTiming?
    public let sourceRemoved: Bool
}

public struct WorkoutLog: Encodable, Sendable {
    public let history: [WorkoutHistoryEntry]
    public let inbox: [WorkoutHistoryEntry]
}

/// Use from one serial owner, such as an actor in the app. SQLite coordinates
/// writes made through separate connections to the same file.
public final class WorkoutStore {
    static let applicationID = 0x50554C53  // PULS
    // Version 5 gates explicit optional set payloads; physical rows and old BLOBs stay intact.
    static let currentSchemaVersion = 5
    let database: SQLiteDatabase
    let decoder = JSONDecoder()
    let encoder: JSONEncoder
    let syntheticMaintenance: SyntheticMaintenanceScope?

    public init(file: URL, syntheticMaintenance: SyntheticMaintenanceScope? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        self.syntheticMaintenance = syntheticMaintenance
        database = try SQLiteDatabase(file: file)
        try prepareSchema()
    }

    /// Success is returned only after the event (if any) and receipt commit.
    public func apply(_ command: WorkoutCommand) throws -> WorkoutReceipt {
        try apply(command, beforeCommit: {})
    }

    // The test CLI pauses at this boundary to model an actual process loss.
    func apply(_ command: WorkoutCommand, beforeCommit: () -> Void) throws -> WorkoutReceipt {
        return try database.transaction {
            let outcome = try applyWithinTransaction(
                command, recordedAt: Date().timeIntervalSince1970)
            beforeCommit()
            return outcome
        }
    }

    // Caller owns the transaction. Used by atomic evidence/workout handoff.
    func applyWithinTransaction(_ command: WorkoutCommand, recordedAt: Double) throws
        -> WorkoutReceipt
    {
        let fingerprint = Data(SHA256.hash(data: try encoder.encode(command)))
        if let receipt = try existingReceipt(command, fingerprint: fingerprint) { return receipt }
        let outcome = try record(command, recordedAt: recordedAt)
        try database.run(
            "INSERT INTO command_receipts (id,command_hash,session_id,revision,recorded_at) VALUES (?,?,?,?,?)",
            [
                .text(command.commandId), .blob(fingerprint), .text(outcome.sessionId),
                .integer(outcome.revision), .real(recordedAt),
            ])
        return outcome
    }

    /// One snapshot of the latest revision for each session, split by review status.
    public func log(limit: Int = 50, offset: Int = 0) throws -> WorkoutLog {
        guard (1...200).contains(limit), offset >= 0, offset <= Int.max - limit else {
            throw WorkoutError("invalid-input", "History requires a valid page size and offset.")
        }
        let entries = try database.rows(
            """
            WITH current AS (
                SELECT s.id, s.origin, r.payload, s.observation, r.phase,
                       ROW_NUMBER() OVER (
                           PARTITION BY r.phase ORDER BY RTRIM(r.started_at, 'Z') DESC, s.id
                       ) AS position
                FROM sessions s
                JOIN revisions r ON r.session_id = s.id
                LEFT JOIN workout_evidence_links l ON l.session_id = s.id
                LEFT JOIN evidence_tombstones t ON t.object_key = l.object_key
                WHERE NOT (r.phase = 'review' AND t.object_key IS NOT NULL)
                  AND r.version = (
                    SELECT MAX(h.version) FROM revisions h WHERE h.session_id = s.id
                )
            )
            SELECT id, origin, payload, observation
            FROM current
            WHERE position > ? AND position <= ?
            ORDER BY phase, position
            """, [.integer(offset), .integer(offset + limit)]
        ) { row in
            let id = try row.text(0)
            let timing = try workoutEvidenceState(sessionID: id)
            return WorkoutHistoryEntry(
                id: id, origin: try row.text(1),
                revision: try decode(WorkoutRevision.self, row.blob(2)),
                observation: try decodeObservation(row.optionalBlob(3)),
                evidenceTiming: timing.timing, sourceRemoved: timing.removed)
        }
        return WorkoutLog(
            history: entries.filter { $0.revision.phase == .saved },
            inbox: entries.filter { $0.revision.phase == .review })
    }

    public func revisions(sessionId: String) throws -> [WorkoutRevision] {
        try database.rows(
            "SELECT payload FROM revisions WHERE session_id = ? ORDER BY version",
            [.text(sessionId)]
        ) { try decode(WorkoutRevision.self, $0.blob(0)) }
    }

    public func verifyIntegrity() throws {
        let integrity = try database.rows("PRAGMA integrity_check") { try $0.text(0) }
        let violations = try database.rows("PRAGMA foreign_key_check") { _ in true }
        guard integrity == ["ok"], violations.isEmpty else {
            throw WorkoutError("invalid-state", "Database integrity checks failed.")
        }
    }

    /// Explicitly scoped synthetic archive, preserving legacy command fingerprints.
    public func exportArchive() throws -> Data {
        try WorkoutArchiveMaintenance.export(
            database: database, scope: syntheticMaintenance,
            applicationID: Self.applicationID, storeVersion: Self.currentSchemaVersion)
    }

    /// Restores only into an empty dedicated store. It never replaces existing records.
    public func restoreArchive(_ data: Data) throws {
        try WorkoutArchiveMaintenance.restore(
            data, database: database, scope: syntheticMaintenance,
            applicationID: Self.applicationID, storeVersion: Self.currentSchemaVersion)
    }

    /// Logical deletion of the scoped workout rows; not secure physical erasure or export deletion.
    public func clearSyntheticWorkouts() throws {
        try WorkoutArchiveMaintenance.clear(
            database: database, scope: syntheticMaintenance,
            applicationID: Self.applicationID, storeVersion: Self.currentSchemaVersion)
    }

    /// Logical deletion of all explicitly scoped synthetic lifecycle data.
    public func clearSyntheticData() throws {
        try WorkoutArchiveMaintenance.clearAll(
            database: database, scope: syntheticMaintenance,
            applicationID: Self.applicationID, storeVersion: Self.currentSchemaVersion)
    }

    private func prepareSchema() throws {
        try database.transaction {
            let identity = try database.rows("PRAGMA application_id") { $0.integer(0) }.first
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first
            switch (identity, version) {
            case (Self.applicationID, Self.currentSchemaVersion):
                return
            case (Self.applicationID, 1), (Self.applicationID, 2):
                // Additive migration: no legacy BLOB re-encoding, backfill or hash changes.
                try verifyIntegrity()
                try verifyLegacyPayloads()
                try database.execute(Self.evidenceSchemaV3)
                try database.execute(Self.trainingPlanSchemaV4)
                try verifyIntegrity()
                try database.execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            case (Self.applicationID, 3):
                try verifyIntegrity()
                try verifyLegacyPayloads()
                try database.execute(Self.trainingPlanSchemaV4)
                try verifyIntegrity()
                try database.execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            case (Self.applicationID, 4):
                // Capability migration only. Do not regenerate observations, revisions or receipts.
                try verifyIntegrity()
                try verifyLegacyPayloads()
                try database.execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            case (0, 0):
                let userObjects = try database.rows(
                    "SELECT COUNT(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'"
                ) { $0.integer(0) }.first
                guard userObjects == 0 else {
                    throw WorkoutError(
                        "unsupported-schema", "The selected database does not belong to Pulse.")
                }
                try database.execute(Self.schemaV2)
                try database.execute(Self.evidenceSchemaV3)
                try database.execute(Self.trainingPlanSchemaV4)
                try database.execute(
                    "PRAGMA application_id = \(Self.applicationID); PRAGMA user_version = \(Self.currentSchemaVersion);"
                )
            default:
                throw WorkoutError(
                    "unsupported-schema", "This Pulse database version is unsupported.")
            }
        }
    }

    private func verifyLegacyPayloads() throws {
        _ = try database.rows("SELECT payload FROM revisions") { row in
            try requireLegacyWorkoutPayload(row.blob(0))
        }
    }

    private func existingReceipt(_ command: WorkoutCommand, fingerprint: Data) throws
        -> WorkoutReceipt?
    {
        try database.rows(
            "SELECT command_hash, session_id, revision FROM command_receipts WHERE id = ?",
            [.text(command.commandId)]
        ) { row in
            guard try row.blob(0) == fingerprint else {
                throw WorkoutError(
                    "command-conflict", "This command ID already belongs to a different request.")
            }
            return WorkoutReceipt(
                sessionId: try row.text(1), revision: row.integer(2), replay: true)
        }.first
    }

    private func record(_ command: WorkoutCommand, recordedAt: Double) throws -> WorkoutReceipt {
        if let incoming = command.observation, let matching = try match(incoming) {
            return matching
        }

        let prior = try database.rows(
            """
            SELECT r.payload, s.observation
            FROM revisions r JOIN sessions s ON s.id = r.session_id
            WHERE r.session_id = ?
            ORDER BY r.version DESC LIMIT 1
            """, [.text(command.sessionId)]
        ) { row in
            (
                try decode(WorkoutRevision.self, row.blob(0)),
                try decodeObservation(row.optionalBlob(1))
            )
        }.first

        let revision = try command.nextRevision(from: prior?.0, original: prior?.1)
        if prior == nil {
            try insertSession(
                id: command.sessionId, observation: command.observation, recordedAt: recordedAt)
        }
        try database.run(
            """
            INSERT INTO revisions (session_id, version, action, phase, started_at, recorded_at, payload)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(command.sessionId), .integer(revision.version),
                .text(revision.action.rawValue),
                .text(revision.phase.rawValue), .text(revision.startedAt), .real(recordedAt),
                .blob(try encoder.encode(revision)),
            ]
        )
        return WorkoutReceipt(
            sessionId: command.sessionId, revision: revision.version, replay: false)
    }

    private func match(_ incoming: WatchObservation) throws -> WorkoutReceipt? {
        try database.rows(
            "SELECT id, observation FROM sessions WHERE source = ? AND external_id = ?",
            [.text(incoming.source), .text(incoming.externalId)]
        ) { row in
            let saved = try decode(WatchObservation.self, row.blob(1))
            guard saved.matches(incoming) else {
                throw WorkoutError(
                    "source-conflict", "This source identity already has a different observation.")
            }
            return WorkoutReceipt(sessionId: try row.text(0), revision: 1, replay: true)
        }.first
    }

    private func insertSession(id: String, observation: WatchObservation?, recordedAt: Double)
        throws
    {
        let source: [SQLiteValue]
        if let observation {
            source = [
                .text("apple-watch"), .text(observation.source), .text(observation.externalId),
                .blob(try encoder.encode(observation)), .real(recordedAt),
            ]
        } else {
            source = [.text("manual"), .null, .null, .null, .null]
        }
        try database.run(
            "INSERT INTO sessions (id, origin, source, external_id, observation, observed_at) VALUES (?, ?, ?, ?, ?, ?)",
            [.text(id)] + source
        )
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw WorkoutError("invalid-state", "A stored workout payload is invalid.")
        }
    }

    private func decodeObservation(_ data: Data?) throws -> WatchObservation? {
        try data.map { try decode(WatchObservation.self, $0) }
    }

    // Layout is identical to v1; only the explicitly gated JSON payload capability changed.
    private static let schemaV2 = """
        CREATE TABLE sessions (
            id TEXT PRIMARY KEY NOT NULL,
            origin TEXT NOT NULL,
            source TEXT,
            external_id TEXT,
            observation BLOB,
            observed_at REAL,
            UNIQUE (source, external_id),
            CHECK (
                (origin = 'manual' AND source IS NULL AND external_id IS NULL
                    AND observation IS NULL AND observed_at IS NULL)
                OR (origin = 'apple-watch' AND source IS 'apple-watch' AND external_id IS NOT NULL
                    AND observation IS NOT NULL AND observed_at IS NOT NULL)
            )
        );
        CREATE TABLE revisions (
            session_id TEXT NOT NULL REFERENCES sessions(id),
            version INTEGER NOT NULL CHECK (version > 0),
            action TEXT NOT NULL CHECK (action IN ('create', 'receive', 'review', 'correct')),
            phase TEXT NOT NULL CHECK (phase IN ('review', 'saved')),
            started_at TEXT NOT NULL,
            recorded_at REAL NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY (session_id, version)
        );
        CREATE TABLE command_receipts (
            id TEXT PRIMARY KEY NOT NULL,
            command_hash BLOB NOT NULL CHECK (length(command_hash) = 32),
            session_id TEXT NOT NULL,
            revision INTEGER NOT NULL,
            recorded_at REAL NOT NULL,
            FOREIGN KEY (session_id, revision) REFERENCES revisions(session_id, version)
        );
        """
}
