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

/// Changes reported by a reader since an opaque anchor.
public struct HealthChangeBatch: Sendable {
    public let upserts: [EvidenceObservation]
    /// Source object IDs the reader reports as deleted.
    public let deletedSourceIDs: [String]
    /// Opaque reader position after these changes.
    public let anchor: Data
    public let hasMore: Bool

    public init(
        upserts: [EvidenceObservation], deletedSourceIDs: [String], anchor: Data, hasMore: Bool
    ) {
        self.upserts = upserts; self.deletedSourceIDs = deletedSourceIDs; self.anchor = anchor;
        self.hasMore = hasMore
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
    public let errorCode: String?
    public let message: String?
}

/// Reader anchors and the run log. Owned by one serial owner, like the workout store.
public final class HealthSyncStateStore {
    static let applicationID = 0x50534E43  // PSNC
    static let currentSchemaVersion = 1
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
                    CREATE TABLE review_decisions (
                        session_id TEXT PRIMARY KEY NOT NULL,
                        decision TEXT NOT NULL CHECK (decision IN ('duplicate')),
                        target_session_id TEXT NOT NULL CHECK (target_session_id != session_id),
                        decided_at REAL NOT NULL
                    );
                    PRAGMA application_id = \(Self.applicationID);
                    PRAGMA user_version = \(Self.currentSchemaVersion);
                    """)
            default:
                throw WorkoutError(
                    "unsupported-schema", "This Pulse sync database version is unsupported.")
            }
        }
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
                    anchor_reset = ?, error_code = ?, message = ?
                WHERE id = ? AND outcome = 'running'
                """,
                [
                    .text(result.outcome.rawValue), .real(date.timeIntervalSince1970),
                    .integer(result.pages),
                    .integer(result.added), .integer(result.existing), .integer(result.removed),
                    .integer(result.anchorReset ? 1 : 0),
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
                   anchor_reset, error_code, message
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
                anchorReset: row.integer(9) == 1, errorCode: try optionalText(10),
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
        var pages = 0, added = 0, existing = 0, removed = 0, anchorReset = false
    }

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
        while tally.pages < maxPagesPerRun {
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
                batch = try await source.changes(for: family, since: nil, limit: pageLimit)
            }
            let operations = try Self.operations(batch, family: family, namespace: source.namespace)
            // A completed read with nothing new leaves the committed position unchanged.
            if operations.isEmpty { break }
            guard anchor == nil || batch.anchor != anchor else {
                throw WorkoutError(
                    "sync-no-progress", "The Health reader returned changes without advancing.")
            }
            // Chaining the token to its predecessor keeps tokens unique when a lost anchor
            // forces a restart that reaches a position the feed has passed before.
            let token = Self.token(feedID: feed.id, previous: current, anchor: batch.anchor)
            try state.saveAnchor(feedID: feed.id, token: token, anchor: batch.anchor, at: now())
            try afterAnchorSaved(family)
            let page = try EvidencePage(
                feed: feed, pageID: "page-" + token, expectedCheckpoint: current,
                nextCheckpoint: token, operations: operations)
            let receipt: EvidencePageReceipt
            do {
                receipt = try store.applyEvidencePage(page, acceptedAt: now())
            } catch let error as WorkoutError where error.code == "stale-checkpoint" && !staleRetry
            {
                // Another writer advanced the feed. Re-read once from its committed position.
                staleRetry = true
                continue
            }
            tally.pages += 1
            tally.added += receipt.added; tally.existing += receipt.existing;
            tally.removed += receipt.removed
            try state.pruneAnchors(feedID: feed.id, keeping: token)
            if !batch.hasMore { break }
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
        guard batch.upserts.count + batch.deletedSourceIDs.count <= 512 else {
            throw WorkoutError(
                "sync-page-too-large",
                "The Health reader returned more changes than one page allows.")
        }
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
            errorCode: code, message: message)
    }
}
