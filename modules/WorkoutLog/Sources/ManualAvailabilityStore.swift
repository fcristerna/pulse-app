import CryptoKit
import Foundation

/// One profile per dedicated availability file. Accepted plans and workout links are never copied here.
/// Serialize each instance through one owner; SQLite coordinates independent connections.
public final class ManualAvailabilityStore {
    static let applicationID = 0x504D4156  // PMAV, independent of PULS and every diary/body store.
    static let schemaVersion = 1
    public let profileID: String
    let database: SQLiteDatabase
    let encoder: JSONEncoder
    let decoder = JSONDecoder()
    let syntheticMaintenance: Bool

    public init(file: URL, profileID: String, syntheticMaintenance: Bool = false) throws {
        try availabilityID(profileID)
        self.profileID = profileID; self.syntheticMaintenance = syntheticMaintenance
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        database = try SQLiteDatabase(file: file); try prepareSchema()
    }
    public init(inMemory: (), profileID: String, syntheticMaintenance: Bool = false) throws {
        try availabilityID(profileID)
        self.profileID = profileID; self.syntheticMaintenance = syntheticMaintenance
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        database = try SQLiteDatabase(inMemory: ()); try prepareSchema()
    }
    public func apply(_ command: ManualAvailabilityCommand, recordedAt: String) throws
        -> ManualAvailabilityReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(recordedAt), beforeCommit: {})
    }
    public func apply(_ command: ManualAvailabilityCommand, recordedAt: Date = Date()) throws
        -> ManualAvailabilityReceipt
    {
        try apply(command, recordedAt: EvidenceInstant(date: recordedAt), beforeCommit: {})
    }
    func apply(
        _ command: ManualAvailabilityCommand, recordedAt: EvidenceInstant,
        beforeCommit: () throws -> Void
    ) throws -> ManualAvailabilityReceipt {
        try database.transaction {
            let receipt = try applyInside(command, recordedAt: recordedAt)
            try beforeCommit(); return receipt
        }
    }
    func applyInside(
        _ command: ManualAvailabilityCommand, recordedAt: EvidenceInstant,
        originalCommand: Data? = nil
    ) throws -> ManualAvailabilityReceipt {
        let bytes = try originalCommand ?? encoder.encode(command)
        guard bytes.count <= 32 * 1024 else {
            throw availabilityError(
                "availability-command-too-large",
                "The availability command exceeds its local bound.")
        }
        if let replay = try database.rows(
            """
            SELECT c.command_hash,r.day,r.revision,r.sequence,r.recorded_at FROM availability_receipts c
            JOIN availability_revisions r ON r.sequence=c.sequence WHERE c.action_id=?
            """, [.text(command.actionID)],
            map: { row in
                guard try row.blob(0) == command.fingerprint else {
                    throw availabilityError(
                        "availability-action-conflict",
                        "This action ID belongs to a different availability request.")
                }
                return ManualAvailabilityReceipt(
                    day: try row.text(1), revision: row.integer(2), sequence: row.integer(3),
                    recordedAt: try EvidenceInstant(row.text(4)), replay: true)
            }
        ).first {
            return replay
        }
        if let last = try database.rows(
            "SELECT recorded_at_key FROM availability_revisions ORDER BY sequence DESC LIMIT 1",
            map: { try $0.text(0) }
        ).first {
            guard recordedAt.sortKey >= last else {
                throw availabilityError(
                    "availability-backdated-clock",
                    "This recorded time precedes the latest accepted availability operation.")
            }
        }
        let prior = try latest(command.day, sequence: Int.max)
        let report: ManualAvailabilityDay, revision: Int
        if let prior {
            guard command.expectedRevision == prior.revision else {
                throw availabilityError(
                    "stale-availability-revision",
                    "Reload the current date before changing its availability.")
            }
            guard command.kind == .confirm ? prior.isRemoved : !prior.isRemoved else {
                throw availabilityError(
                    "availability-phase-conflict",
                    "Confirm only an unknown date; correct or remove a currently confirmed date.")
            }
            report = command.report ?? prior.report; revision = prior.revision + 1
            guard report.timeZone == prior.report.timeZone else {
                throw availabilityError(
                    "availability-zone-conflict", "A date's original named timezone is immutable.")
            }
        } else {
            guard command.kind == .confirm, command.expectedRevision == nil,
                let first = command.report
            else {
                throw availabilityError(
                    "availability-not-found",
                    "First confirm this local date without a prior revision.")
            }
            report = first; revision = 1
            try database.run(
                "INSERT INTO availability_days(day,time_zone) VALUES (?,?)",
                [.text(report.day), .text(report.timeZone)])
        }
        try checkWeekLimit(replacing: report, removed: command.kind == .remove)
        try database.run(
            """
            INSERT INTO availability_revisions(day,revision,action_id,kind,recorded_at_key,recorded_at,payload) VALUES (?,?,?,?,?,?,?)
            """,
            [
                .text(command.day), .integer(revision), .text(command.actionID),
                .text(command.kind.rawValue),
                .text(recordedAt.sortKey), .text(recordedAt.original),
                .blob(try encoder.encode(report)),
            ])
        let sequence = try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
        try database.run(
            "INSERT INTO availability_receipts(action_id,command_hash,command,day,revision,sequence) VALUES (?,?,?,?,?,?)",
            [
                .text(command.actionID), .blob(command.fingerprint), .blob(bytes),
                .text(command.day), .integer(revision), .integer(sequence),
            ])
        return ManualAvailabilityReceipt(
            day: command.day, revision: revision, sequence: sequence, recordedAt: recordedAt,
            replay: false)
    }

    public func day(_ day: String, timeZone: String, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> ManualAvailabilityDayState
    {
        _ = try ManualAvailabilityCalendar.bounds(day, zone: timeZone)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            try state(
                day, timeZone: timeZone,
                sequence: effectiveSequence(cutoff, requested: asOfSequence))
        }
    }
    public func history(for day: String, asOf: String? = nil, asOfSequence: Int? = nil) throws
        -> [ManualAvailabilityRevision]
    {
        try ManualAvailabilityCalendar.validate(day)
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            let sequence = try effectiveSequence(cutoff, requested: asOfSequence)
            return try database.rows(
                Self.select + " WHERE r.day=? AND r.sequence<=? ORDER BY revision",
                [.text(day), .integer(sequence)], map: decodeRevision)
        }
    }
    public func week(_ week: RollingTrainingWeek, asOf: String? = nil, asOfSequence: Int? = nil)
        throws -> ManualAvailabilityWeek
    {
        let cutoff = try asOf.map(EvidenceInstant.init)
        return try database.transaction(deferred: true) {
            let sequence = try effectiveSequence(cutoff, requested: asOfSequence)
            let days = try week.days.map {
                try state($0, timeZone: week.timeZone, sequence: sequence)
            }
            var confirmations: [ConfirmedTrainingWindow] = []
            for day in days {
                guard let report = day.report, let revision = day.latestRevision else { continue }
                for window in report.windows {
                    confirmations.append(
                        try ConfirmedTrainingWindow(
                            id: sourceID(
                                day: report.day, timeZone: report.timeZone, windowID: window.id),
                            revision: revision.revision, start: window.start, end: window.end,
                            timeZone: report.timeZone, kinds: window.kinds))
                }
            }
            confirmations.sort { a, b in
                a.start == b.start
                    ? a.id.utf8.lexicographicallyPrecedes(b.id.utf8) : a.start < b.start
            }
            let last = try database.rows(
                "SELECT recorded_at FROM availability_revisions WHERE sequence<=? ORDER BY sequence DESC LIMIT 1",
                [.integer(sequence)]
            ) { try EvidenceInstant($0.text(0)) }.first
            return ManualAvailabilityWeek(
                week: week, days: days, confirmations: confirmations, asOf: cutoff ?? last,
                asOfSequence: sequence)
        }
    }
    public func sourceID(day: String, timeZone: String, windowID: String) -> String {
        let hash = availabilityDigest(
            availabilityBytes([
                "profileID": profileID, "day": day, "timeZone": timeZone, "windowID": windowID,
            ]))
        return "manual-availability." + hash.map { String(format: "%02x", $0) }.joined()
    }
    private func state(_ day: String, timeZone: String, sequence: Int) throws
        -> ManualAvailabilityDayState
    {
        let revision = try latest(day, sequence: sequence)
        guard revision == nil || revision!.report.timeZone == timeZone else {
            throw availabilityError(
                "availability-zone-conflict",
                "This date was recorded in another named timezone. Inspect its source history before planning."
            )
        }
        return ManualAvailabilityDayState(day: day, timeZone: timeZone, latestRevision: revision)
    }
    private func checkWeekLimit(replacing report: ManualAvailabilityDay, removed: Bool) throws {
        let bounds = try ManualAvailabilityCalendar.bounds(report.day, zone: report.timeZone)
        let week = try RollingTrainingWeek(anchor: bounds.start, timeZone: report.timeZone)
        let current = try database.rows(
            Self.select + """
                WHERE r.sequence IN (SELECT MAX(sequence) FROM availability_revisions GROUP BY day)
                AND r.day>=? AND r.day<=? AND r.day!=? AND r.kind!='remove'
                """, [.text(week.days[0]), .text(week.days[6]), .text(report.day)],
            map: decodeRevision)
        guard current.allSatisfy({ $0.report.timeZone == report.timeZone }) else {
            throw availabilityError(
                "availability-week-zone-conflict",
                "This bounded weekly registry requires one named source timezone per local week.")
        }
        guard
            current.reduce(removed ? 0 : report.windows.count, { $0 + $1.report.windows.count })
                <= 18
        else {
            throw availabilityError(
                "availability-week-limit",
                "Use at most 18 active confirmed windows in a week. Nothing was truncated.")
        }
    }
    private static let select =
        "SELECT r.payload,r.revision,r.sequence,r.action_id,r.kind,r.recorded_at,r.recorded_at_key,r.day,d.time_zone FROM availability_revisions r JOIN availability_days d ON d.day=r.day "
    func decodeRevision(_ row: SQLiteStatement) throws -> ManualAvailabilityRevision {
        let report = try decoder.decode(ManualAvailabilityDay.self, from: row.blob(0)),
            recordedAt = try EvidenceInstant(row.text(5))
        guard report.day == (try row.text(7)), report.timeZone == (try row.text(8)),
            recordedAt.sortKey == (try row.text(6)),
            row.integer(1) > 0, row.integer(2) > 0,
            let kind = ManualAvailabilityAction(rawValue: try row.text(4))
        else {
            throw availabilityError(
                "invalid-availability-state",
                "An availability revision disagrees with its stored identity.")
        }
        return ManualAvailabilityRevision(
            report: report, revision: row.integer(1), sequence: row.integer(2),
            actionID: try row.text(3), kind: kind, recordedAt: recordedAt)
    }
    private func latest(_ day: String, sequence: Int) throws -> ManualAvailabilityRevision? {
        try database.rows(
            Self.select + " WHERE r.day=? AND r.sequence<=? ORDER BY r.sequence DESC LIMIT 1",
            [.text(day), .integer(sequence)], map: decodeRevision
        ).first
    }
    private func effectiveSequence(_ cutoff: EvidenceInstant?, requested: Int?) throws -> Int {
        let maximum = try database.rows(
            "SELECT COALESCE(MAX(sequence),0) FROM availability_revisions"
        ) { $0.integer(0) }.first!
        let ceiling = requested ?? maximum
        guard ceiling >= 0, ceiling <= maximum else {
            throw availabilityError(
                "invalid-availability-cutoff",
                "The sequence ceiling is outside accepted availability history.")
        }
        if let cutoff {
            return try database.rows(
                "SELECT COALESCE(MAX(sequence),0) FROM availability_revisions WHERE sequence<=? AND recorded_at_key<=?",
                [.integer(ceiling), .text(cutoff.sortKey)]
            ) { $0.integer(0) }.first!
        }
        return ceiling
    }
    public func verifyIntegrity() throws {
        try database.transaction(deferred: true) { try validateInside() }
    }
    func validateInside() throws {
        guard try database.rows("PRAGMA integrity_check", map: { try $0.text(0) }) == ["ok"],
            try database.rows("PRAGMA foreign_key_check", map: { _ in true }).isEmpty
        else {
            throw availabilityError(
                "invalid-availability-state", "Availability database integrity failed.")
        }
        let revisions = try database.rows(Self.select + " ORDER BY sequence", map: decodeRevision)
        var heads: [String: ManualAvailabilityRevision] = [:], clock: EvidenceInstant?
        for revision in revisions {
            let prior = heads[revision.report.day]
            guard revision.revision == (prior?.revision ?? 0) + 1,
                clock == nil || revision.recordedAt >= clock!,
                revision.kind == .confirm
                    ? prior == nil || prior!.isRemoved : prior != nil && !prior!.isRemoved
            else {
                throw availabilityError(
                    "invalid-availability-state",
                    "Invalid availability operation or revision chain.")
            }
            let receipts = try database.rows(
                "SELECT command_hash,command,day,revision FROM availability_receipts WHERE sequence=? AND action_id=?",
                [.integer(revision.sequence), .text(revision.actionID)]
            ) {
                (
                    try $0.blob(0),
                    try decoder.decode(ManualAvailabilityCommand.self, from: $0.blob(1)),
                    try $0.text(2), $0.integer(3)
                )
            }
            guard receipts.count == 1, let receipt = receipts.first,
                receipt.0 == receipt.1.fingerprint,
                receipt.1.day == revision.report.day, receipt.2 == revision.report.day,
                receipt.3 == revision.revision,
                availabilitySame(receipt.1.actionID, revision.actionID),
                receipt.1.kind == revision.kind,
                receipt.1.expectedRevision == prior?.revision,
                let expected = receipt.1.report ?? prior?.report,
                try encoder.encode(expected) == encoder.encode(revision.report)
            else {
                throw availabilityError(
                    "invalid-availability-state",
                    "An availability receipt differs from its revision.")
            }
            heads[revision.report.day] = revision; clock = revision.recordedAt
            let bounds = try ManualAvailabilityCalendar.bounds(
                revision.report.day, zone: revision.report.timeZone)
            let week = try RollingTrainingWeek(
                anchor: bounds.start, timeZone: revision.report.timeZone)
            let active = heads.values.filter {
                !$0.isRemoved && $0.report.day >= week.days[0] && $0.report.day <= week.days[6]
            }
            guard active.allSatisfy({ $0.report.timeZone == revision.report.timeZone }),
                active.reduce(0, { $0 + $1.report.windows.count }) <= 18
            else {
                throw availabilityError(
                    "invalid-availability-state",
                    "Availability history exceeds its weekly bound or mixes source timezones.")
            }
        }
        let receiptCount = try database.rows("SELECT COUNT(*) FROM availability_receipts") {
            $0.integer(0)
        }.first!
        let dayCount = try database.rows("SELECT COUNT(*) FROM availability_days") { $0.integer(0) }
            .first!
        guard receiptCount == revisions.count, dayCount == heads.count else {
            throw availabilityError(
                "invalid-availability-state", "Orphaned availability receipts or dates.")
        }
    }
    private func prepareSchema() throws {
        try database.transaction {
            let id = try database.rows("PRAGMA application_id") { $0.integer(0) }.first!,
                version = try database.rows("PRAGMA user_version") { $0.integer(0) }.first!
            if id == Self.applicationID, version == Self.schemaVersion {
                guard
                    try database.rows(
                        "SELECT profile_id FROM availability_profile WHERE singleton=1",
                        map: { availabilitySame(try $0.text(0), profileID) }
                    ).first == true
                else {
                    throw availabilityError(
                        "availability-profile-conflict", "This registry belongs to another profile."
                    )
                }
                return
            }
            guard id == 0, version == 0,
                try database.rows(
                    "SELECT COUNT(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'",
                    map: { $0.integer(0) }
                ).first == 0
            else {
                throw availabilityError(
                    "unsupported-availability-schema",
                    "This file is not a supported dedicated availability registry.")
            }
            try database.execute(Self.schema)
            try database.run("INSERT INTO availability_profile VALUES (1,?)", [.text(profileID)])
            try database.execute(
                "PRAGMA application_id=\(Self.applicationID); PRAGMA user_version=1;")
        }
    }
    private static let schema = """
        CREATE TABLE availability_profile(singleton INTEGER PRIMARY KEY CHECK(singleton=1),profile_id TEXT NOT NULL COLLATE BINARY);
        CREATE TABLE availability_days(day TEXT PRIMARY KEY NOT NULL,time_zone TEXT NOT NULL);
        CREATE TABLE availability_revisions(sequence INTEGER PRIMARY KEY AUTOINCREMENT,day TEXT NOT NULL REFERENCES availability_days(day),
            revision INTEGER NOT NULL CHECK(revision>0),action_id TEXT NOT NULL UNIQUE COLLATE BINARY,
            kind TEXT NOT NULL CHECK(kind IN ('confirm','correct','remove')),recorded_at_key TEXT NOT NULL,recorded_at TEXT NOT NULL,payload BLOB NOT NULL,UNIQUE(day,revision));
        CREATE INDEX availability_date_history ON availability_revisions(day,sequence);
        CREATE INDEX availability_recorded ON availability_revisions(recorded_at_key,sequence);
        CREATE TABLE availability_receipts(action_id TEXT PRIMARY KEY NOT NULL COLLATE BINARY,command_hash BLOB NOT NULL CHECK(length(command_hash)=32),
            command BLOB NOT NULL,day TEXT NOT NULL,revision INTEGER NOT NULL,sequence INTEGER NOT NULL UNIQUE REFERENCES availability_revisions(sequence),
            FOREIGN KEY(day,revision) REFERENCES availability_revisions(day,revision));
        """
}
