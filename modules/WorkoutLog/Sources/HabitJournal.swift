import Foundation
import CryptoKit

public enum HabitCommand: Codable, Sendable {
    case define(actionID: String, habitID: String, title: String, timeZone: String)
    case rename(actionID: String, habitID: String, expectedRevision: Int, title: String)
    case archive(actionID: String, habitID: String, expectedRevision: Int)
    case setCompletion(
        actionID: String, habitID: String, day: String, expectedRevision: Int, completed: Bool)

    fileprivate var ids: (action: String, habit: String) {
        switch self {
        case let .define(action, habit, _, _),
            let .rename(action, habit, _, _),
            let .archive(action, habit, _),
            let .setCompletion(action, habit, _, _, _):
            return (action, habit)
        }
    }

    fileprivate func fingerprint() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Data(SHA256.hash(data: try encoder.encode(self)))
    }
}

public struct HabitDefinition: Codable, Sendable {
    public let id: String
    public let title: String
    public let timeZone: String
    public let revision: Int
    public let isArchived: Bool
    public let recordedAt: String

    public init(
        id: String, title: String, timeZone: String, revision: Int, isArchived: Bool,
        recordedAt: String
    ) {
        self.id = id
        self.title = title
        self.timeZone = timeZone
        self.revision = revision
        self.isArchived = isArchived
        self.recordedAt = recordedAt
    }
}

public struct HabitCompletion: Codable, Sendable {
    public let habitID: String
    public let day: String
    public let revision: Int
    public let completed: Bool
    public let recordedAt: String

    public init(habitID: String, day: String, revision: Int, completed: Bool, recordedAt: String) {
        self.habitID = habitID
        self.day = day
        self.revision = revision
        self.completed = completed
        self.recordedAt = recordedAt
    }
}

public struct HabitDailyRow: Codable, Sendable {
    public let definition: HabitDefinition
    public let completion: HabitCompletion?

    public init(definition: HabitDefinition, completion: HabitCompletion?) {
        self.definition = definition
        self.completion = completion
    }
}

public struct HabitReceipt: Codable, Sendable {
    public let actionID: String
    public let habitID: String
    public let revision: Int
    public let recordedAt: String
    public let replay: Bool

    public init(actionID: String, habitID: String, revision: Int, recordedAt: String, replay: Bool)
    {
        self.actionID = actionID
        self.habitID = habitID
        self.revision = revision
        self.recordedAt = recordedAt
        self.replay = replay
    }
}

public actor HabitJournalStore {
    private let db: SQLiteDatabase

    public init(file: URL) throws {
        let database = try SQLiteDatabase(file: file)
        try Self.prepare(database)
        self.db = database
    }

    public init(inMemory: ()) throws {
        let database = try SQLiteDatabase(inMemory: inMemory)
        try Self.prepare(database)
        self.db = database
    }

    public func apply(_ command: HabitCommand, recordedAt: String) throws -> HabitReceipt {
        let ids = command.ids
        try Self.validateText(ids.action, field: "actionID", maxBytes: 128)
        try Self.validateText(ids.habit, field: "habitID", maxBytes: 128)
        switch command {
        case let .define(_, _, title, zone):
            try Self.validateText(title, field: "title", maxBytes: 512)
            try Self.validateText(zone, field: "timeZone", maxBytes: 128)
        case let .rename(_, _, _, title):
            try Self.validateText(title, field: "title", maxBytes: 512)
        case let .setCompletion(_, _, day, _, _):
            try Self.validateDay(day)
        case .archive:
            break
        }

        let digest = try command.fingerprint()
        return try db.transaction(deferred: false) {
            if let receipt = try existingReceipt(actionID: ids.action, digest: digest) {
                return receipt
            }

            let instant = try EvidenceInstant(recordedAt)
            let revision: Int
            switch command {
            case let .define(_, id, title, zone):
                revision = try define(id: id, title: title, zoneName: zone, at: instant)
            case let .rename(_, id, expected, title):
                revision = try reviseDefinition(
                    id: id, expected: expected, newTitle: title, at: instant)
            case let .archive(_, id, expected):
                revision = try reviseDefinition(
                    id: id, expected: expected, newTitle: nil, at: instant)
            case let .setCompletion(_, id, day, expected, completed):
                revision = try setCompletion(
                    id: id, day: day, expected: expected, completed: completed, at: instant)
            }

            try db.run(
                """
                INSERT INTO habit_receipt (action_id, digest, habit_id, revision, recorded_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                [
                    .text(ids.action), .blob(digest), .text(ids.habit), .integer(revision),
                    .text(instant.original),
                ]
            )
            return HabitReceipt(
                actionID: ids.action, habitID: ids.habit, revision: revision,
                recordedAt: instant.original, replay: false
            )
        }
    }

    public func day(_ day: String, limit: Int = 100) throws -> [HabitDailyRow] {
        try Self.validateDay(day)
        return try db.transaction(deferred: true) {
            try readPage(
                """
                SELECT \(Self.definitionColumns), \(Self.completionColumns)
                FROM habit_current AS h
                JOIN habit_definition AS d USING (habit_id, revision)
                LEFT JOIN completion_current AS k ON k.habit_id = h.habit_id AND k.day = ?
                LEFT JOIN habit_completion AS c
                    ON c.habit_id = k.habit_id AND c.day = k.day AND c.revision = k.revision
                WHERE h.created_day <= ? AND (d.archived = 0 OR c.revision IS NOT NULL)
                ORDER BY h.habit_id COLLATE BINARY
                """,
                [.text(day), .text(day)], limit: limit
            ) { row in
                let definition = try Self.readDefinition(row)
                if case .null = try row.value(6) {
                    return HabitDailyRow(definition: definition, completion: nil)
                }
                return HabitDailyRow(
                    definition: definition, completion: try Self.readCompletion(row, at: 6))
            }
        }
    }

    public func definitionHistory(habitID: String, limit: Int = 128) throws -> [HabitDefinition] {
        try Self.validateText(habitID, field: "habitID", maxBytes: 128)
        return try readPage(
            """
            SELECT \(Self.definitionColumns) FROM habit_definition AS d
            WHERE d.habit_id = ? ORDER BY d.revision DESC
            """,
            [.text(habitID)], limit: limit, map: Self.readDefinition
        )
    }

    public func completionHistory(habitID: String, day: String, limit: Int = 128) throws
        -> [HabitCompletion]
    {
        try Self.validateText(habitID, field: "habitID", maxBytes: 128)
        try Self.validateDay(day)
        return try readPage(
            """
            SELECT \(Self.completionColumns) FROM habit_completion AS c
            WHERE c.habit_id = ? AND c.day = ? ORDER BY c.revision DESC
            """,
            [.text(habitID), .text(day)], limit: limit
        ) { try Self.readCompletion($0, at: 0) }
    }

    private static func validateText(_ value: String, field: String, maxBytes: Int) throws {
        guard value.utf8.count <= maxBytes,
            !value.utf8.contains(0),
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw WorkoutError(
                "invalid_text",
                "\(field) must be nonblank, NUL-free, and at most \(maxBytes) UTF-8 bytes.")
        }
    }

    private static func validateDay(_ value: String) throws {
        guard value.utf8.count == 10 else {
            throw WorkoutError("invalid_day", "Use a calendar date in YYYY-MM-DD format.")
        }
        for (index, byte) in value.utf8.enumerated() {
            let valid = (index == 4 || index == 7) ? byte == 45 : (48...57).contains(byte)
            guard valid else {
                throw WorkoutError("invalid_day", "Use a calendar date in YYYY-MM-DD format.")
            }
        }
        _ = try SleepEnergyCalendar.day(value)
    }

    private static func namedZone(_ name: String) throws -> TimeZone {
        guard name == "UTC" || name == "GMT" || TimeZone.knownTimeZoneIdentifiers.contains(name),
            let zone = TimeZone(identifier: name)
        else {
            throw WorkoutError("invalid_zone", "Use a named time zone such as America/Mazatlan.")
        }
        return zone
    }

    private static func nextRevision(current: Int, expected: Int) throws -> Int {
        guard expected == current else {
            throw WorkoutError("stale_revision", "Expected revision \(expected), found \(current).")
        }
        guard current < Int.max else {
            throw WorkoutError("revision_limit", "The revision counter is exhausted.")
        }
        return current + 1
    }

    private func existingReceipt(actionID: String, digest: Data) throws -> HabitReceipt? {
        try db.rows(
            """
            SELECT digest, habit_id, revision, recorded_at FROM habit_receipt
            WHERE action_id = ? LIMIT 1
            """,
            [.text(actionID)]
        ) { row in
            guard case let .blob(saved) = try row.value(0), saved == digest else {
                throw WorkoutError(
                    "action_conflict", "This action ID already belongs to a different command.")
            }
            return HabitReceipt(
                actionID: actionID, habitID: try row.text(1), revision: row.integer(2),
                recordedAt: try row.text(3), replay: true
            )
        }.first
    }

    private typealias CurrentDefinition = (definition: HabitDefinition, createdDay: String)

    private func currentDefinition(_ id: String) throws -> CurrentDefinition? {
        try db.rows(
            """
            SELECT \(Self.definitionColumns), h.created_day
            FROM habit_current AS h JOIN habit_definition AS d USING (habit_id, revision)
            WHERE h.habit_id = ? LIMIT 1
            """,
            [.text(id)]
        ) { row in
            (definition: try Self.readDefinition(row), createdDay: try row.text(6))
        }.first
    }

    private func activeDefinition(_ id: String) throws -> CurrentDefinition {
        guard let current = try currentDefinition(id) else {
            throw WorkoutError("unknown_habit", "The habit does not exist.")
        }
        guard !current.definition.isArchived else {
            throw WorkoutError("archived_habit", "The habit is archived.")
        }
        return current
    }

    private func define(id: String, title: String, zoneName: String, at instant: EvidenceInstant)
        throws -> Int
    {
        let zone = try Self.namedZone(zoneName)
        guard try currentDefinition(id) == nil else {
            throw WorkoutError("habit_exists", "This habit ID is already in use.")
        }
        let definition = HabitDefinition(
            id: id, title: title, timeZone: zoneName, revision: 1, isArchived: false,
            recordedAt: instant.original
        )
        let wholeSecond = try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z")
        try appendDefinition(definition)
        try db.run(
            "INSERT INTO habit_current (habit_id, revision, created_day) VALUES (?, 1, ?)",
            [.text(id), .text(SleepEnergyCalendar.dayString(wholeSecond.date, zone: zone))]
        )
        return 1
    }

    private func reviseDefinition(
        id: String, expected: Int, newTitle: String?, at instant: EvidenceInstant
    ) throws -> Int {
        let previous = try activeDefinition(id).definition
        let revision = try Self.nextRevision(current: previous.revision, expected: expected)
        guard try instant >= EvidenceInstant(previous.recordedAt) else {
            throw WorkoutError(
                "habit-recording-order", "The update time precedes the current habit revision.")
        }
        if let newTitle, newTitle.utf8.elementsEqual(previous.title.utf8) {
            throw WorkoutError("unchanged_title", "The habit already has this title.")
        }
        let definition = HabitDefinition(
            id: id, title: newTitle ?? previous.title, timeZone: previous.timeZone,
            revision: revision, isArchived: newTitle == nil, recordedAt: instant.original
        )
        try appendDefinition(definition)
        try db.run(
            "UPDATE habit_current SET revision = ? WHERE habit_id = ?",
            [.integer(revision), .text(id)]
        )
        return revision
    }

    private func appendDefinition(_ definition: HabitDefinition) throws {
        try db.run(
            """
            INSERT INTO habit_definition (habit_id, title, time_zone, revision, archived, recorded_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            [
                .text(definition.id), .text(definition.title), .text(definition.timeZone),
                .integer(definition.revision), .integer(definition.isArchived ? 1 : 0),
                .text(definition.recordedAt),
            ]
        )
    }

    private func setCompletion(
        id: String, day: String, expected: Int, completed: Bool, at instant: EvidenceInstant
    ) throws -> Int {
        let habit = try activeDefinition(id)
        guard day >= habit.createdDay else {
            throw WorkoutError(
                "before_creation", "The selected day precedes the habit’s local creation date.")
        }
        let start = try SleepEnergyCalendar.start(of: day, timeZone: habit.definition.timeZone)
        guard instant >= start else {
            throw WorkoutError(
                "before_day", "The recording time precedes the start of the selected day.")
        }
        guard try instant >= EvidenceInstant(habit.definition.recordedAt) else {
            throw WorkoutError(
                "habit-recording-order",
                "The check-in update precedes the current habit definition.")
        }

        let previous = try db.rows(
            """
            SELECT \(Self.completionColumns)
            FROM completion_current AS k JOIN habit_completion AS c USING (habit_id, day, revision)
            WHERE k.habit_id = ? AND k.day = ? LIMIT 1
            """,
            [.text(id), .text(day)]
        ) { try Self.readCompletion($0, at: 0) }.first

        let revision = try Self.nextRevision(current: previous?.revision ?? 0, expected: expected)
        if let previous, try instant < EvidenceInstant(previous.recordedAt) {
            throw WorkoutError(
                "habit-recording-order", "The update time precedes the current check-in revision.")
        }
        guard previous != nil || completed else {
            throw WorkoutError("missing_completion", "A first check-in must record a completion.")
        }
        guard previous?.completed != completed else {
            throw WorkoutError("unchanged_completion", "The check-in already has this state.")
        }

        try db.run(
            """
            INSERT INTO habit_completion (habit_id, day, revision, completed, recorded_at)
            VALUES (?, ?, ?, ?, ?)
            """,
            [
                .text(id), .text(day), .integer(revision), .integer(completed ? 1 : 0),
                .text(instant.original),
            ]
        )
        try db.run(
            """
            INSERT INTO completion_current (habit_id, day, revision) VALUES (?, ?, ?)
            ON CONFLICT (habit_id, day) DO UPDATE SET revision = excluded.revision
            """,
            [.text(id), .text(day), .integer(revision)]
        )
        return revision
    }

    private func readPage<T>(
        _ sql: String, _ values: [SQLiteValue], limit: Int, map: (SQLiteStatement) throws -> T
    ) throws -> [T] {
        guard (1...10_000).contains(limit) else {
            throw WorkoutError("invalid_limit", "The read limit must be between 1 and 10000.")
        }
        let result = try db.rows(sql + "\nLIMIT ?", values + [.integer(limit + 1)], map: map)
        guard result.count <= limit else {
            throw WorkoutError("incomplete_result", "The result contains more than \(limit) rows.")
        }
        return result
    }

    private static let definitionColumns =
        "d.habit_id, d.title, d.time_zone, d.revision, d.archived, d.recorded_at"
    private static let completionColumns =
        "c.habit_id, c.day, c.revision, c.completed, c.recorded_at"

    private static func readDefinition(_ row: SQLiteStatement) throws -> HabitDefinition {
        HabitDefinition(
            id: try row.text(0), title: try row.text(1), timeZone: try row.text(2),
            revision: row.integer(3), isArchived: row.integer(4) == 1, recordedAt: try row.text(5)
        )
    }

    private static func readCompletion(_ row: SQLiteStatement, at offset: Int32) throws
        -> HabitCompletion
    {
        HabitCompletion(
            habitID: try row.text(offset), day: try row.text(offset + 1),
            revision: row.integer(offset + 2),
            completed: row.integer(offset + 3) == 1, recordedAt: try row.text(offset + 4)
        )
    }

    private static let applicationID = 0x50484254

    private static func prepare(_ database: SQLiteDatabase) throws {
        // Take the writer lock before inspecting ownership so concurrent openers see one committed schema.
        try database.transaction(deferred: false) {
            let owner = try database.rows("PRAGMA application_id") { $0.integer(0) }.first
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first

            if owner == 0, version == 0 {
                let objects = try database.rows("SELECT 1 FROM sqlite_schema LIMIT 1") {
                    $0.integer(0)
                }
                guard objects.isEmpty else {
                    throw WorkoutError(
                        "unexpected_store", "The database already contains an unrecognized schema.")
                }
                for statement in schema {
                    try database.execute(statement)
                }
                try database.execute("PRAGMA application_id = \(applicationID)")
                try database.execute("PRAGMA user_version = 1")
                return
            }

            guard owner == applicationID, version == 1 else {
                throw WorkoutError(
                    "unexpected_store", "The database identity or schema version is incompatible.")
            }
            let stored = try database.rows(
                """
                SELECT coalesce(sql, '') FROM sqlite_schema
                WHERE name NOT GLOB 'sqlite_*' ORDER BY name LIMIT ?
                """,
                [.integer(schema.count + 1)]
            ) { Data(try $0.text(0).utf8) }
            guard stored.count == schema.count, Set(stored) == Set(schema.map { Data($0.utf8) })
            else {
                throw WorkoutError(
                    "unexpected_schema", "The stored schema differs from Habit Journal version 1.")
            }
        }
    }

    // Each current row points to a complete immutable revision. SQLite's BINARY collation
    // keeps canonically equivalent UTF-8 spellings distinct throughout the primary keys.
    private static let schema = [
        """
        CREATE TABLE habit_definition (
            habit_id TEXT COLLATE BINARY NOT NULL,
            revision INTEGER NOT NULL CHECK (revision > 0),
            title TEXT NOT NULL,
            time_zone TEXT NOT NULL,
            archived INTEGER NOT NULL CHECK (archived IN (0, 1)),
            recorded_at TEXT NOT NULL,
            PRIMARY KEY (habit_id, revision)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE habit_current (
            habit_id TEXT COLLATE BINARY PRIMARY KEY,
            revision INTEGER NOT NULL,
            created_day TEXT NOT NULL,
            FOREIGN KEY (habit_id, revision) REFERENCES habit_definition (habit_id, revision)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE habit_completion (
            habit_id TEXT COLLATE BINARY NOT NULL REFERENCES habit_current (habit_id),
            day TEXT NOT NULL,
            revision INTEGER NOT NULL CHECK (revision > 0),
            completed INTEGER NOT NULL CHECK (completed IN (0, 1)),
            recorded_at TEXT NOT NULL,
            PRIMARY KEY (habit_id, day, revision)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE completion_current (
            habit_id TEXT COLLATE BINARY NOT NULL,
            day TEXT NOT NULL,
            revision INTEGER NOT NULL,
            PRIMARY KEY (habit_id, day),
            FOREIGN KEY (habit_id, day, revision) REFERENCES habit_completion (habit_id, day, revision)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE habit_receipt (
            action_id TEXT COLLATE BINARY PRIMARY KEY,
            digest BLOB NOT NULL CHECK (length(digest) = 32),
            habit_id TEXT COLLATE BINARY NOT NULL REFERENCES habit_current (habit_id),
            revision INTEGER NOT NULL CHECK (revision > 0),
            recorded_at TEXT NOT NULL
        ) WITHOUT ROWID
        """,
    ]
}
