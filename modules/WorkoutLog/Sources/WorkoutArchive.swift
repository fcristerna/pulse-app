import CryptoKit
import Foundation

/// A caller assertion for a dedicated synthetic store, reinforced by receipt namespaces.
/// This does not independently establish that arbitrary entered text is fictional.
public enum SyntheticMaintenanceScope: String, Codable, Sendable {
    case pulseDemo = "pulse-demo"
    case integrationTests = "pulse-synthetic-test"
    fileprivate var receiptPrefix: String { rawValue + "." }
    func allowsEvidenceNamespace(_ namespace: String) -> Bool {
        namespace.hasPrefix(rawValue + ".")
            || (self == .integrationTests && namespace == "pulse-demo.synthetic.p3d.v1")
    }
    fileprivate func allowsReceipt(_ id: String) -> Bool {
        id.hasPrefix(receiptPrefix)
            || (self == .integrationTests && id.hasPrefix("pulse-demo.synthetic.p3d.v1.receive."))
    }
}

// Archive format 4 gates v5 optional set payloads. Formats 1/2, 2/3 and 3/4 remain importable.
// The checksum detects corruption; it is not a signature or proof of provenance.
private enum ArchiveLimit {
    static let fileBytes = 8 * 1024 * 1024
    static let payloadBytes = 6 * 1024 * 1024
    static let blobBytes = 256 * 1024
    static let sessions = 1_000
    static let revisions = 10_000
    static let receipts = 20_000
    static let identifierBytes = 512
}

private struct ArchiveKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}

private typealias ArchiveObject = KeyedDecodingContainer<ArchiveKey>

private func archiveObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> ArchiveObject
{
    let object = try decoder.container(keyedBy: ArchiveKey.self)
    let keys = Set(object.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError("invalid-archive", "The archive has missing or unsupported fields.")
    }
    return object
}

private func archiveValue<T: Decodable>(_ type: T.Type, _ key: String, _ object: ArchiveObject)
    throws -> T
{
    try object.decode(type, forKey: ArchiveKey(key))
}

private func archiveOptional<T: Decodable>(_ type: T.Type, _ key: String, _ object: ArchiveObject)
    throws -> T?
{
    try object.decodeIfPresent(type, forKey: ArchiveKey(key))
}

private func archiveArray<T: Decodable>(
    _ type: T.Type, _ key: String, _ object: ArchiveObject, limit: Int
) throws -> [T] {
    var values = try object.nestedUnkeyedContainer(forKey: ArchiveKey(key))
    if let count = values.count, count > limit { throw archiveTooLarge() }
    var result: [T] = []
    while !values.isAtEnd {
        guard result.count < limit else { throw archiveTooLarge() }
        result.append(try values.decode(type))
    }
    return result
}

private func archiveTooLarge() -> WorkoutError {
    WorkoutError(
        "archive-too-large", "This synthetic archive exceeds the demo's size or record limits.")
}

private func invalidArchive(_ message: String) -> WorkoutError {
    WorkoutError("invalid-archive", message)
}
private func byteKey(_ value: String) -> Data { Data(value.utf8) }
private func byteLess(_ left: String, _ right: String) -> Bool {
    left.utf8.lexicographicallyPrecedes(right.utf8)
}

private func databaseText(_ row: SQLiteStatement, _ index: Int32) throws -> String {
    guard case .text(let value) = try row.value(index) else {
        throw WorkoutError("invalid-state", "A database text value has the wrong type.")
    }
    return value
}

private func databaseOptionalText(_ row: SQLiteStatement, _ index: Int32) throws -> String? {
    switch try row.value(index) {
    case .null: return nil
    case .text(let value): return value
    default:
        throw WorkoutError("invalid-state", "An optional database text value has the wrong type.")
    }
}

private func databaseInteger(_ row: SQLiteStatement, _ index: Int32) throws -> Int {
    guard case .integer(let value) = try row.value(index) else {
        throw WorkoutError("invalid-state", "A database integer has the wrong type.")
    }
    return value
}

private func databaseNumber(_ row: SQLiteStatement, _ index: Int32) throws -> Double {
    switch try row.value(index) {
    case .real(let value): return value
    case .integer(let value): return Double(value)
    default: throw WorkoutError("invalid-state", "A database number has the wrong type.")
    }
}

private func databaseOptionalNumber(_ row: SQLiteStatement, _ index: Int32) throws -> Double? {
    if case .null = try row.value(index) { return nil }
    return try databaseNumber(row, index)
}

private func databaseBlob(_ row: SQLiteStatement, _ index: Int32) throws -> Data {
    guard case .blob(let value) = try row.value(index) else {
        throw WorkoutError("invalid-state", "A database payload has the wrong type.")
    }
    return value
}

private func databaseOptionalBlob(_ row: SQLiteStatement, _ index: Int32) throws -> Data? {
    if case .null = try row.value(index) { return nil }
    return try databaseBlob(row, index)
}

private struct ArchiveSession: Codable, Equatable, Sendable {
    let id: String
    let origin: String
    let source: String?
    let externalId: String?
    let observation: Data?
    let observedAt: Double?

    init(_ row: SQLiteStatement) throws {
        id = try databaseText(row, 0); origin = try databaseText(row, 1)
        source = try databaseOptionalText(row, 2); externalId = try databaseOptionalText(row, 3)
        observation = try databaseOptionalBlob(row, 4);
        observedAt = try databaseOptionalNumber(row, 5)
    }

    init(from decoder: Decoder) throws {
        let object = try archiveObject(
            decoder, required: ["id", "origin"],
            optional: ["source", "externalId", "observation", "observedAt"])
        id = try archiveValue(String.self, "id", object);
        origin = try archiveValue(String.self, "origin", object)
        source = try archiveOptional(String.self, "source", object);
        externalId = try archiveOptional(String.self, "externalId", object)
        observation = try archiveOptional(Data.self, "observation", object);
        observedAt = try archiveOptional(Double.self, "observedAt", object)
    }
}

private struct ArchiveRevision: Codable, Equatable, Sendable {
    let sessionId: String
    let version: Int
    let action: String
    let phase: String
    let startedAt: String
    let recordedAt: Double
    let payload: Data

    init(_ row: SQLiteStatement) throws {
        sessionId = try databaseText(row, 0); version = try databaseInteger(row, 1)
        action = try databaseText(row, 2); phase = try databaseText(row, 3);
        startedAt = try databaseText(row, 4)
        recordedAt = try databaseNumber(row, 5); payload = try databaseBlob(row, 6)
    }

    init(from decoder: Decoder) throws {
        let object = try archiveObject(
            decoder,
            required: [
                "sessionId", "version", "action", "phase", "startedAt", "recordedAt", "payload",
            ])
        sessionId = try archiveValue(String.self, "sessionId", object);
        version = try archiveValue(Int.self, "version", object)
        action = try archiveValue(String.self, "action", object);
        phase = try archiveValue(String.self, "phase", object)
        startedAt = try archiveValue(String.self, "startedAt", object);
        recordedAt = try archiveValue(Double.self, "recordedAt", object)
        payload = try archiveValue(Data.self, "payload", object)
    }
}

private struct ArchiveReceipt: Codable, Equatable, Sendable {
    let id: String
    let commandHash: Data
    let sessionId: String
    let revision: Int
    let recordedAt: Double

    init(_ row: SQLiteStatement) throws {
        id = try databaseText(row, 0); commandHash = try databaseBlob(row, 1)
        sessionId = try databaseText(row, 2); revision = try databaseInteger(row, 3);
        recordedAt = try databaseNumber(row, 4)
    }

    init(from decoder: Decoder) throws {
        let object = try archiveObject(
            decoder, required: ["id", "commandHash", "sessionId", "revision", "recordedAt"])
        id = try archiveValue(String.self, "id", object);
        commandHash = try archiveValue(Data.self, "commandHash", object)
        sessionId = try archiveValue(String.self, "sessionId", object);
        revision = try archiveValue(Int.self, "revision", object)
        recordedAt = try archiveValue(Double.self, "recordedAt", object)
    }
}

private struct ArchiveBody: Codable, Equatable, Sendable {
    let sessions: [ArchiveSession]
    let revisions: [ArchiveRevision]
    let receipts: [ArchiveReceipt]
    let evidence: EvidenceArchiveBody?
    let plans: TrainingPlanArchiveBody?

    init(database: SQLiteDatabase) throws {
        sessions = try database.rows(
            "SELECT id,origin,source,external_id,observation,observed_at FROM sessions ORDER BY id COLLATE BINARY"
        ) { try ArchiveSession($0) }
        revisions = try database.rows(
            "SELECT session_id,version,action,phase,started_at,recorded_at,payload FROM revisions ORDER BY session_id COLLATE BINARY,version"
        ) { try ArchiveRevision($0) }
        receipts = try database.rows(
            "SELECT id,command_hash,session_id,revision,recorded_at FROM command_receipts ORDER BY id COLLATE BINARY"
        ) { try ArchiveReceipt($0) }
        evidence = try EvidenceArchiveBody(database: database)
        plans = try TrainingPlanArchiveBody(database: database)
    }

    init(from decoder: Decoder) throws {
        let object = try archiveObject(
            decoder, required: ["sessions", "revisions", "receipts"],
            optional: ["evidence", "plans"])
        sessions = try archiveArray(
            ArchiveSession.self, "sessions", object, limit: ArchiveLimit.sessions)
        revisions = try archiveArray(
            ArchiveRevision.self, "revisions", object, limit: ArchiveLimit.revisions)
        receipts = try archiveArray(
            ArchiveReceipt.self, "receipts", object, limit: ArchiveLimit.receipts)
        evidence = try archiveOptional(EvidenceArchiveBody.self, "evidence", object)
        plans = try archiveOptional(TrainingPlanArchiveBody.self, "plans", object)
    }

    func ordered() -> ArchiveBody {
        ArchiveBody(
            sessions: sessions.sorted { byteLess($0.id, $1.id) },
            revisions: revisions.sorted {
                $0.sessionId.utf8.elementsEqual($1.sessionId.utf8)
                    ? $0.version < $1.version : byteLess($0.sessionId, $1.sessionId)
            },
            receipts: receipts.sorted { byteLess($0.id, $1.id) },
            evidence: (evidence ?? .empty).ordered(), plans: (plans ?? .empty).ordered())
    }

    private init(
        sessions: [ArchiveSession], revisions: [ArchiveRevision], receipts: [ArchiveReceipt],
        evidence: EvidenceArchiveBody?, plans: TrainingPlanArchiveBody?
    ) {
        self.sessions = sessions; self.revisions = revisions; self.receipts = receipts;
        self.evidence = evidence; self.plans = plans
    }
}

private struct ArchiveEnvelope: Codable, Sendable {
    let format: String
    let archiveVersion: Int
    let storeVersion: Int
    let scope: String
    let payload: Data
    let sha256: String

    init(payload: Data, scope: SyntheticMaintenanceScope, storeVersion: Int) {
        format = "pulse-synthetic-workouts"; archiveVersion = 4; self.storeVersion = storeVersion
        self.scope = scope.rawValue; self.payload = payload; sha256 = archiveDigest(payload)
    }

    init(from decoder: Decoder) throws {
        let object = try archiveObject(
            decoder,
            required: ["format", "archiveVersion", "storeVersion", "scope", "payload", "sha256"])
        format = try archiveValue(String.self, "format", object);
        archiveVersion = try archiveValue(Int.self, "archiveVersion", object)
        storeVersion = try archiveValue(Int.self, "storeVersion", object);
        scope = try archiveValue(String.self, "scope", object)
        payload = try archiveValue(Data.self, "payload", object);
        sha256 = try archiveValue(String.self, "sha256", object)
    }
}

private func archiveDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func archiveEncoder() -> JSONEncoder {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return encoder
}

private struct ArchiveRevisionKey: Hashable {
    let session: Data
    let version: Int
}

private struct ArchiveSourceKey: Hashable {
    let source: Data
    let externalId: Data
}

enum WorkoutArchiveMaintenance {
    static func export(
        database: SQLiteDatabase, scope: SyntheticMaintenanceScope?, applicationID: Int,
        storeVersion: Int
    ) throws -> Data {
        let scope = try authorized(scope)
        return try database.transaction {
            try checkDatabase(database, applicationID, storeVersion)
            try checkSourceBounds(database)
            let body = try ArchiveBody(database: database)
            try validate(body, scope)
            try HealthEvidencePersistence.validate(database: database)
            try TrainingPlanPersistence.validate(database: database)
            let payload = try archiveEncoder().encode(body)
            guard payload.count <= ArchiveLimit.payloadBytes else { throw archiveTooLarge() }
            let data = try archiveEncoder().encode(
                ArchiveEnvelope(payload: payload, scope: scope, storeVersion: storeVersion))
            guard data.count <= ArchiveLimit.fileBytes else { throw archiveTooLarge() }
            return data
        }
    }

    static func restore(
        _ data: Data, database: SQLiteDatabase, scope: SyntheticMaintenanceScope?,
        applicationID: Int, storeVersion: Int
    ) throws {
        let scope = try authorized(scope)
        guard data.count <= ArchiveLimit.fileBytes else { throw archiveTooLarge() }
        let body: ArchiveBody
        do {
            let envelope = try JSONDecoder().decode(ArchiveEnvelope.self, from: data)
            guard envelope.format == "pulse-synthetic-workouts",
                ((envelope.archiveVersion == 1 && envelope.storeVersion == 2)
                    || (envelope.archiveVersion == 2 && envelope.storeVersion == 3)
                    || (envelope.archiveVersion == 3 && envelope.storeVersion == 4)
                    || (envelope.archiveVersion == 4 && envelope.storeVersion == storeVersion))
            else {
                throw WorkoutError(
                    "unsupported-archive",
                    "This synthetic archive format or store version is unsupported.")
            }
            guard envelope.scope == scope.rawValue else {
                throw WorkoutError(
                    "synthetic-scope-mismatch",
                    "The archive belongs to another synthetic namespace.")
            }
            guard envelope.payload.count <= ArchiveLimit.payloadBytes else {
                throw archiveTooLarge()
            }
            guard envelope.sha256 == archiveDigest(envelope.payload) else {
                throw invalidArchive("The archive checksum does not match its contents.")
            }
            body = try JSONDecoder().decode(ArchiveBody.self, from: envelope.payload)
            guard
                (envelope.archiveVersion == 1 && body.evidence == nil && body.plans == nil)
                    || (envelope.archiveVersion == 2 && body.evidence != nil && body.plans == nil)
                    || ((envelope.archiveVersion == 3 || envelope.archiveVersion == 4)
                        && body.evidence != nil && body.plans != nil)
            else { throw invalidArchive("Archive evidence version does not match its envelope.") }
            if envelope.archiveVersion <= 3 {
                for revision in body.revisions { try requireLegacyWorkoutPayload(revision.payload) }
            }
            try validate(body, scope)
        } catch let error as WorkoutError { throw error } catch {
            throw invalidArchive("The synthetic archive could not be decoded or validated.")
        }

        try database.transaction {
            try checkDatabase(database, applicationID, storeVersion)
            guard try count(database, "sessions") == 0, try count(database, "revisions") == 0,
                try count(database, "command_receipts") == 0,
                try EvidenceArchiveBody(database: database).isEmpty,
                try TrainingPlanArchiveBody(database: database).isEmpty
            else {
                throw WorkoutError(
                    "restore-destination-not-empty",
                    "Restore requires a clean dedicated synthetic store. Existing entries were not replaced."
                )
            }
            for row in body.sessions {
                try database.run(
                    "INSERT INTO sessions VALUES (?,?,?,?,?,?)",
                    [
                        .text(row.id), .text(row.origin), textValue(row.source),
                        textValue(row.externalId), blobValue(row.observation),
                        numberValue(row.observedAt),
                    ])
            }
            for row in body.revisions {
                try database.run(
                    "INSERT INTO revisions VALUES (?,?,?,?,?,?,?)",
                    [
                        .text(row.sessionId), .integer(row.version),
                        .text(row.action), .text(row.phase), .text(row.startedAt),
                        .real(row.recordedAt), .blob(row.payload),
                    ])
            }
            for row in body.receipts {
                try database.run(
                    "INSERT INTO command_receipts VALUES (?,?,?,?,?)",
                    [
                        .text(row.id), .blob(row.commandHash),
                        .text(row.sessionId), .integer(row.revision), .real(row.recordedAt),
                    ])
            }
            try (body.evidence ?? .empty).insert(into: database)
            try (body.plans ?? .empty).insert(into: database)
            try HealthEvidencePersistence.validate(database: database)
            try TrainingPlanPersistence.validate(database: database)
            try checkDatabase(database, applicationID, storeVersion)
            let restored = try ArchiveBody(database: database)
            try validate(restored, scope)
            let restoredBytes = try archiveEncoder().encode(restored)
            let expectedBytes = try archiveEncoder().encode(body.ordered())
            guard restoredBytes == expectedBytes else {
                throw invalidArchive(
                    "Restored records do not match the archive. Nothing was committed.")
            }
        }
    }

    static func clear(
        database: SQLiteDatabase, scope: SyntheticMaintenanceScope?, applicationID: Int,
        storeVersion: Int
    ) throws {
        let scope = try authorized(scope)
        try database.transaction {
            try checkDatabase(database, applicationID, storeVersion)
            try checkSourceBounds(database)
            try validate(ArchiveBody(database: database), scope)
            guard try count(database, "workout_evidence_links") == 0,
                try count(database, "training_plan_links") == 0
            else {
                throw WorkoutError(
                    "linked-evidence-present",
                    "Workout-only clear would orphan source evidence or an accepted plan. Use the explicit synthetic all-data clear."
                )
            }
            try database.execute(
                "DELETE FROM command_receipts; DELETE FROM revisions; DELETE FROM sessions;")
            try checkDatabase(database, applicationID, storeVersion)
            guard try count(database, "sessions") == 0, try count(database, "revisions") == 0,
                try count(database, "command_receipts") == 0
            else {
                throw WorkoutError(
                    "invalid-state", "Synthetic deletion did not finish. Nothing was committed.")
            }
        }
    }

    static func clearAll(
        database: SQLiteDatabase, scope: SyntheticMaintenanceScope?, applicationID: Int,
        storeVersion: Int
    ) throws {
        let scope = try authorized(scope)
        try database.transaction {
            try checkDatabase(database, applicationID, storeVersion)
            try checkSourceBounds(database)
            try validate(ArchiveBody(database: database), scope)
            try HealthEvidencePersistence.validate(database: database)
            try TrainingPlanPersistence.validate(database: database)
            try database.execute(
                "DELETE FROM training_plan_receipts; DELETE FROM training_plan_links; DELETE FROM training_plan_revisions; DELETE FROM training_plan_items; DELETE FROM workout_evidence_links; DELETE FROM evidence_tombstones; DELETE FROM evidence_objects; DELETE FROM evidence_pages; DELETE FROM evidence_feeds; DELETE FROM command_receipts; DELETE FROM revisions; DELETE FROM sessions;"
            )
            try checkDatabase(database, applicationID, storeVersion)
            guard try count(database, "sessions") == 0,
                try EvidenceArchiveBody(database: database).isEmpty,
                try TrainingPlanArchiveBody(database: database).isEmpty
            else {
                throw WorkoutError("invalid-state", "Synthetic deletion did not complete.")
            }
        }
    }

    private static func authorized(_ scope: SyntheticMaintenanceScope?) throws
        -> SyntheticMaintenanceScope
    {
        guard let scope else {
            throw WorkoutError(
                "synthetic-maintenance-not-authorized",
                "Synthetic maintenance was not explicitly enabled for this dedicated store.")
        }
        return scope
    }

    private static func count(_ database: SQLiteDatabase, _ table: String) throws -> Int {
        try database.rows("SELECT COUNT(*) FROM \(table)") { try databaseInteger($0, 0) }.first!
    }

    private static func checkDatabase(
        _ database: SQLiteDatabase, _ applicationID: Int, _ version: Int
    ) throws {
        let actualID = try database.rows("PRAGMA application_id") { try databaseInteger($0, 0) }
            .first
        let actualVersion = try database.rows("PRAGMA user_version") { try databaseInteger($0, 0) }
            .first
        guard actualID == applicationID, actualVersion == version else {
            throw WorkoutError(
                "unsupported-schema",
                "Synthetic maintenance requires the supported Pulse store format.")
        }
        let integrity = try database.rows("PRAGMA integrity_check") { try databaseText($0, 0) }
        let violations = try database.rows("PRAGMA foreign_key_check") { _ in true }
        guard integrity == ["ok"], violations.isEmpty else {
            throw WorkoutError("invalid-state", "The synthetic store failed integrity checks.")
        }
    }

    private static func checkSourceBounds(_ database: SQLiteDatabase) throws {
        guard try count(database, "sessions") <= ArchiveLimit.sessions,
            try count(database, "revisions") <= ArchiveLimit.revisions,
            try count(database, "command_receipts") <= ArchiveLimit.receipts
        else { throw archiveTooLarge() }
        for (table, column) in [
            ("sessions", "observation"), ("revisions", "payload"),
            ("command_receipts", "command_hash"),
        ] {
            let size = try database.rows("SELECT COALESCE(MAX(length(\(column))),0) FROM \(table)")
            { try databaseInteger($0, 0) }.first!
            guard size <= ArchiveLimit.blobBytes else { throw archiveTooLarge() }
        }
        // Bound aggregate content before materializing rows, not only after JSON encoding.
        var total = 0
        for (table, columns) in [
            ("sessions", ["id", "origin", "source", "external_id", "observation"]),
            ("revisions", ["session_id", "action", "phase", "started_at", "payload"]),
            ("command_receipts", ["id", "command_hash", "session_id"]),
        ] {
            let expression = columns.map { "COALESCE(length(CAST(\($0) AS BLOB)),0)" }.joined(
                separator: "+")
            total += try database.rows("SELECT COALESCE(SUM(\(expression)),0) FROM \(table)") {
                try databaseInteger($0, 0)
            }.first!
            guard total <= ArchiveLimit.payloadBytes else { throw archiveTooLarge() }
        }
    }

    private static func validate(_ body: ArchiveBody, _ scope: SyntheticMaintenanceScope) throws {
        try body.evidence?.validate(scope: scope)
        try body.plans?.validate(scope: scope)
        guard body.sessions.count <= ArchiveLimit.sessions,
            body.revisions.count <= ArchiveLimit.revisions,
            body.receipts.count <= ArchiveLimit.receipts
        else { throw archiveTooLarge() }
        var sessions: [Data: ArchiveSession] = [:]
        var observations: [Data: WorkoutRevision] = [:]
        var sources = Set<ArchiveSourceKey>()
        for row in body.sessions {
            try identifier(row.id)
            let key = byteKey(row.id)
            guard sessions.updateValue(row, forKey: key) == nil else {
                throw invalidArchive("Duplicate session identity.")
            }
            if row.origin == "manual" {
                guard row.source == nil, row.externalId == nil, row.observation == nil,
                    row.observedAt == nil
                else { throw invalidArchive("A manual session contains Watch fields.") }
            } else if row.origin == "apple-watch" {
                guard row.source == "apple-watch", let externalId = row.externalId,
                    let blob = row.observation,
                    !blob.isEmpty, blob.count <= ArchiveLimit.blobBytes,
                    let observedAt = row.observedAt, observedAt.isFinite
                else {
                    throw invalidArchive("A Watch observation is incomplete.")
                }
                try identifier(externalId)
                let observation = try JSONDecoder().decode(WatchObservation.self, from: blob)
                guard observation.source == row.source,
                    observation.externalId.utf8.elementsEqual(externalId.utf8),
                    sources.insert(
                        ArchiveSourceKey(
                            source: byteKey(observation.source), externalId: byteKey(externalId))
                    ).inserted
                else {
                    throw invalidArchive("A Watch source identity is inconsistent or duplicated.")
                }
                observations[key] = try WorkoutRevision(
                    version: 1, phase: .review, action: .receive,
                    activity: observation.activity, startedAt: observation.startedAt,
                    durationMinutes: observation.durationMinutes, exercises: [], feeling: nil)
            } else {
                throw invalidArchive("An unsupported session origin was found.")
            }
        }
        var revisions: [ArchiveRevisionKey: WorkoutRevision] = [:]
        var bySession: [Data: [ArchiveRevision]] = [:]
        for row in body.revisions {
            let session = byteKey(row.sessionId)
            guard sessions[session] != nil, row.recordedAt.isFinite, !row.payload.isEmpty,
                row.payload.count <= ArchiveLimit.blobBytes
            else { throw invalidArchive("A revision has an invalid parent, time or payload.") }
            let revision = try JSONDecoder().decode(WorkoutRevision.self, from: row.payload)
            guard revision.version == row.version, revision.action.rawValue == row.action,
                revision.phase.rawValue == row.phase,
                revision.startedAt.utf8.elementsEqual(row.startedAt.utf8),
                revisions.updateValue(
                    revision, forKey: ArchiveRevisionKey(session: session, version: row.version))
                    == nil
            else {
                throw invalidArchive(
                    "A revision payload differs from its index or repeats an identity.")
            }
            if let original = observations[session] {
                guard revision.activity == original.activity,
                    revision.startedAt == original.startedAt,
                    revision.durationMinutes == original.durationMinutes
                else { throw invalidArchive("A revision changes the original Watch summary.") }
            }
            bySession[session, default: []].append(row)
        }
        for (key, session) in sessions {
            guard let history = bySession[key], !history.isEmpty else {
                throw invalidArchive("A session has no revision history.")
            }
            for (index, row) in history.sorted(by: { $0.version < $1.version }).enumerated() {
                let expected =
                    index == 0
                    ? (session.origin == "manual" ? "create" : "receive")
                    : (session.origin == "apple-watch" && index == 1 ? "review" : "correct")
                guard row.version == index + 1, row.action == expected else {
                    throw invalidArchive("A revision chain is incomplete or has an invalid action.")
                }
            }
        }
        var receiptIDs = Set<Data>()
        var covered = Set<ArchiveRevisionKey>()
        for row in body.receipts {
            try identifier(row.id)
            guard scope.allowsReceipt(row.id) else {
                throw WorkoutError(
                    "synthetic-scope-violation",
                    "This store contains command records outside the explicitly allowed synthetic namespace."
                )
            }
            let key = ArchiveRevisionKey(session: byteKey(row.sessionId), version: row.revision)
            guard row.commandHash.count == 32, row.recordedAt.isFinite, revisions[key] != nil,
                receiptIDs.insert(byteKey(row.id)).inserted
            else {
                throw invalidArchive(
                    "A receipt is duplicated, malformed or references missing work.")
            }
            covered.insert(key)
        }
        guard covered.count == revisions.count else {
            throw invalidArchive("Some revision history has no corresponding command receipt.")
        }
    }

    private static func identifier(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            value.utf8.count <= ArchiveLimit.identifierBytes, !value.contains("\0")
        else {
            throw invalidArchive(
                "An archive identifier is blank or exceeds the supported local format.")
        }
    }

    private static func textValue(_ value: String?) -> SQLiteValue {
        value.map(SQLiteValue.text) ?? .null
    }
    private static func blobValue(_ value: Data?) -> SQLiteValue {
        value.map(SQLiteValue.blob) ?? .null
    }
    private static func numberValue(_ value: Double?) -> SQLiteValue {
        value.map(SQLiteValue.real) ?? .null
    }
}
