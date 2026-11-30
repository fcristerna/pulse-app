import CryptoKit
import Foundation

private struct PlanKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func planObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> KeyedDecodingContainer<PlanKey>
{
    let c = try decoder.container(keyedBy: PlanKey.self)
    let keys = Set(c.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError("invalid-plan", "The planning object has missing or unsupported fields.")
    }
    return c
}
private func planID(_ id: String) throws {
    guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        id.utf8.count <= 512, !id.contains("\0")
    else {
        throw WorkoutError(
            "invalid-plan", "A planning identity must be nonblank and at most 512 bytes.")
    }
}
private func planVersion(_ value: Int) throws {
    guard value > 0, value < 9_007_199_254_740_991 else {
        throw WorkoutError(
            "invalid-plan",
            "A planning version must be a positive exact integer that can be extended.")
    }
}
private func planDigest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

public struct TrainingPlanSession: Codable, Equatable, Sendable {
    public let id: String
    public let activity: WorkoutActivity
    public let start: String
    public let end: String
    public let strengthFocus: String?

    public init(
        id: String, activity: WorkoutActivity, start: String, end: String,
        strengthFocus: String? = nil
    ) throws {
        try planID(id)
        let a = try EvidenceInstant(start), b = try EvidenceInstant(end)
        guard a < b else {
            throw WorkoutError("invalid-plan", "The planned end must follow its start.")
        }
        if let strengthFocus {
            guard activity == .strength, ["push", "pull", "legs"].contains(strengthFocus) else {
                throw WorkoutError(
                    "invalid-plan",
                    "A strength focus must be push, pull or legs on a strength session.")
            }
        }
        self.id = id; self.activity = activity; self.start = a.canonical; self.end = b.canonical
        self.strengthFocus = strengthFocus
    }

    /// Identity is independent of dates, moves, command IDs and editor retries.
    public static func workoutID(for itemID: String) -> String {
        "pulse-demo.planned-workout."
            + SHA256.hash(data: Data(itemID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public var workoutID: String { Self.workoutID(for: id) }

    public init(from decoder: Decoder) throws {
        let c = try planObject(
            decoder, required: ["id", "activity", "start", "end"], optional: ["strengthFocus"])
        try self.init(
            id: c.decode(String.self, forKey: PlanKey("id")),
            activity: c.decode(WorkoutActivity.self, forKey: PlanKey("activity")),
            start: c.decode(String.self, forKey: PlanKey("start")),
            end: c.decode(String.self, forKey: PlanKey("end")),
            strengthFocus: c.decodeIfPresent(String.self, forKey: PlanKey("strengthFocus")))
    }
}

public enum TrainingPlanAction: String, Codable, Sendable {
    case accept, move, cancel
    case saveAndLink = "save-and-link"
    case linkExisting = "link-existing"
}

public struct TrainingPlanCommand: Codable, Sendable {
    public let actionID: String
    public let itemID: String
    public let kind: TrainingPlanAction
    public let expectedVersion: Int?
    public let session: TrainingPlanSession?
    public let start: String?
    public let end: String?
    public let workout: WorkoutCommand?
    public let workoutID: String?

    private init(
        actionID: String, itemID: String, kind: TrainingPlanAction, expectedVersion: Int? = nil,
        session: TrainingPlanSession? = nil, start: String? = nil, end: String? = nil,
        workout: WorkoutCommand? = nil, workoutID: String? = nil
    ) throws {
        try planID(actionID); try planID(itemID)
        if let expectedVersion { try planVersion(expectedVersion) }
        self.actionID = actionID; self.itemID = itemID; self.kind = kind;
        self.expectedVersion = expectedVersion
        self.session = session; self.start = start; self.end = end; self.workout = workout;
        self.workoutID = workoutID
    }

    public static func accept(actionID: String, session: TrainingPlanSession) throws -> Self {
        try Self(actionID: actionID, itemID: session.id, kind: .accept, session: session)
    }
    public static func move(
        actionID: String, itemID: String, expectedVersion: Int, start: String, end: String
    ) throws -> Self {
        let a = try EvidenceInstant(start), b = try EvidenceInstant(end)
        guard a < b else {
            throw WorkoutError("invalid-plan", "The planned end must follow its start.")
        }
        return try Self(
            actionID: actionID, itemID: itemID, kind: .move, expectedVersion: expectedVersion,
            start: a.canonical, end: b.canonical)
    }
    public static func cancel(actionID: String, itemID: String, expectedVersion: Int) throws -> Self
    {
        try Self(
            actionID: actionID, itemID: itemID, kind: .cancel, expectedVersion: expectedVersion)
    }
    public static func saveAndLink(
        actionID: String, itemID: String, expectedVersion: Int, workout: WorkoutCommand
    ) throws -> Self {
        guard workout.kind == .saveManual || workout.kind == .review else {
            throw WorkoutError(
                "invalid-plan",
                "A plan can atomically save a manual workout or confirm an imported workout.")
        }
        if workout.kind == .saveManual {
            guard workout.sessionId == TrainingPlanSession.workoutID(for: itemID) else {
                throw WorkoutError(
                    "planned-workout-identity",
                    "A planned manual workout must use its stable session identity.")
            }
        }
        return try Self(
            actionID: actionID, itemID: itemID, kind: .saveAndLink,
            expectedVersion: expectedVersion, workout: workout)
    }
    public static func linkExisting(
        actionID: String, itemID: String, expectedVersion: Int, workoutID: String
    ) throws -> Self {
        try planID(workoutID)
        return try Self(
            actionID: actionID, itemID: itemID, kind: .linkExisting,
            expectedVersion: expectedVersion, workoutID: workoutID)
    }

    public init(from decoder: Decoder) throws {
        let pre = try decoder.container(keyedBy: PlanKey.self)
        let kind = try pre.decode(TrainingPlanAction.self, forKey: PlanKey("kind"))
        let fields: Set<String>
        switch kind {
        case .accept: fields = ["actionID", "kind", "session"]
        case .move: fields = ["actionID", "kind", "itemID", "expectedVersion", "start", "end"]
        case .cancel: fields = ["actionID", "kind", "itemID", "expectedVersion"]
        case .saveAndLink: fields = ["actionID", "kind", "itemID", "expectedVersion", "workout"]
        case .linkExisting: fields = ["actionID", "kind", "itemID", "expectedVersion", "workoutID"]
        }
        let c = try planObject(decoder, required: fields)
        let id = try c.decode(String.self, forKey: PlanKey("actionID"))
        if kind == .accept {
            self = try .accept(
                actionID: id,
                session: c.decode(TrainingPlanSession.self, forKey: PlanKey("session")))
            return
        }
        let item = try c.decode(String.self, forKey: PlanKey("itemID"))
        let version = try c.decode(Int.self, forKey: PlanKey("expectedVersion"))
        switch kind {
        case .move:
            self = try .move(
                actionID: id, itemID: item, expectedVersion: version,
                start: c.decode(String.self, forKey: PlanKey("start")),
                end: c.decode(String.self, forKey: PlanKey("end")))
        case .cancel: self = try .cancel(actionID: id, itemID: item, expectedVersion: version)
        case .saveAndLink:
            self = try .saveAndLink(
                actionID: id, itemID: item, expectedVersion: version,
                workout: c.decode(WorkoutCommand.self, forKey: PlanKey("workout")))
        case .linkExisting:
            self = try .linkExisting(
                actionID: id, itemID: item, expectedVersion: version,
                workoutID: c.decode(String.self, forKey: PlanKey("workoutID")))
        case .accept:
            throw WorkoutError("invalid-plan", "An acceptance requires its session payload.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: PlanKey.self)
        try c.encode(actionID, forKey: PlanKey("actionID"));
        try c.encode(kind, forKey: PlanKey("kind"))
        if kind == .accept { try c.encode(session, forKey: PlanKey("session")); return }
        try c.encode(itemID, forKey: PlanKey("itemID"));
        try c.encode(expectedVersion, forKey: PlanKey("expectedVersion"))
        if kind == .move {
            try c.encode(start, forKey: PlanKey("start")); try c.encode(end, forKey: PlanKey("end"))
        }
        if let workout { try c.encode(workout, forKey: PlanKey("workout")) }
        if let workoutID { try c.encode(workoutID, forKey: PlanKey("workoutID")) }
    }
}

public struct TrainingPlanItem: Encodable, Sendable {
    public let session: TrainingPlanSession
    public let version: Int
    public let workoutID: String?
    public let isCancelled: Bool
    /// Latest actual History, not a caller-set completion flag or copied planned values.
    public let workout: WorkoutHistoryEntry?
    public var isCompleted: Bool { workout?.revision.phase == .saved }
}
public struct TrainingPlanSnapshot: Encodable, Sendable { public let items: [TrainingPlanItem] }
public struct TrainingPlanReceipt: Encodable, Sendable {
    public let itemID: String
    public let version: Int
    public let workoutReceipt: WorkoutReceipt?
    public let replay: Bool
}

extension WorkoutStore {
    static let trainingPlanSchemaV4 = """
        CREATE TABLE training_plan_items (id TEXT PRIMARY KEY NOT NULL);
        CREATE TABLE training_plan_revisions (
            item_id TEXT NOT NULL REFERENCES training_plan_items(id),
            version INTEGER NOT NULL CHECK(version > 0),
            action TEXT NOT NULL CHECK(action IN ('accept','move','cancel','save-and-link','link-existing')),
            start_at TEXT NOT NULL,
            end_at TEXT NOT NULL,
            cancelled INTEGER NOT NULL CHECK(cancelled IN (0,1)),
            recorded_at REAL NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY(item_id,version)
        );
        CREATE INDEX training_plan_window ON training_plan_revisions(start_at,end_at);
        CREATE TABLE training_plan_links (
            item_id TEXT PRIMARY KEY NOT NULL,
            workout_id TEXT NOT NULL UNIQUE REFERENCES sessions(id),
            created_version INTEGER NOT NULL,
            FOREIGN KEY(item_id,created_version) REFERENCES training_plan_revisions(item_id,version)
        );
        CREATE TABLE training_plan_receipts (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            action_id TEXT NOT NULL UNIQUE,
            command_hash BLOB NOT NULL CHECK(length(command_hash) = 32),
            command BLOB NOT NULL,
            item_id TEXT NOT NULL,
            version INTEGER NOT NULL,
            workout_id TEXT,
            workout_revision INTEGER,
            recorded_at REAL NOT NULL,
            FOREIGN KEY(item_id,version) REFERENCES training_plan_revisions(item_id,version),
            FOREIGN KEY(workout_id,workout_revision) REFERENCES revisions(session_id,version),
            CHECK((workout_id IS NULL AND workout_revision IS NULL) OR
                  (workout_id IS NOT NULL AND workout_revision IS NOT NULL))
        );
        """

    public func applyPlanCommand(_ command: TrainingPlanCommand, recordedAt: Date = Date()) throws
        -> TrainingPlanReceipt
    {
        try applyPlanCommand(command, recordedAt: recordedAt, afterWorkout: {}, beforeCommit: {})
    }

    // Native process/crash and rollback tests use these hooks inside the transaction.
    func applyPlanCommand(
        _ command: TrainingPlanCommand, recordedAt: Date,
        afterWorkout: () throws -> Void, beforeCommit: () throws -> Void
    ) throws -> TrainingPlanReceipt {
        guard recordedAt.timeIntervalSince1970.isFinite else {
            throw WorkoutError("invalid-plan", "The planning timestamp must be finite.")
        }
        let bytes = try encoder.encode(command), fingerprint = planDigest(bytes)
        guard bytes.count <= 256 * 1024 else {
            throw WorkoutError(
                "plan-command-too-large", "The planning command exceeds its local payload bound.")
        }
        return try database.transaction {
            if let receipt = try database.rows(
                "SELECT command_hash,item_id,version,workout_id,workout_revision FROM training_plan_receipts WHERE action_id = ?",
                [.text(command.actionID)],
                map: { row -> TrainingPlanReceipt in
                    guard try row.blob(0) == fingerprint else {
                        throw WorkoutError(
                            "plan-action-conflict",
                            "This action ID belongs to a different planning request.")
                    }
                    let workout: WorkoutReceipt?
                    if case .text(let id) = try row.value(3) {
                        workout = WorkoutReceipt(
                            sessionId: id, revision: row.integer(4), replay: true)
                    } else {
                        workout = nil
                    }
                    return TrainingPlanReceipt(
                        itemID: try row.text(1), version: row.integer(2), workoutReceipt: workout,
                        replay: true)
                }
            ).first {
                return receipt
            }

            let prior = try planItem(id: command.itemID)
            let session: TrainingPlanSession
            let version: Int
            let cancelled: Bool
            var workoutReceipt: WorkoutReceipt?
            var linkID: String?
            if command.kind == .accept {
                guard prior == nil, let incoming = command.session else {
                    throw WorkoutError(
                        "plan-item-conflict",
                        "This plan identity was already accepted, cancelled or completed.")
                }
                session = incoming; version = 1; cancelled = false
                try checkPlanOverlap(session, excluding: command.itemID)
                try database.run(
                    "INSERT INTO training_plan_items(id) VALUES (?)", [.text(command.itemID)])
            } else {
                guard let prior else {
                    throw WorkoutError("plan-not-found", "The accepted session was not found.")
                }
                guard command.expectedVersion == prior.version else {
                    throw WorkoutError(
                        "stale-plan-version", "Reload the accepted session before changing it.")
                }
                guard !prior.isCancelled else {
                    throw WorkoutError(
                        "plan-cancelled", "A cancelled plan cannot be changed or logged again.")
                }
                guard prior.workoutID == nil else {
                    throw WorkoutError(
                        "plan-already-linked",
                        "This plan already has its workout. Open History to correct that workout.")
                }
                version = prior.version + 1; cancelled = command.kind == .cancel
                if command.kind == .move {
                    session = try TrainingPlanSession(
                        id: prior.session.id, activity: prior.session.activity,
                        start: command.start!, end: command.end!,
                        strengthFocus: prior.session.strengthFocus)
                    try checkPlanOverlap(session, excluding: command.itemID)
                } else {
                    session = prior.session
                }
                if command.kind == .saveAndLink {
                    let workout = command.workout!
                    // Workout receipts reconcile an interrupted save; fresh conflicting
                    // commands still fail in the existing workout domain.
                    workoutReceipt = try applyWithinTransaction(
                        workout, recordedAt: recordedAt.timeIntervalSince1970)
                    linkID = workoutReceipt!.sessionId
                    try afterWorkout()
                } else if command.kind == .linkExisting {
                    linkID = command.workoutID
                }
                if let linkID {
                    guard let actual = try workoutForPlan(id: linkID),
                        actual.revision.phase == .saved
                    else {
                        throw WorkoutError(
                            "workout-not-completed",
                            "Confirm the workout in History before linking it.")
                    }
                    guard
                        try database.rows(
                            "SELECT item_id FROM training_plan_links WHERE workout_id = ?",
                            [.text(linkID)], map: { try $0.text(0) }
                        ).isEmpty
                    else {
                        throw WorkoutError(
                            "workout-already-linked",
                            "This workout already belongs to another accepted plan.")
                    }
                }
            }
            try database.run(
                "INSERT INTO training_plan_revisions(item_id,version,action,start_at,end_at,cancelled,recorded_at,payload) VALUES (?,?,?,?,?,?,?,?)",
                [
                    .text(command.itemID), .integer(version), .text(command.kind.rawValue),
                    .text(try EvidenceInstant(session.start).sortKey),
                    .text(try EvidenceInstant(session.end).sortKey),
                    .integer(cancelled ? 1 : 0), .real(recordedAt.timeIntervalSince1970),
                    .blob(try encoder.encode(session)),
                ])
            if let linkID {
                try database.run(
                    "INSERT INTO training_plan_links(item_id,workout_id,created_version) VALUES (?,?,?)",
                    [.text(command.itemID), .text(linkID), .integer(version)])
            }
            try database.run(
                "INSERT INTO training_plan_receipts(action_id,command_hash,command,item_id,version,workout_id,workout_revision,recorded_at) VALUES (?,?,?,?,?,?,?,?)",
                [
                    .text(command.actionID), .blob(fingerprint), .blob(bytes),
                    .text(command.itemID), .integer(version),
                    workoutReceipt.map { .text($0.sessionId) } ?? .null,
                    workoutReceipt.map { .integer($0.revision) } ?? .null,
                    .real(recordedAt.timeIntervalSince1970),
                ])
            try beforeCommit()
            return TrainingPlanReceipt(
                itemID: command.itemID, version: version, workoutReceipt: workoutReceipt,
                replay: false)
        }
    }

    public func trainingPlan(in window: EvidenceWindow) throws -> TrainingPlanSnapshot {
        try database.transaction {
            let ids = try database.rows(
                """
                SELECT r.item_id FROM training_plan_revisions r
                WHERE r.version = (SELECT MAX(h.version) FROM training_plan_revisions h WHERE h.item_id = r.item_id)
                  AND r.start_at < ? AND r.end_at > ? ORDER BY r.start_at,r.item_id
                """, [.text(window.end.sortKey), .text(window.start.sortKey)]
            ) { try $0.text(0) }
            return TrainingPlanSnapshot(items: try ids.map { try planItem(id: $0)! })
        }
    }

    public func lastCompletedStrengthPlan(before: String? = nil) throws -> TrainingPlanItem? {
        let cutoff = try before.map(EvidenceInstant.init)
        return try database.transaction {
            let ids = try database.rows(
                """
                SELECT l.item_id FROM training_plan_links l
                JOIN revisions w ON w.session_id = l.workout_id
                WHERE w.version = (SELECT MAX(h.version) FROM revisions h WHERE h.session_id = w.session_id)
                  AND w.phase = 'saved'
                ORDER BY RTRIM(w.started_at,'Z') DESC,l.item_id
                """
            ) { try $0.text(0) }
            for id in ids {
                guard let item = try planItem(id: id), item.session.strengthFocus != nil,
                    let actual = item.workout, actual.revision.activity == .strength
                else { continue }
                if let cutoff, try EvidenceInstant(actual.revision.startedAt) >= cutoff { continue }
                return item
            }
            return nil
        }
    }

    func planItem(id: String) throws -> TrainingPlanItem? {
        try database.rows(
            """
            SELECT r.payload,r.version,r.cancelled,l.workout_id FROM training_plan_revisions r
            LEFT JOIN training_plan_links l ON l.item_id = r.item_id
            WHERE r.item_id = ? ORDER BY r.version DESC LIMIT 1
            """, [.text(id)]
        ) { row in
            let workoutID: String?
            if case .text(let value) = try row.value(3) {
                workoutID = value
            } else {
                workoutID = nil
            }
            return TrainingPlanItem(
                session: try decoder.decode(TrainingPlanSession.self, from: row.blob(0)),
                version: row.integer(1), workoutID: workoutID, isCancelled: row.integer(2) == 1,
                workout: try workoutID.flatMap { try workoutForPlan(id: $0) })
        }.first
    }

    func workoutForPlan(id: String) throws -> WorkoutHistoryEntry? {
        try database.rows(
            """
            SELECT s.origin,s.observation,r.payload FROM sessions s JOIN revisions r ON r.session_id = s.id
            WHERE s.id = ? ORDER BY r.version DESC LIMIT 1
            """, [.text(id)]
        ) { row in
            let state = try workoutEvidenceState(sessionID: id)
            return WorkoutHistoryEntry(
                id: id, origin: try row.text(0),
                revision: try decoder.decode(WorkoutRevision.self, from: row.blob(2)),
                observation: try row.optionalBlob(1).map {
                    try decoder.decode(WatchObservation.self, from: $0)
                },
                evidenceTiming: state.timing, sourceRemoved: state.removed)
        }.first
    }

    private func checkPlanOverlap(_ session: TrainingPlanSession, excluding id: String) throws {
        let count = try database.rows(
            """
            SELECT COUNT(*) FROM training_plan_revisions r
            WHERE r.item_id != ? AND r.cancelled = 0
              AND r.version = (SELECT MAX(h.version) FROM training_plan_revisions h WHERE h.item_id = r.item_id)
              AND r.start_at < ? AND r.end_at > ?
              AND NOT EXISTS (SELECT 1 FROM training_plan_links l JOIN revisions w ON w.session_id = l.workout_id
                  WHERE l.item_id = r.item_id AND w.phase = 'saved'
                    AND w.version = (SELECT MAX(h.version) FROM revisions h WHERE h.session_id = w.session_id))
            """,
            [
                .text(id), .text(try EvidenceInstant(session.end).sortKey),
                .text(try EvidenceInstant(session.start).sortKey),
            ]
        ) { $0.integer(0) }.first!
        guard count == 0 else {
            throw WorkoutError(
                "plan-overlap", "This time overlaps another incomplete accepted session.")
        }
    }
}
