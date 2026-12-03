import CryptoKit
import Foundation

// Incremental Health sync into the evidence ledger.
//
// The feed checkpoint stored with the evidence pages is the source of truth for progress.
// Reader anchors are written ahead into a separate state store and looked up by that checkpoint.
// A crash between the two writes leaves an unused anchor; the next run re-reads from the
// committed checkpoint, and evidence upserts and removals are idempotent.

/// One live Health metric and how often a worn watch normally produces a new sample.
public struct HealthMetricSpec: Sendable {
    public let family: EvidenceFamily
    public let title: String
    /// Nil for event data such as workouts, where a quiet week is not a data gap.
    public let expectedSampleInterval: TimeInterval?
    public let note: String

    init(_ family: EvidenceFamily, _ title: String, every interval: TimeInterval?, _ note: String) {
        self.family = family; self.title = title; self.expectedSampleInterval = interval;
        self.note = note
    }
}

public enum HealthMetricRegistry {
    /// Families synced in this increment. Dense heart rate and daily step statistics need their own
    /// aggregation contracts before they join.
    public static let live: [HealthMetricSpec] = [
        HealthMetricSpec(
            .workout, "Workouts", every: nil,
            "Completed workouts from Apple Health wait for your review before they count."),
        HealthMetricSpec(
            .restingHeartRate, "Resting heart rate", every: 2 * 86_400,
            "Apple Health estimates it from daytime wear."),
        HealthMetricSpec(
            .hrvSDNN, "Heart rate variability", every: 2 * 86_400,
            "Recorded as SDNN while the watch is worn."),
        HealthMetricSpec(
            .vo2Max, "Cardio Fitness", every: 14 * 86_400,
            "Needs qualifying outdoor walks, runs or hikes."),
    ]

    /// A sync older than this is stale. Opening Pulse once a day keeps every metric fresh.
    public static let syncStaleAfter: TimeInterval = 26 * 3_600

    public static func spec(_ family: EvidenceFamily) -> HealthMetricSpec? {
        live.first { $0.family == family }
    }
}

/// Which app recorded a workout and the totals it stored. Totals can be filled in or corrected after the
/// workout is saved, so they are refreshable details and never part of the immutable evidence facts.
public struct HealthWorkoutDetail: Equatable, Sendable {
    /// Every Apple Workout recording shares this ID, so no device identifier is stored.
    public static let appleWorkoutID = "apple-workout"

    public let sourceID: String
    public let appID: String
    public let appName: String
    public let activeEnergyKilocalories: Double?
    public let distanceMeters: Double?
    public let averageHeartRate: Double?
    public let maximumHeartRate: Double?
    public var isAppleWorkout: Bool { appID == Self.appleWorkoutID }

    public init(
        sourceID: String, appID: String, appName: String, activeEnergyKilocalories: Double? = nil,
        distanceMeters: Double? = nil, averageHeartRate: Double? = nil,
        maximumHeartRate: Double? = nil
    ) {
        // A missing, zero or unusable total is unknown. It is never shown as zero.
        func known(_ value: Double?) -> Double? {
            value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        self.sourceID = sourceID; self.appID = appID; self.appName = appName
        self.activeEnergyKilocalories = known(activeEnergyKilocalories)
        self.distanceMeters = known(distanceMeters)
        self.averageHeartRate = known(averageHeartRate)
        self.maximumHeartRate = known(maximumHeartRate)
    }
}

/// Changes reported by a reader since an opaque anchor.
public struct HealthChangeBatch: Sendable {
    public let upserts: [EvidenceObservation]
    /// Source object IDs the reader reports as deleted.
    public let deletedSourceIDs: [String]
    /// Opaque reader position after these changes.
    public let anchor: Data
    public let hasMore: Bool
    public let workoutDetails: [HealthWorkoutDetail]
    /// Records the reader could not represent. They are passed over so one bad record cannot block a metric.
    public let skipped: Int

    public init(
        upserts: [EvidenceObservation], deletedSourceIDs: [String], anchor: Data, hasMore: Bool,
        workoutDetails: [HealthWorkoutDetail] = [], skipped: Int = 0
    ) {
        self.upserts = upserts; self.deletedSourceIDs = deletedSourceIDs; self.anchor = anchor;
        self.hasMore = hasMore
        self.workoutDetails = workoutDetails; self.skipped = skipped
    }
}

public enum HealthSourceError: Error, Sendable, Equatable {
    /// Health data is not available on this device, or protected data is locked.
    case unavailable
    /// The stored anchor cannot be used; the reader must restart without one.
    case invalidAnchor
    /// A reader failure, identified by a code without record values.
    case failed(String)
}

public protocol HealthChangeSource: Sendable {
    /// Identity namespace for every observation this reader produces.
    var namespace: String { get }
    func changes(for family: EvidenceFamily, since anchor: Data?, limit: Int) async throws
        -> HealthChangeBatch
}

public enum HealthSyncTrigger: String, Sendable {
    case appOpen = "app-open", manual, background, test
}
public enum HealthSyncOutcome: String, Sendable { case success, unavailable, failed }

public struct HealthSyncRunResult: Sendable {
    public let family: EvidenceFamily
    public let outcome: HealthSyncOutcome
    public let pages: Int
    public let added: Int
    public let existing: Int
    public let removed: Int
    /// The anchor for the committed checkpoint was missing or unusable and the reader restarted.
    /// Deletions made at the source before the restart cannot be observed.
    public let anchorReset: Bool
    public let skipped: Int
    /// The run stopped at its page limit with records still to read.
    public let incomplete: Bool
    public let errorCode: String?
    public let message: String?
}

public struct HealthSyncRun: Sendable {
    public let id: Int
    public let family: EvidenceFamily
    public let trigger: String
    public let startedAt: Date
    public let finishedAt: Date?
    /// "running", or a finished outcome.
    public let outcome: String
    public let pages: Int
    public let added: Int
    public let existing: Int
    public let removed: Int
    public let anchorReset: Bool
    public let skipped: Int
    public let incomplete: Bool
    public let errorCode: String?
    public let message: String?
}

/// Reader anchors and the run log. Owned by one serial owner, like the workout store.
public final class HealthSyncStateStore {
    static let applicationID = 0x50534E43  // PSNC
    static let currentSchemaVersion = 2
    let database: SQLiteDatabase

    public init(file: URL) throws {
        database = try SQLiteDatabase(file: file)
        try prepareSchema()
    }

    private func prepareSchema() throws {
        try database.transaction {
            let identity = try database.rows("PRAGMA application_id") { $0.integer(0) }.first
            let version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first
            switch (identity, version) {
            case (Self.applicationID, Self.currentSchemaVersion): return
            case (Self.applicationID, 1):
                // Additive: version 1 files keep every anchor, run and decision.
                try database.execute(Self.schemaV2)
                try database.execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            case (0, 0):
                let objects = try database.rows(
                    "SELECT COUNT(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'"
                ) { $0.integer(0) }.first
                guard objects == 0 else {
                    throw WorkoutError(
                        "unsupported-schema", "The selected database does not belong to Pulse sync."
                    )
                }
                try database.execute(
                    """
                    CREATE TABLE anchors (
                        feed_id TEXT NOT NULL,
                        token TEXT NOT NULL,
                        anchor BLOB NOT NULL,
                        saved_at REAL NOT NULL,
                        PRIMARY KEY (feed_id, token)
                    );
                    CREATE TABLE runs (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        family TEXT NOT NULL,
                        trigger TEXT NOT NULL,
                        started_at REAL NOT NULL,
                        finished_at REAL,
                        outcome TEXT NOT NULL CHECK (outcome IN ('running', 'success', 'unavailable', 'failed')),
                        pages INTEGER NOT NULL DEFAULT 0 CHECK (pages >= 0),
                        added INTEGER NOT NULL DEFAULT 0 CHECK (added >= 0),
                        existing INTEGER NOT NULL DEFAULT 0 CHECK (existing >= 0),
                        removed INTEGER NOT NULL DEFAULT 0 CHECK (removed >= 0),
                        anchor_reset INTEGER NOT NULL DEFAULT 0 CHECK (anchor_reset IN (0, 1)),
                        error_code TEXT,
                        message TEXT,
                        CHECK ((outcome = 'running') = (finished_at IS NULL))
                    );
                    CREATE INDEX runs_by_family ON runs (family, id);
                    """)
                try database.execute(Self.schemaV2)
                try database.execute(
                    "PRAGMA application_id = \(Self.applicationID); PRAGMA user_version = \(Self.currentSchemaVersion);"
                )
            default:
                throw WorkoutError(
                    "unsupported-schema", "This Pulse sync database version is unsupported.")
            }
        }
    }

    private static let schemaV2 = """
        ALTER TABLE runs ADD COLUMN skipped INTEGER NOT NULL DEFAULT 0 CHECK (skipped >= 0);
        ALTER TABLE runs ADD COLUMN incomplete INTEGER NOT NULL DEFAULT 0 CHECK (incomplete IN (0, 1));
        CREATE TABLE IF NOT EXISTS review_decisions (
            session_id TEXT PRIMARY KEY NOT NULL,
            decision TEXT NOT NULL CHECK (decision IN ('duplicate')),
            target_session_id TEXT NOT NULL CHECK (target_session_id != session_id),
            decided_at REAL NOT NULL
        );
        CREATE TABLE workout_details (
            namespace TEXT NOT NULL,
            source_id TEXT NOT NULL,
            app_id TEXT NOT NULL,
            app_name TEXT NOT NULL,
            energy REAL, distance REAL, average_heart_rate REAL, maximum_heart_rate REAL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (namespace, source_id)
        );
        """

    /// Latest totals win. They are written before the evidence page, so a saved workout is never missing its app.
    func saveDetails(_ details: [HealthWorkoutDetail], namespace: String, at date: Date) throws {
        guard !details.isEmpty else { return }
        try database.transaction {
            for detail in details {
                func number(_ value: Double?) -> SQLiteValue {
                    value.map(SQLiteValue.real) ?? .null
                }
                try database.run(
                    """
                    INSERT INTO workout_details (namespace, source_id, app_id, app_name, energy, distance,
                        average_heart_rate, maximum_heart_rate, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (namespace, source_id) DO UPDATE SET app_id = excluded.app_id, app_name = excluded.app_name,
                        energy = excluded.energy, distance = excluded.distance,
                        average_heart_rate = excluded.average_heart_rate,
                        maximum_heart_rate = excluded.maximum_heart_rate, updated_at = excluded.updated_at
                    """,
                    [
                        .text(namespace), .text(detail.sourceID), .text(detail.appID),
                        .text(detail.appName),
                        number(detail.activeEnergyKilocalories), number(detail.distanceMeters),
                        number(detail.averageHeartRate), number(detail.maximumHeartRate),
                        .real(date.timeIntervalSince1970),
                    ])
            }
        }
    }

    func removeDetails(_ sourceIDs: [String], namespace: String) throws {
        for id in sourceIDs {
            try database.run(
                "DELETE FROM workout_details WHERE namespace = ? AND source_id = ?",
                [.text(namespace), .text(id)])
        }
    }

    func detail(namespace: String, sourceID: String) throws -> HealthWorkoutDetail? {
        try database.rows(
            """
            SELECT app_id, app_name, energy, distance, average_heart_rate, maximum_heart_rate
            FROM workout_details WHERE namespace = ? AND source_id = ?
            """, [.text(namespace), .text(sourceID)]
        ) { row in
            func number(_ index: Int32) throws -> Double? {
                switch try row.value(index) {
                case .real(let value): value
                case .integer(let value): Double(value)
                default: nil
                }
            }
            return HealthWorkoutDetail(
                sourceID: sourceID, appID: try row.text(0), appName: try row.text(1),
                activeEnergyKilocalories: try number(2), distanceMeters: try number(3),
                averageHeartRate: try number(4), maximumHeartRate: try number(5))
        }.first
    }

    func anchor(feedID: String, token: String) throws -> Data? {
        try database.rows(
            "SELECT anchor FROM anchors WHERE feed_id = ? AND token = ?",
            [.text(feedID), .text(token)]
        ) { try $0.blob(0) }.first
    }

    func saveAnchor(feedID: String, token: String, anchor: Data, at date: Date) throws {
        // The token is derived from the predecessor and the anchor bytes, so an existing row holds the same anchor.
        try database.run(
            "INSERT OR IGNORE INTO anchors (feed_id, token, anchor, saved_at) VALUES (?, ?, ?, ?)",
            [.text(feedID), .text(token), .blob(anchor), .real(date.timeIntervalSince1970)])
    }

    /// Keeps the committed anchor and the most recent unused ones.
    func pruneAnchors(feedID: String, keeping current: String?) throws {
        try database.run(
            """
            DELETE FROM anchors WHERE feed_id = ? AND token IS NOT ? AND token NOT IN (
                SELECT token FROM anchors WHERE feed_id = ? ORDER BY saved_at DESC LIMIT 3)
            """, [.text(feedID), current.map(SQLiteValue.text) ?? .null, .text(feedID)])
    }

    func startRun(family: EvidenceFamily, trigger: HealthSyncTrigger, at date: Date) throws -> Int {
        try database.transaction {
            // One owner runs at a time. A row still marked running belongs to a process that stopped.
            try database.run(
                """
                UPDATE runs SET outcome = 'failed', finished_at = ?, error_code = 'interrupted',
                    message = 'The previous sync stopped before finishing.'
                WHERE family = ? AND outcome = 'running'
                """, [.real(date.timeIntervalSince1970), .text(family.rawValue)])
            try database.run(
                "INSERT INTO runs (family, trigger, started_at, outcome) VALUES (?, ?, ?, 'running')",
                [
                    .text(family.rawValue), .text(trigger.rawValue),
                    .real(date.timeIntervalSince1970),
                ])
            return try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
        }
    }

    func finishRun(id: Int, result: HealthSyncRunResult, at date: Date) throws {
        try database.transaction {
            try database.run(
                """
                UPDATE runs SET outcome = ?, finished_at = ?, pages = ?, added = ?, existing = ?, removed = ?,
                    anchor_reset = ?, skipped = ?, incomplete = ?, error_code = ?, message = ?
                WHERE id = ? AND outcome = 'running'
                """,
                [
                    .text(result.outcome.rawValue), .real(date.timeIntervalSince1970),
                    .integer(result.pages),
                    .integer(result.added), .integer(result.existing), .integer(result.removed),
                    .integer(result.anchorReset ? 1 : 0), .integer(result.skipped),
                    .integer(result.incomplete ? 1 : 0),
                    result.errorCode.map(SQLiteValue.text) ?? .null,
                    result.message.map(SQLiteValue.text) ?? .null, .integer(id),
                ])
            try database.run(
                """
                DELETE FROM runs WHERE family = ? AND id NOT IN (
                    SELECT id FROM runs WHERE family = ? ORDER BY id DESC LIMIT 200)
                """, [.text(result.family.rawValue), .text(result.family.rawValue)])
        }
    }

    /// Records that an imported workout awaiting review is the same workout as an existing entry.
    /// Repeating the same decision is a no-op; a different target needs the first decision undone.
    func recordDuplicate(sessionID: String, of target: String, at date: Date) throws {
        try database.transaction {
            if let prior = try database.rows(
                "SELECT target_session_id FROM review_decisions WHERE session_id = ?",
                [.text(sessionID)], map: { try $0.text(0) }
            ).first {
                guard prior == target else {
                    throw WorkoutError(
                        "review-decision-conflict",
                        "This workout is already marked as a duplicate of another entry.")
                }
                return
            }
            // One level only: a hidden copy cannot hold other copies, and a main workout cannot be hidden.
            guard
                try database.rows(
                    "SELECT 1 FROM review_decisions WHERE session_id = ? OR target_session_id = ?",
                    [.text(target), .text(sessionID)], map: { $0.integer(0) }
                ).isEmpty
            else {
                throw WorkoutError(
                    "review-decision-chain",
                    "One of these workouts is already combined with another. Undo that first.")
            }
            try database.run(
                "INSERT INTO review_decisions (session_id, decision, target_session_id, decided_at) VALUES (?, 'duplicate', ?, ?)",
                [.text(sessionID), .text(target), .real(date.timeIntervalSince1970)])
        }
    }

    func undoDuplicate(sessionID: String) throws {
        try database.run("DELETE FROM review_decisions WHERE session_id = ?", [.text(sessionID)])
    }

    /// Imported session ID to the entry it duplicates.
    func duplicateDecisions() throws -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: try database.rows(
                "SELECT session_id, target_session_id FROM review_decisions"
            ) { (try $0.text(0), try $0.text(1)) })
    }

    /// Newest first.
    public func runs(family: EvidenceFamily, limit: Int = 20) throws -> [HealthSyncRun] {
        guard (1...200).contains(limit) else {
            throw WorkoutError("invalid-input", "Run history requires a valid page size.")
        }
        return try database.rows(
            """
            SELECT id, trigger, started_at, finished_at, outcome, pages, added, existing, removed,
                   anchor_reset, error_code, message, skipped, incomplete
            FROM runs WHERE family = ? ORDER BY id DESC LIMIT ?
            """, [.text(family.rawValue), .integer(limit)]
        ) { row in
            let finished: Date?
            if case .real(let value) = try row.value(3) {
                finished = Date(timeIntervalSince1970: value)
            } else {
                finished = nil
            }
            func optionalText(_ index: Int32) throws -> String? {
                if case .text(let value) = try row.value(index) { return value }
                return nil
            }
            guard case .real(let started) = try row.value(2) else {
                throw WorkoutError("invalid-state", "A sync run has an invalid start time.")
            }
            return HealthSyncRun(
                id: row.integer(0), family: family, trigger: try row.text(1),
                startedAt: Date(timeIntervalSince1970: started), finishedAt: finished,
                outcome: try row.text(4),
                pages: row.integer(5), added: row.integer(6), existing: row.integer(7),
                removed: row.integer(8),
                anchorReset: row.integer(9) == 1, skipped: row.integer(12),
                incomplete: row.integer(13) == 1, errorCode: try optionalText(10),
                message: try optionalText(11))
        }
    }
}

/// Runs one family at a time on the main actor, which also owns the stores in the app.
@MainActor
public final class HealthSyncEngine {
    public static let liveWindow = try! EvidenceWindow(
        start: "2000-01-01T00:00:00Z",
        end: "2100-01-01T00:00:00Z", timeZone: "UTC")
    let store: WorkoutStore
    let state: HealthSyncStateStore
    let source: any HealthChangeSource
    let now: () -> Date
    let pageLimit: Int
    let maxPagesPerRun: Int
    /// Test seam between the anchor write-ahead and the page commit.
    var afterAnchorSaved: (EvidenceFamily) throws -> Void = { _ in }

    public init(
        store: WorkoutStore, state: HealthSyncStateStore, source: any HealthChangeSource,
        now: @escaping () -> Date = Date.init, pageLimit: Int = 200, maxPagesPerRun: Int = 25
    ) {
        precondition((1...500).contains(pageLimit) && maxPagesPerRun > 0)
        self.store = store; self.state = state; self.source = source; self.now = now
        self.pageLimit = pageLimit; self.maxPagesPerRun = maxPagesPerRun
    }

    public static func feedID(namespace: String, family: EvidenceFamily) -> String {
        namespace + ".live." + family.rawValue
    }

    @discardableResult
    public func sync(
        _ families: [EvidenceFamily] = HealthMetricRegistry.live.map(\.family),
        trigger: HealthSyncTrigger
    ) async -> [HealthSyncRunResult] {
        var results: [HealthSyncRunResult] = []
        for family in families { results.append(await syncFamily(family, trigger: trigger)) }
        return results
    }

    private struct Tally {
        var pages = 0, added = 0, existing = 0, removed = 0, skipped = 0, anchorReset = false,
            incomplete = false
    }

    /// Operations per evidence page. A large deletion is split; only its last page moves the reader forward.
    static let operationsPerPage = 400

    private func syncFamily(_ family: EvidenceFamily, trigger: HealthSyncTrigger) async
        -> HealthSyncRunResult
    {
        let runID: Int
        do { runID = try state.startRun(family: family, trigger: trigger, at: now()) } catch {
            return Self.result(
                family, .failed, Tally(), "sync-state-unavailable",
                "Pulse could not open its sync log. Saved records are unchanged.")
        }
        var tally = Tally()
        let result: HealthSyncRunResult
        do {
            try await pull(family, into: &tally)
            result = Self.result(family, .success, tally, nil, nil)
        } catch HealthSourceError.unavailable {
            result = Self.result(
                family, .unavailable, tally, "health-unavailable",
                "Health data was not available. Saved records are unchanged.")
        } catch HealthSourceError.failed(let code) {
            result = Self.result(
                family, .failed, tally, code,
                "The Health reader returned an error. Saved records are unchanged.")
        } catch let error as WorkoutError {
            result = Self.result(family, .failed, tally, error.code, error.message)
        } catch {
            result = Self.result(
                family, .failed, tally, "sync-failed",
                "The sync stopped. Saved records are unchanged.")
        }
        try? state.finishRun(id: runID, result: result, at: now())
        return result
    }

    private func pull(_ family: EvidenceFamily, into tally: inout Tally) async throws {
        let feed = try EvidenceFeed(
            id: Self.feedID(namespace: source.namespace, family: family),
            namespace: source.namespace, family: family, window: Self.liveWindow)
        var staleRetry = false
        read: while true {
            if tally.pages >= maxPagesPerRun { tally.incomplete = true; return }
            let current = try store.evidenceCheckpoint(feedID: feed.id)
            var anchor: Data?
            if let current {
                anchor = try state.anchor(feedID: feed.id, token: current)
                if anchor == nil { tally.anchorReset = true }
            }
            let batch: HealthChangeBatch
            do {
                batch = try await source.changes(for: family, since: anchor, limit: pageLimit)
            } catch HealthSourceError.invalidAnchor where anchor != nil {
                tally.anchorReset = true
                anchor = nil
                batch = try await source.changes(for: family, since: nil, limit: pageLimit)
            }
            let operations = try Self.operations(batch, family: family, namespace: source.namespace)
            // A completed read with nothing new leaves the committed position unchanged.
            if operations.isEmpty && batch.skipped == 0 && !batch.hasMore { return }
            guard batch.anchor != anchor else {
                throw WorkoutError(
                    "sync-no-progress", "The Health reader returned changes without advancing.")
            }
            try state.saveDetails(batch.workoutDetails, namespace: source.namespace, at: now())
            var chunks = stride(from: 0, to: operations.count, by: Self.operationsPerPage).map {
                Array(operations[$0..<min($0 + Self.operationsPerPage, operations.count)])
            }
            // Passing over unreadable records still moves the reader forward, with an empty page.
            if chunks.isEmpty { chunks = [[]] }
            var expected = current
            for (index, chunk) in chunks.enumerated() {
                // Earlier parts keep the previous anchor: an interrupted split re-reads and repeats safely.
                let position = index == chunks.count - 1 ? batch.anchor : anchor
                // Chaining the token to its predecessor keeps tokens unique when a lost anchor
                // forces a restart that reaches a position the feed has passed before.
                let token = Self.token(
                    feedID: feed.id, previous: expected, anchor: position ?? Data())
                if let position {
                    try state.saveAnchor(feedID: feed.id, token: token, anchor: position, at: now())
                }
                try afterAnchorSaved(family)
                let page = try EvidencePage(
                    feed: feed, pageID: "page-" + token, expectedCheckpoint: expected,
                    nextCheckpoint: token, operations: chunk)
                do {
                    let receipt = try store.applyEvidencePage(page, acceptedAt: now())
                    tally.added += receipt.added; tally.existing += receipt.existing;
                    tally.removed += receipt.removed
                } catch let error as WorkoutError
                    where error.code == "stale-checkpoint" && !staleRetry
                {
                    // Another writer advanced the feed. Re-read once from its committed position.
                    staleRetry = true
                    continue read
                }
                expected = token
                tally.pages += 1
                try state.pruneAnchors(feedID: feed.id, keeping: token)
            }
            tally.skipped += batch.skipped
            if family == .workout {
                try state.removeDetails(batch.deletedSourceIDs, namespace: source.namespace)
            }
            if !batch.hasMore { return }
        }
    }

    static func token(feedID: String, previous: String?, anchor: Data) -> String {
        var bytes = Data(feedID.utf8); bytes.append(0)
        bytes.append(contentsOf: Array((previous ?? "").utf8)); bytes.append(0);
        bytes.append(anchor)
        return "a" + SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Deletions win over additions reported in the same read. Repeats must carry identical facts.
    static func operations(
        _ batch: HealthChangeBatch, family: EvidenceFamily,
        namespace: String
    ) throws -> [EvidenceOperation] {
        let deleted = Set(batch.deletedSourceIDs)
        var fingerprints: [String: String] = [:]
        var operations: [EvidenceOperation] = []
        for observation in batch.upserts {
            guard observation.key.namespace == namespace, observation.key.family == family else {
                throw WorkoutError(
                    "sync-identity-mismatch",
                    "The Health reader returned a record for another feed.")
            }
            let id = observation.key.sourceID
            if deleted.contains(id) { continue }
            if let prior = fingerprints[id] {
                guard prior == observation.canonicalFingerprint else {
                    throw WorkoutError(
                        "sync-duplicate-conflict",
                        "The Health reader returned one record twice with different facts.")
                }
                continue
            }
            fingerprints[id] = observation.canonicalFingerprint
            operations.append(.upsert(observation))
        }
        var removed = Set<String>()
        for id in batch.deletedSourceIDs where removed.insert(id).inserted {
            operations.append(
                .remove(try EvidenceObjectKey(namespace: namespace, family: family, sourceID: id)))
        }
        return operations
    }

    private static func result(
        _ family: EvidenceFamily, _ outcome: HealthSyncOutcome, _ tally: Tally,
        _ code: String?, _ message: String?
    ) -> HealthSyncRunResult {
        HealthSyncRunResult(
            family: family, outcome: outcome, pages: tally.pages, added: tally.added,
            existing: tally.existing, removed: tally.removed, anchorReset: tally.anchorReset,
            skipped: tally.skipped, incomplete: tally.incomplete, errorCode: code, message: message)
    }
}
