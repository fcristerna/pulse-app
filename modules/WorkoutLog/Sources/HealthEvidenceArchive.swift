import Foundation

// A closed table/column allowlist; no identifiers or SQL arrive from an archive.
struct EvidenceArchiveBody: Codable, Equatable, Sendable {
    var tables: [String: [[EvidenceArchiveValue]]]
    static let columns: [(String, [String])] = [
        ("evidence_feeds", ["id", "payload", "checkpoint", "last_sequence", "last_applied_at"]),
        (
            "evidence_pages",
            [
                "sequence", "feed_id", "page_id", "page_hash", "previous_checkpoint",
                "next_checkpoint", "accepted_at", "payload", "receipt",
            ]
        ),
        (
            "evidence_objects",
            [
                "object_key", "namespace", "family", "object_id", "occurred_at", "normalized",
                "raw", "semantic_hash", "first_sequence", "daily_key", "daily_revision",
            ]
        ),
        ("evidence_tombstones", ["object_key", "key_payload", "first_sequence", "replaced_by"]),
        ("workout_evidence_links", ["session_id", "object_key", "timing"]),
    ]
    static var empty: Self {
        Self(tables: Dictionary(uniqueKeysWithValues: columns.map { ($0.0, []) }))
    }
    var isEmpty: Bool { tables.values.allSatisfy(\.isEmpty) }

    init(tables: [String: [[EvidenceArchiveValue]]]) { self.tables = tables }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: EvidenceArchiveKey.self)
        guard Set(c.allKeys.map(\.stringValue)) == ["tables"] else {
            throw WorkoutError("invalid-archive", "Unsupported evidence archive fields.")
        }
        tables = try c.decode(
            [String: [[EvidenceArchiveValue]]].self, forKey: EvidenceArchiveKey("tables"))
    }

    func ordered() -> Self {
        Self(
            tables: tables.mapValues { rows in
                rows.sorted { left, right in
                    guard let a = left.first, let b = right.first else {
                        return left.count < right.count
                    }
                    switch (a, b) {
                    case (.integer(let x), .integer(let y)): return x < y
                    case (.text(let x), .text(let y)):
                        return x.utf8.lexicographicallyPrecedes(y.utf8)
                    default: return false
                    }
                }
            })
    }

    init(database: SQLiteDatabase) throws {
        var tables: [String: [[EvidenceArchiveValue]]] = [:]
        var totalBytes = 0
        for (table, columns) in Self.columns {
            let count = try database.rows("SELECT COUNT(*) FROM \(table)") { $0.integer(0) }.first!
            guard count <= 25_000 else {
                throw WorkoutError("archive-too-large", "Too many synthetic evidence records.")
            }
            let expression = columns.map { "COALESCE(length(CAST(\($0) AS BLOB)),0)" }.joined(
                separator: "+")
            totalBytes += try database.rows("SELECT COALESCE(SUM(\(expression)),0) FROM \(table)") {
                $0.integer(0)
            }.first!
            guard totalBytes <= 6 * 1024 * 1024 else {
                throw WorkoutError(
                    "archive-too-large", "The synthetic evidence archive is too large.")
            }
            tables[table] = try database.rows(
                "SELECT \(columns.joined(separator: ",")) FROM \(table) ORDER BY 1 COLLATE BINARY"
            ) { row in
                try columns.indices.map { try EvidenceArchiveValue(row.value(Int32($0))) }
            }
        }
        self.tables = tables
    }

    func validate(scope: SyntheticMaintenanceScope) throws {
        guard Set(tables.keys) == Set(Self.columns.map(\.0)) else {
            throw WorkoutError(
                "invalid-archive", "The evidence archive has an unsupported table set.")
        }
        for (table, columns) in Self.columns {
            guard let rows = tables[table], rows.count <= 25_000,
                rows.allSatisfy({ $0.count == columns.count })
            else {
                throw WorkoutError(
                    "invalid-archive", "The evidence archive has invalid row bounds.")
            }
            for row in rows { for value in row { try value.validate() } }
        }
        // The synthetic namespace is a caller assertion, not proof that text is fictional.
        for row in tables["evidence_feeds"]! {
            guard case .blob(let blob) = row[1],
                let feed = try? JSONDecoder().decode(EvidenceFeed.self, from: blob),
                scope.allowsEvidenceNamespace(feed.namespace)
            else {
                throw WorkoutError(
                    "synthetic-scope-violation",
                    "Evidence is outside the authorized synthetic namespace.")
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

private struct EvidenceArchiveKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}

enum EvidenceArchiveValue: Codable, Equatable, Sendable {
    case text(String), integer(Int), realBits(String), blob(Data), null

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: EvidenceArchiveKey.self)
        let kind = try c.decode(String.self, forKey: EvidenceArchiveKey("kind"))
        guard Set(c.allKeys.map(\.stringValue)) == (kind == "null" ? ["kind"] : ["kind", "value"])
        else {
            throw WorkoutError("invalid-archive", "Unsupported typed SQL value fields.")
        }
        let key = EvidenceArchiveKey("value")
        switch kind {
        case "text": self = .text(try c.decode(String.self, forKey: key))
        case "integer": self = .integer(try c.decode(Int.self, forKey: key))
        case "realBits": self = .realBits(try c.decode(String.self, forKey: key))
        case "blob": self = .blob(try c.decode(Data.self, forKey: key))
        case "null": self = .null
        default: throw WorkoutError("invalid-archive", "Unsupported typed SQL value.")
        }
        try validate()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: EvidenceArchiveKey.self)
        let kind: String
        switch self {
        case .text(let value):
            kind = "text"; try c.encode(value, forKey: EvidenceArchiveKey("value"))
        case .integer(let value):
            kind = "integer"; try c.encode(value, forKey: EvidenceArchiveKey("value"))
        case .realBits(let value):
            kind = "realBits"; try c.encode(value, forKey: EvidenceArchiveKey("value"))
        case .blob(let value):
            kind = "blob"; try c.encode(value, forKey: EvidenceArchiveKey("value"))
        case .null: kind = "null"
        }
        try c.encode(kind, forKey: EvidenceArchiveKey("kind"))
    }

    init(_ value: SQLiteValue) throws {
        switch value {
        case .text(let x): self = .text(x)
        case .integer(let x): self = .integer(x)
        case .real(let x): self = .realBits(String(x.bitPattern, radix: 16))
        case .blob(let x): self = .blob(x)
        case .null: self = .null
        }
    }

    func validate() throws {
        switch self {
        case .realBits(let text):
            guard let bits = UInt64(text, radix: 16), Double(bitPattern: bits).isFinite else {
                throw WorkoutError("invalid-archive", "An archived number is invalid.")
            }
        case .blob(let data):
            guard data.count <= 1024 * 1024 else {
                throw WorkoutError(
                    "archive-too-large", "An evidence payload exceeds the archive bound.")
            }
        case .text(let text):
            guard text.utf8.count <= 1024 * 1024 else {
                throw WorkoutError(
                    "archive-too-large", "An evidence text exceeds the archive bound.")
            }
        default: break
        }
    }

    var sqliteValue: SQLiteValue {
        switch self {
        case .text(let x): .text(x)
        case .integer(let x): .integer(x)
        case .realBits(let x): .real(Double(bitPattern: UInt64(x, radix: 16)!))
        case .blob(let x): .blob(x)
        case .null: .null
        }
    }
}
