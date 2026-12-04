import Foundation

/// One local day's value for a daily metric.
struct MetricDay: Equatable, Sendable {
    let day: String
    let value: Double
    let minimum: Double?
    let maximum: Double?

    init(day: String, value: Double, minimum: Double? = nil, maximum: Double? = nil) {
        self.day = day; self.value = value; self.minimum = minimum; self.maximum = maximum
    }
}

/// One stretch of the night in a single stage.
struct SleepSegment: Codable, Equatable, Sendable {
    let start: Date
    let end: Date
    let stage: SleepStage
}

enum SleepStage: String, Codable, CaseIterable, Sendable {
    case inBed, asleep, awake, core, deep, rem

    var isAsleep: Bool { self == .asleep || self == .core || self == .deep || self == .rem }
}

/// The main sleep of one night, from one app. The day is the local day the owner woke up on.
struct SleepNight: Equatable, Sendable {
    let day: String
    let app: String
    let start: Date
    let end: Date
    let asleep: TimeInterval
    /// Nil when the app recorded no stages.
    let core: TimeInterval?
    let deep: TimeInterval?
    let rem: TimeInterval?
    let awake: TimeInterval
    /// Sleep outside the main sleep of the same day.
    let naps: TimeInterval
    let segments: [SleepSegment]

    var hasStages: Bool { core != nil }
}

/// A run of the daily metric reader, for one group.
struct MetricRun: Equatable, Sendable {
    let group: HealthMetricGroup
    let startedAt: Date
    let finishedAt: Date?
    let outcome: String
    let full: Bool
    let changed: Int
    let failedMetrics: [String]
    let errorCode: String?
}

/// Daily metric values, sleep nights and workout heart rate. Every row is a copy of Apple Health that
/// can be rebuilt by reading it again, so a read replaces its whole window. Health evidence that needs
/// review and history (workouts, resting heart rate, HRV, Cardio Fitness) stays in the evidence ledger.
final class HealthMetricStore {
    static let applicationID = 0x50534D54  // PSMT
    static let schemaVersion = 1
    let database: SQLiteDatabase

    init(file: URL) throws {
        database = try SQLiteDatabase(file: file)
        try prepare()
    }

    init(inMemory: ()) throws {
        database = try SQLiteDatabase(inMemory: ())
        try prepare()
    }

    private func prepare() throws {
        try database.transaction {
            let identity = try database.rows("PRAGMA application_id") { $0.integer(0) }.first
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first
            switch (identity, version) {
            case (Self.applicationID, Self.schemaVersion): return
            case (0, 0):
                let objects = try database.rows(
                    "SELECT COUNT(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'"
                ) { $0.integer(0) }.first
                guard objects == 0 else {
                    throw WorkoutError(
                        "unsupported-schema",
                        "The selected database does not belong to Pulse metrics.")
                }
                try database.execute(
                    """
                    CREATE TABLE days (
                        namespace TEXT NOT NULL, metric TEXT NOT NULL, day TEXT NOT NULL,
                        value REAL NOT NULL, minimum REAL, maximum REAL,
                        PRIMARY KEY (namespace, metric, day)
                    ) WITHOUT ROWID;
                    CREATE TABLE coverage (
                        namespace TEXT NOT NULL, metric TEXT NOT NULL,
                        first_day TEXT NOT NULL, time_zone TEXT NOT NULL, full_at REAL NOT NULL,
                        PRIMARY KEY (namespace, metric)
                    ) WITHOUT ROWID;
                    CREATE TABLE nights (
                        namespace TEXT NOT NULL, day TEXT NOT NULL, app TEXT NOT NULL,
                        start REAL NOT NULL, end REAL NOT NULL, asleep REAL NOT NULL,
                        core REAL, deep REAL, rem REAL, awake REAL NOT NULL, naps REAL NOT NULL, segments TEXT NOT NULL,
                        PRIMARY KEY (namespace, day)
                    ) WITHOUT ROWID;
                    CREATE TABLE workout_heart (
                        namespace TEXT NOT NULL, source_id TEXT NOT NULL, minute INTEGER NOT NULL, value REAL NOT NULL,
                        PRIMARY KEY (namespace, source_id, minute)
                    ) WITHOUT ROWID;
                    CREATE TABLE workout_heart_reads (
                        namespace TEXT NOT NULL, source_id TEXT NOT NULL, read_at REAL NOT NULL, ended_at REAL NOT NULL,
                        PRIMARY KEY (namespace, source_id)
                    ) WITHOUT ROWID;
                    CREATE TABLE runs (
                        id INTEGER PRIMARY KEY AUTOINCREMENT, namespace TEXT NOT NULL, grp TEXT NOT NULL,
                        trigger TEXT NOT NULL, started_at REAL NOT NULL, finished_at REAL,
                        outcome TEXT NOT NULL CHECK (outcome IN ('running', 'success', 'unavailable', 'failed')),
                        full INTEGER NOT NULL DEFAULT 0, changed INTEGER NOT NULL DEFAULT 0,
                        failed_metrics TEXT NOT NULL DEFAULT '', error_code TEXT,
                        CHECK ((outcome = 'running') = (finished_at IS NULL))
                    );
                    CREATE INDEX runs_by_group ON runs (namespace, grp, id);
                    PRAGMA application_id = \(Self.applicationID);
                    PRAGMA user_version = \(Self.schemaVersion);
                    """)
            default:
                throw WorkoutError(
                    "unsupported-schema", "This Pulse metrics database version is unsupported.")
            }
        }
    }

    // MARK: Daily values

    /// Replaces every stored day of the metric from `first` on. A full read also drops older days.
    /// Returns how many days were added, changed or removed.
    @discardableResult
    func replace(
        _ metric: String, namespace: String, from first: String, with days: [MetricDay], full: Bool,
        timeZone: String, at date: Date
    ) throws -> Int {
        try database.transaction {
            let before = try self.days(
                metric, namespace: namespace, from: full ? "0000-00-00" : first)
            try database.run(
                "DELETE FROM days WHERE namespace = ? AND metric = ? AND day >= ?",
                [.text(namespace), .text(metric), .text(full ? "0000-00-00" : first)])
            var kept: [MetricDay] = []
            for day in days where day.day >= first && day.value.isFinite {
                kept.append(day)
                try database.run(
                    "INSERT OR REPLACE INTO days (namespace, metric, day, value, minimum, maximum) VALUES (?, ?, ?, ?, ?, ?)",
                    [
                        .text(namespace), .text(metric), .text(day.day), .real(day.value),
                        day.minimum.map(SQLiteValue.real) ?? .null,
                        day.maximum.map(SQLiteValue.real) ?? .null,
                    ])
            }
            if full {
                try database.run(
                    """
                    INSERT INTO coverage (namespace, metric, first_day, time_zone, full_at) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (namespace, metric) DO UPDATE SET first_day = excluded.first_day,
                        time_zone = excluded.time_zone, full_at = excluded.full_at
                    """,
                    [
                        .text(namespace), .text(metric), .text(first), .text(timeZone),
                        .real(date.timeIntervalSince1970),
                    ])
            }
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.day, $0) })
            let new = Dictionary(kept.map { ($0.day, $0) }, uniquingKeysWith: { _, last in last })
            return Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.count
        }
    }

    /// Oldest first.
    func days(
        _ metric: String, namespace: String, from first: String = "0000-00-00",
        through last: String = "9999-99-99"
    ) throws -> [MetricDay] {
        try database.rows(
            """
            SELECT day, value, minimum, maximum FROM days
            WHERE namespace = ? AND metric = ? AND day >= ? AND day <= ? ORDER BY day
            """, [.text(namespace), .text(metric), .text(first), .text(last)]
        ) { row in
            MetricDay(
                day: try row.text(0), value: try Self.real(row, 1)!, minimum: try Self.real(row, 2),
                maximum: try Self.real(row, 3))
        }
    }

    /// When the metric was last read in full, and in which zone.
    func coverage(_ metric: String, namespace: String) throws -> (
        firstDay: String, timeZone: String, fullAt: Date
    )? {
        try database.rows(
            "SELECT first_day, time_zone, full_at FROM coverage WHERE namespace = ? AND metric = ?",
            [.text(namespace), .text(metric)]
        ) { row in
            (try row.text(0), try row.text(1), Date(timeIntervalSince1970: try Self.real(row, 2)!))
        }.first
    }

    func metricsWithData(namespace: String) throws -> Set<String> {
        Set(
            try database.rows(
                "SELECT DISTINCT metric FROM days WHERE namespace = ?", [.text(namespace)]
            ) { try $0.text(0) })
    }

    // MARK: Sleep

    @discardableResult
    func replaceNights(
        namespace: String, from first: String, with nights: [SleepNight], full: Bool,
        timeZone: String, at date: Date
    ) throws -> Int {
        try database.transaction {
            let start = full ? "0000-00-00" : first
            let before = try self.nights(namespace: namespace, from: start)
            try database.run(
                "DELETE FROM nights WHERE namespace = ? AND day >= ?",
                [.text(namespace), .text(start)])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            for night in nights where night.day >= first {
                func optional(_ value: TimeInterval?) -> SQLiteValue {
                    value.map(SQLiteValue.real) ?? .null
                }
                try database.run(
                    """
                    INSERT OR REPLACE INTO nights (namespace, day, app, start, end, asleep, core, deep, rem, awake, naps, segments)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .text(namespace), .text(night.day), .text(night.app),
                        .real(night.start.timeIntervalSince1970),
                        .real(night.end.timeIntervalSince1970), .real(night.asleep),
                        optional(night.core), optional(night.deep),
                        optional(night.rem), .real(night.awake), .real(night.naps),
                        .text(String(decoding: try encoder.encode(night.segments), as: UTF8.self)),
                    ])
            }
            if full {
                try database.run(
                    """
                    INSERT INTO coverage (namespace, metric, first_day, time_zone, full_at) VALUES (?, 'sleep', ?, ?, ?)
                    ON CONFLICT (namespace, metric) DO UPDATE SET first_day = excluded.first_day,
                        time_zone = excluded.time_zone, full_at = excluded.full_at
                    """,
                    [
                        .text(namespace), .text(first), .text(timeZone),
                        .real(date.timeIntervalSince1970),
                    ])
            }
            let after = try self.nights(namespace: namespace, from: start)
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.day, $0) })
            let new = Dictionary(uniqueKeysWithValues: after.map { ($0.day, $0) })
            return Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.count
        }
    }

    func nights(
        namespace: String, from first: String = "0000-00-00", through last: String = "9999-99-99"
    ) throws -> [SleepNight] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try database.rows(
            """
            SELECT day, app, start, end, asleep, core, deep, rem, awake, naps, segments FROM nights
            WHERE namespace = ? AND day >= ? AND day <= ? ORDER BY day
            """, [.text(namespace), .text(first), .text(last)]
        ) { row in
            SleepNight(
                day: try row.text(0), app: try row.text(1),
                start: Date(timeIntervalSince1970: try Self.real(row, 2)!),
                end: Date(timeIntervalSince1970: try Self.real(row, 3)!),
                asleep: try Self.real(row, 4)!, core: try Self.real(row, 5),
                deep: try Self.real(row, 6),
                rem: try Self.real(row, 7), awake: try Self.real(row, 8)!,
                naps: try Self.real(row, 9)!,
                segments: try decoder.decode([SleepSegment].self, from: Data(try row.text(10).utf8))
            )
        }
    }

    // MARK: Workout heart rate

    /// Minute-by-minute average heart rate of one workout, replacing an earlier read.
    func saveWorkoutHeart(
        _ minutes: [(minute: Int, value: Double)], namespace: String, sourceID: String,
        workoutEnd: Date, at date: Date
    ) throws {
        try database.transaction {
            try database.run(
                "DELETE FROM workout_heart WHERE namespace = ? AND source_id = ?",
                [.text(namespace), .text(sourceID)])
            for point in minutes where point.value.isFinite && point.value > 0 {
                try database.run(
                    "INSERT OR REPLACE INTO workout_heart (namespace, source_id, minute, value) VALUES (?, ?, ?, ?)",
                    [.text(namespace), .text(sourceID), .integer(point.minute), .real(point.value)])
            }
            try database.run(
                """
                INSERT INTO workout_heart_reads (namespace, source_id, read_at, ended_at) VALUES (?, ?, ?, ?)
                ON CONFLICT (namespace, source_id) DO UPDATE SET read_at = excluded.read_at, ended_at = excluded.ended_at
                """,
                [
                    .text(namespace), .text(sourceID), .real(date.timeIntervalSince1970),
                    .real(workoutEnd.timeIntervalSince1970),
                ])
        }
    }

    func workoutHeart(namespace: String, sourceID: String) throws -> [(minute: Int, value: Double)]
    {
        try database.rows(
            "SELECT minute, value FROM workout_heart WHERE namespace = ? AND source_id = ? ORDER BY minute",
            [.text(namespace), .text(sourceID)]
        ) { ($0.integer(0), try Self.real($0, 1)!) }
    }

    /// The highest minute of any stored workout, and how many workouts have heart rate.
    func workoutHeartPeak(namespace: String) throws -> (highest: Double, workouts: Int)? {
        try database.rows(
            "SELECT MAX(value), COUNT(DISTINCT source_id) FROM workout_heart WHERE namespace = ?",
            [.text(namespace)]
        ) { row -> (Double, Int)? in
            guard let highest = try Self.real(row, 0) else { return nil }
            return (highest, row.integer(1))
        }.first ?? nil
    }

    func heartReadAt(namespace: String, sourceID: String) throws -> Date? {
        try database.rows(
            "SELECT read_at FROM workout_heart_reads WHERE namespace = ? AND source_id = ?",
            [.text(namespace), .text(sourceID)]
        ) { Date(timeIntervalSince1970: try Self.real($0, 0)!) }.first
    }

    func removeWorkoutHeart(namespace: String, keeping ids: Set<String>) throws {
        let stored = try database.rows(
            "SELECT source_id FROM workout_heart_reads WHERE namespace = ?", [.text(namespace)]
        ) { try $0.text(0) }
        for id in stored where !ids.contains(id) {
            try database.run(
                "DELETE FROM workout_heart WHERE namespace = ? AND source_id = ?",
                [.text(namespace), .text(id)])
            try database.run(
                "DELETE FROM workout_heart_reads WHERE namespace = ? AND source_id = ?",
                [.text(namespace), .text(id)])
        }
    }

    // MARK: Runs

    func startRun(_ group: HealthMetricGroup, namespace: String, trigger: String, at date: Date)
        throws -> Int
    {
        try database.transaction {
            try database.run(
                """
                UPDATE runs SET outcome = 'failed', finished_at = ?, error_code = 'interrupted'
                WHERE namespace = ? AND grp = ? AND outcome = 'running'
                """, [.real(date.timeIntervalSince1970), .text(namespace), .text(group.rawValue)])
            try database.run(
                "INSERT INTO runs (namespace, grp, trigger, started_at, outcome) VALUES (?, ?, ?, ?, 'running')",
                [
                    .text(namespace), .text(group.rawValue), .text(trigger),
                    .real(date.timeIntervalSince1970),
                ])
            return try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
        }
    }

    func finishRun(
        _ id: Int, outcome: HealthSyncOutcome, full: Bool, changed: Int, failed: [String],
        code: String?, at date: Date
    ) throws {
        try database.transaction {
            try database.run(
                """
                UPDATE runs SET outcome = ?, finished_at = ?, full = ?, changed = ?, failed_metrics = ?, error_code = ?
                WHERE id = ? AND outcome = 'running'
                """,
                [
                    .text(outcome.rawValue), .real(date.timeIntervalSince1970),
                    .integer(full ? 1 : 0), .integer(changed),
                    .text(failed.joined(separator: ",")), code.map(SQLiteValue.text) ?? .null,
                    .integer(id),
                ])
            try database.run(
                """
                DELETE FROM runs WHERE id < (SELECT MIN(id) FROM (SELECT id FROM runs ORDER BY id DESC LIMIT 500))
                """, [])
        }
    }

    /// Newest first.
    func runs(_ group: HealthMetricGroup, namespace: String, limit: Int = 20) throws -> [MetricRun]
    {
        try database.rows(
            """
            SELECT started_at, finished_at, outcome, full, changed, failed_metrics, error_code FROM runs
            WHERE namespace = ? AND grp = ? ORDER BY id DESC LIMIT ?
            """, [.text(namespace), .text(group.rawValue), .integer(limit)]
        ) { row in
            let failed = try row.text(5)
            var code: String?
            if case .text(let value) = try row.value(6) { code = value }
            return MetricRun(
                group: group, startedAt: Date(timeIntervalSince1970: try Self.real(row, 0)!),
                finishedAt: try Self.real(row, 1).map(Date.init(timeIntervalSince1970:)),
                outcome: try row.text(2), full: row.integer(3) == 1, changed: row.integer(4),
                failedMetrics: failed.isEmpty ? [] : failed.components(separatedBy: ","),
                errorCode: code)
        }
    }

    private static func real(_ row: SQLiteStatement, _ index: Int32) throws -> Double? {
        switch try row.value(index) {
        case .real(let value): value
        case .integer(let value): Double(value)
        default: nil
        }
    }
}
