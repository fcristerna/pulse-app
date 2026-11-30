import CryptoKit
import Foundation

private struct PlanArchiveKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ text: String) { stringValue = text }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}

struct TrainingPlanArchiveBody: Codable, Equatable, Sendable {
    let tables: [String: [[EvidenceArchiveValue]]]
    static let columns: [(String, [String])] = [
        ("training_plan_items", ["id"]),
        (
            "training_plan_revisions",
            [
                "item_id", "version", "action", "start_at", "end_at", "cancelled", "recorded_at",
                "payload",
            ]
        ),
        ("training_plan_links", ["item_id", "workout_id", "created_version"]),
        (
            "training_plan_receipts",
            [
                "sequence", "action_id", "command_hash", "command", "item_id", "version",
                "workout_id", "workout_revision", "recorded_at",
            ]
        ),
    ]
    static var empty: Self {
        Self(tables: Dictionary(uniqueKeysWithValues: columns.map { ($0.0, []) }))
    }
    var isEmpty: Bool { tables.values.allSatisfy(\.isEmpty) }
    private init(tables: [String: [[EvidenceArchiveValue]]]) { self.tables = tables }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: PlanArchiveKey.self)
        guard Set(c.allKeys.map(\.stringValue)) == ["tables"] else {
            throw WorkoutError("invalid-archive", "Unsupported planning archive fields.")
        }
        tables = try c.decode(
            [String: [[EvidenceArchiveValue]]].self, forKey: PlanArchiveKey("tables"))
    }
    init(database: SQLiteDatabase) throws {
        var result: [String: [[EvidenceArchiveValue]]] = [:]
        var total = 0
        for (table, columns) in Self.columns {
            let count = try database.rows("SELECT COUNT(*) FROM \(table)") { $0.integer(0) }.first!
            guard count <= 10_000 else {
                throw WorkoutError(
                    "archive-too-large", "The synthetic plan archive exceeds its row bound.")
            }
            let expression = columns.map { "COALESCE(length(CAST(\($0) AS BLOB)),0)" }.joined(
                separator: "+")
            total += try database.rows("SELECT COALESCE(SUM(\(expression)),0) FROM \(table)") {
                $0.integer(0)
            }.first!
            guard total <= 6 * 1024 * 1024 else {
                throw WorkoutError("archive-too-large", "The synthetic plan archive is too large.")
            }
            result[table] = try database.rows(
                "SELECT \(columns.joined(separator: ",")) FROM \(table) ORDER BY 1 COLLATE BINARY\(table == "training_plan_revisions" ? ",version" : "")"
            ) { row in
                try columns.indices.map { try EvidenceArchiveValue(row.value(Int32($0))) }
            }
        }
        tables = result
    }
    func ordered() -> Self {
        Self(
            tables: tables.mapValues { rows in
                rows.sorted { a, b in
                    guard let first = a.first, let second = b.first else {
                        return a.count < b.count
                    }
                    switch (first, second) {
                    case (.integer(let x), .integer(let y)): return x < y
                    case (.text(let x), .text(let y)):
                        if x != y { return x.utf8.lexicographicallyPrecedes(y.utf8) }
                        if a.count > 1, b.count > 1, case .integer(let av) = a[1],
                            case .integer(let bv) = b[1]
                        {
                            return av < bv
                        }
                        return false
                    default: return false
                    }
                }
            })
    }
    func validate(scope: SyntheticMaintenanceScope) throws {
        guard Set(tables.keys) == Set(Self.columns.map(\.0)) else {
            throw WorkoutError("invalid-archive", "Unsupported planning archive tables.")
        }
        for (table, columns) in Self.columns {
            guard let rows = tables[table], rows.count <= 10_000,
                rows.allSatisfy({ $0.count == columns.count })
            else {
                throw WorkoutError("invalid-archive", "Invalid planning archive row bounds.")
            }
            for row in rows { for value in row { try value.validate() } }
        }
        for row in tables["training_plan_receipts"]! {
            guard case .text(let actionID) = row[1], actionID.hasPrefix(scope.rawValue + ".") else {
                throw WorkoutError(
                    "synthetic-scope-violation",
                    "Planning actions are outside the authorized synthetic namespace.")
            }
        }
    }
    func insert(into database: SQLiteDatabase) throws {
        for (table, columns) in Self.columns {
            let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ",")
            for row in tables[table]! {
                try database.run(
                    "INSERT INTO \(table) (\(columns.joined(separator: ","))) VALUES (\(placeholders))",
                    row.map(\.sqliteValue))
            }
        }
    }
}

private struct StoredPlanRevision {
    let item: String
    let version: Int
    let action: TrainingPlanAction
    let start: String
    let end: String
    let cancelled: Bool
    let recordedAt: Double
    let session: TrainingPlanSession
}

/// Validate the command ledger, all revision transitions and actual History links.
/// This is structural recovery validation, not archive authenticity or real-data certification.
enum TrainingPlanPersistence {
    static func validate(database: SQLiteDatabase) throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder();
        encoder.outputFormatting = [.sortedKeys]
        func invalid(_ message: String) -> WorkoutError { WorkoutError("invalid-archive", message) }
        func number(_ row: SQLiteStatement, _ index: Int32) throws -> Double {
            switch try row.value(index) {
            case .real(let value): return value
            case .integer(let value): return Double(value)
            default: throw invalid("A planning timestamp has an invalid storage type.")
            }
        }
        func optionalText(_ row: SQLiteStatement, _ index: Int32) throws -> String? {
            switch try row.value(index) {
            case .null: return nil;
            case .text(let value): return value;
            default: throw invalid("Invalid planning text storage.")
            }
        }
        let ids = Set(try database.rows("SELECT id FROM training_plan_items") { try $0.text(0) })
        let revisions = try database.rows(
            "SELECT item_id,version,action,start_at,end_at,cancelled,recorded_at,payload FROM training_plan_revisions ORDER BY item_id,version"
        ) { row in
            guard let action = TrainingPlanAction(rawValue: try row.text(2)),
                [0, 1].contains(row.integer(5))
            else { throw invalid("An accepted plan has an invalid action or cancellation flag.") }
            return StoredPlanRevision(
                item: try row.text(0), version: row.integer(1), action: action,
                start: try row.text(3), end: try row.text(4), cancelled: row.integer(5) == 1,
                recordedAt: try number(row, 6),
                session: try decoder.decode(TrainingPlanSession.self, from: row.blob(7)))
        }
        var byItem: [String: [StoredPlanRevision]] = [:]
        for revision in revisions {
            guard ids.contains(revision.item), revision.session.id == revision.item,
                revision.recordedAt.isFinite,
                revision.start == (try EvidenceInstant(revision.session.start)).sortKey,
                revision.end == (try EvidenceInstant(revision.session.end)).sortKey
            else { throw invalid("A plan revision differs from its immutable index.") }
            byItem[revision.item, default: []].append(revision)
        }
        guard byItem.count == ids.count else {
            throw invalid("An accepted plan has no revision history.")
        }
        for history in byItem.values {
            for (offset, revision) in history.enumerated() {
                guard revision.version == offset + 1,
                    offset == 0
                        ? revision.action == .accept && !revision.cancelled
                        : revision.action != .accept
                else {
                    throw invalid("Planning revisions are not a complete acceptance chain.")
                }
                if offset > 0 {
                    let previous = history[offset - 1]
                    guard !previous.cancelled, previous.action != .saveAndLink,
                        previous.action != .linkExisting,
                        revision.session.id == previous.session.id,
                        revision.session.activity == previous.session.activity,
                        revision.session.strengthFocus == previous.session.strengthFocus,
                        revision.cancelled == (revision.action == .cancel)
                    else {
                        throw invalid(
                            "A planning revision changes a terminal or immutable definition.")
                    }
                    if revision.action != .move {
                        guard revision.session == previous.session else {
                            throw invalid("Only a move may change accepted session time.")
                        }
                    }
                }
            }
        }
        let links = try database.rows(
            "SELECT item_id,workout_id,created_version FROM training_plan_links"
        ) { (try $0.text(0), try $0.text(1), $0.integer(2)) }
        var linked: [String: (String, Int)] = [:]
        for (itemID, workoutID, version) in links {
            guard let history = byItem[itemID], let latest = history.last,
                latest.version == version, [.saveAndLink, .linkExisting].contains(latest.action),
                !latest.cancelled,
                let blob = try database.rows(
                    "SELECT payload FROM revisions WHERE session_id = ? ORDER BY version DESC LIMIT 1",
                    [.text(workoutID)], map: { try $0.blob(0) }
                ).first,
                try decoder.decode(WorkoutRevision.self, from: blob).phase == .saved
            else { throw invalid("A plan link does not reference actual saved History.") }
            linked[itemID] = (workoutID, version)
        }
        for (itemID, history) in byItem {
            if let action = history.last?.action, action == .saveAndLink || action == .linkExisting
            {
                guard linked[itemID] != nil else {
                    throw invalid("A completed linking action has no workout association.")
                }
            }
        }
        let receipts = try database.rows(
            "SELECT sequence,action_id,command_hash,command,item_id,version,workout_id,workout_revision,recorded_at FROM training_plan_receipts ORDER BY sequence"
        ) { row in
            (
                row.integer(0), try row.text(1), try row.blob(2), try row.blob(3), try row.text(4),
                row.integer(5),
                try optionalText(row, 6), row.integer(7), try number(row, 8)
            )
        }
        var covered = Set<String>()
        var acceptedHeads: [String: StoredPlanRevision] = [:]
        for (
            sequence, actionID, hash, bytes, itemID, version, workoutID, workoutVersion, recordedAt
        ) in receipts {
            let command = try decoder.decode(TrainingPlanCommand.self, from: bytes)
            guard sequence > 0, command.actionID == actionID, command.itemID == itemID,
                Data(SHA256.hash(data: try encoder.encode(command))) == hash,
                let history = byItem[itemID], version > 0, version <= history.count,
                covered.insert(itemID + "\0" + String(version)).inserted
            else { throw invalid("A planning receipt is malformed or duplicated.") }
            let revision = history[version - 1]
            guard command.kind == revision.action, recordedAt == revision.recordedAt,
                command.expectedVersion == (version == 1 ? nil : version - 1)
            else { throw invalid("A planning receipt disagrees with its revision.") }
            if command.kind == .accept {
                guard acceptedHeads[itemID] == nil, command.session == revision.session else {
                    throw invalid("An acceptance receipt changed its accepted definition.")
                }
            } else {
                guard acceptedHeads[itemID]?.version == version - 1 else {
                    throw invalid("Planning action order is incomplete.")
                }
            }
            if command.kind == .move {
                guard command.start == revision.session.start, command.end == revision.session.end
                else { throw invalid("A move receipt disagrees with accepted time.") }
            }
            if command.kind == .accept || command.kind == .move {
                for (otherID, other) in acceptedHeads
                where otherID != itemID && !other.cancelled && other.action != .saveAndLink
                    && other.action != .linkExisting
                {
                    guard revision.start >= other.end || revision.end <= other.start else {
                        throw invalid("Accepted planning history contains an incomplete overlap.")
                    }
                }
            }
            if command.kind == .saveAndLink {
                guard let workout = command.workout, let workoutID, let link = linked[itemID],
                    link.0 == workoutID, workoutID == workout.sessionId,
                    let actual = try database.rows(
                        "SELECT command_hash,session_id,revision FROM command_receipts WHERE id = ?",
                        [.text(workout.commandId)],
                        map: { (try $0.blob(0), try $0.text(1), $0.integer(2)) }
                    ).first,
                    actual.0 == Data(SHA256.hash(data: try encoder.encode(workout))),
                    actual.1 == workoutID, actual.2 == workoutVersion
                else { throw invalid("An atomic planned workout receipt is inconsistent.") }
            } else {
                guard workoutID == nil else {
                    throw invalid("A plan-only action contains a workout write receipt.")
                }
                if command.kind == .linkExisting {
                    guard command.workoutID == linked[itemID]?.0 else {
                        throw invalid("An existing-workout link differs from its accepted command.")
                    }
                }
            }
            acceptedHeads[itemID] = revision
        }
        guard covered.count == revisions.count else {
            throw invalid("Some planning history has no durable action receipt.")
        }
    }
}
