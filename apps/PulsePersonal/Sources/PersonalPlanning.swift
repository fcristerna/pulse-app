import CryptoKit
import Foundation

struct PersonalClass: Identifiable {
    let id: String
    let startInstant: EvidenceInstant
    let endInstant: EvidenceInstant
    var start: Date { startInstant.date }
    var end: Date { endInstant.date }
    let isCancelled: Bool
}

struct PersonalPlanningDay {
    let availability: ManualAvailabilityDayState
    let classes: [PersonalClass]
    let plans: [TrainingPlanItem]
}

struct PersonalProposal {
    let session: TrainingPlanSession
    fileprivate let day: Date
    fileprivate let kind: TrainingKind
    fileprivate let minutes: Int
}

/// Only owner-entered class occurrences belong here. The write transaction also serializes
/// independent journals' edits to the agenda against proposal validation and acceptance.
final class PersonalClassStore {
    let db: SQLiteDatabase

    init(file: URL) throws {
        db = try SQLiteDatabase(file: file)
        try db.transaction {
            let appID = 0x50434C53  // PCLS
            let actual = try db.rows("PRAGMA application_id") { $0.integer(0) }.first
            if actual == 0 {
                guard
                    try db.rows(
                        "SELECT name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'",
                        map: { try $0.text(0) }
                    ).isEmpty
                else {
                    throw WorkoutError(
                        "class-store-identity", "The local class schedule could not be opened.")
                }
                try db.execute(
                    """
                    CREATE TABLE personal_classes (
                        id TEXT PRIMARY KEY, start_at TEXT NOT NULL, end_at TEXT NOT NULL,
                        cancelled INTEGER NOT NULL CHECK(cancelled IN (0,1))
                    );
                    CREATE INDEX classes_by_start ON personal_classes(start_at);
                    PRAGMA application_id=\(appID);
                    PRAGMA user_version=1;
                    """)
            }
            guard try db.rows("PRAGMA application_id", map: { $0.integer(0) }).first == appID,
                try db.rows("PRAGMA user_version", map: { $0.integer(0) }).first == 1
            else {
                throw WorkoutError(
                    "class-store-version",
                    "This class schedule needs a compatible version of Pulse.")
            }
        }
    }

    func inWindow(_ window: EvidenceWindow) throws -> [PersonalClass] {
        try db.rows(
            """
            SELECT id,start_at,end_at,cancelled FROM personal_classes
            WHERE start_at < ? AND end_at > ? ORDER BY start_at,id
            """, [.text(window.end.sortKey), .text(window.start.sortKey)]
        ) { row in
            try PersonalClass(
                id: row.text(0), startInstant: EvidenceInstant(row.text(1) + "Z"),
                endInstant: EvidenceInstant(row.text(2) + "Z"), isCancelled: row.integer(3) == 1)
        }
    }
}

extension PersonalJournal {
    private func bounds(_ date: Date, zone: String) throws -> EvidenceWindow {
        let day = SleepEnergyCalendar.dayString(date, zone: try SleepEnergyCalendar.zone(zone))
        let start = try SleepEnergyCalendar.start(of: day, timeZone: zone)
        let end = try SleepEnergyCalendar.start(
            of: SleepEnergyCalendar.nextDay(day), timeZone: zone)
        return try EvidenceWindow(start: start.canonical, end: end.canonical, timeZone: zone)
    }

    func planning(on date: Date) throws -> PersonalPlanningDay {
        try classes.db.transaction(deferred: true) {
            try planningDay(date, zoneID: Self.storedZoneID(zone()))
        }
    }

    private func planningDay(_ date: Date, zoneID: String) throws -> PersonalPlanningDay {
        let interval = try bounds(date, zone: zoneID)
        return try PersonalPlanningDay(
            availability: availability.day(
                SleepEnergyCalendar.dayString(date, zone: SleepEnergyCalendar.zone(zoneID)),
                timeZone: zoneID),
            classes: classes.inWindow(interval), plans: training.trainingPlan(in: interval).items)
    }

    func saveAvailability(
        on date: Date, start: Date, end: Date, expectedRevision: Int?, actionID: String
    ) throws {
        let timeZone = zone()
        let day = SleepEnergyCalendar.dayString(date, zone: timeZone)
        let interval = try ManualAvailabilityWindow(
            id: "manual", start: EvidenceInstant(date: start).canonical,
            end: EvidenceInstant(date: end).canonical, kinds: TrainingKind.allCases)
        let report = try ManualAvailabilityDay(
            day: day, timeZone: Self.storedZoneID(timeZone), windows: [interval])
        let command: ManualAvailabilityCommand
        if let expectedRevision {
            command = try .correct(
                actionID: actionID, report: report, expectedRevision: expectedRevision)
        } else {
            command = try .confirm(actionID: actionID, report: report)
        }
        try classes.db.transaction { _ = try availability.apply(command, recordedAt: now()) }
    }

    func addClass(id: String, start: Date, end: Date) throws {
        try weightID(id)
        let window = try EvidenceWindow(
            start: EvidenceInstant(date: start).canonical,
            end: EvidenceInstant(date: end).canonical, timeZone: Self.storedZoneID(zone()))
        try classes.db.transaction {
            let matches = try classes.db.rows(
                "SELECT start_at,end_at FROM personal_classes WHERE id=?", [.text(id)]
            ) {
                try ($0.text(0), $0.text(1))
            }
            if let saved = matches.first {
                guard saved.0 == window.start.sortKey && saved.1 == window.end.sortKey else {
                    throw WorkoutError(
                        "class-identity-conflict", "This class already has a different time.")
                }
                return
            }
            let duplicate = try classes.db.rows(
                """
                SELECT id FROM personal_classes WHERE cancelled=0 AND start_at=? AND end_at=? LIMIT 1
                """, [.text(window.start.sortKey), .text(window.end.sortKey)]
            ) { try $0.text(0) }
            guard duplicate.isEmpty else {
                throw WorkoutError(
                    "class-already-scheduled", "This class interval is already on your schedule.")
            }
            guard try !training.trainingPlan(in: window).items.contains(where: { !$0.isCancelled })
            else {
                throw WorkoutError(
                    "class-plan-overlap", "This class overlaps an accepted training session.")
            }
            try classes.db.run(
                "INSERT INTO personal_classes VALUES (?,?,?,0)",
                [.text(id), .text(window.start.sortKey), .text(window.end.sortKey)])
        }
    }

    func cancelClass(id: String) throws {
        try classes.db.transaction {
            guard
                try !classes.db.rows(
                    "SELECT id FROM personal_classes WHERE id=?", [.text(id)],
                    map: { try $0.text(0) }
                ).isEmpty
            else {
                throw WorkoutError("class-not-found", "This class is no longer available.")
            }
            try classes.db.run("UPDATE personal_classes SET cancelled=1 WHERE id=?", [.text(id)])
        }
    }

    func propose(on date: Date, kind: TrainingKind, minutes: Int) throws -> PersonalProposal? {
        try classes.db.transaction(deferred: true) {
            try proposal(on: date, kind: kind, minutes: minutes, captured: now())
        }
    }

    private func proposal(on date: Date, kind: TrainingKind, minutes: Int, captured: Date) throws
        -> PersonalProposal?
    {
        let zoneID = Self.storedZoneID(zone())
        let selected = try planningDay(date, zoneID: zoneID)
        guard let report = selected.availability.report,
            let revision = selected.availability.latestRevision?.revision
        else { return nil }
        let week = try RollingTrainingWeek(anchor: EvidenceInstant(date: date), timeZone: zoneID)
        let windows = try report.windows.map {
            try ConfirmedTrainingWindow(
                id: $0.id, revision: revision, start: $0.start,
                end: $0.end, timeZone: zoneID, kinds: $0.kinds)
        }
        var busy = selected.classes.filter { !$0.isCancelled }.map {
            PlannerCommitment(
                id: "class." + $0.id, start: "", end: "",
                startUTC: $0.startInstant.canonical, endUTC: $0.endInstant.canonical)
        }
        busy += selected.plans.filter { !$0.isCancelled }.map {
            PlannerCommitment(
                id: "plan." + $0.session.id, start: "", end: "", startUTC: $0.session.start,
                endUTC: $0.session.end)
        }
        let context = try RollingPlanningContext.build(
            week: week, asOf: EvidenceInstant(date: captured), confirmed: windows, accepted: busy)
        let request = PlannerRequest(id: "session", kind: kind, minutes: minutes)
        let input = try context.makePlannerInput(requests: [request])
        guard let slot = try TrainingPlanner.solve(input).placements.first else { return nil }
        var focus: StrengthSequence?
        if kind == .strength {
            let start = try EvidenceInstant(slot.startUTC)
            let reserved = try training.trainingPlan(in: week.interval).items.filter {
                !$0.isCancelled && $0.session.activity == .strength
            }
            // Inserting before a fixed sequence must never move or relabel it. Offer the
            // free interval without a speculative focus. Chronological additions can rotate.
            if try !reserved.contains(where: { try EvidenceInstant($0.session.start) >= start }) {
                let previous: TrainingPlanItem?
                if let prior = reserved.last(where: { $0.session.strengthFocus != nil }) {
                    previous = prior
                } else {
                    previous = try training.lastCompletedStrengthPlan(
                        before: TrainingPlanner.utcTimestamp(captured))
                }
                focus =
                    previous?.session.strengthFocus.flatMap(StrengthSequence.init(rawValue:))?.next
                    ?? .push
            }
        }

        // Use local source revisions and exact placement. Wall-clock ticks alone must not stale an unexpired draft.
        var identity = [
            report.day, zoneID, String(revision), kind.rawValue, String(minutes), slot.startUTC,
            slot.endUTC,
            focus?.rawValue ?? "",
        ]
        for item in selected.classes {
            identity.append(contentsOf: [item.id, item.isCancelled ? "cancelled" : "scheduled"])
        }
        for plan in selected.plans {
            identity.append(contentsOf: [plan.session.id, String(plan.version)])
        }
        let digest = SHA256.hash(data: try JSONEncoder().encode(identity)).map {
            String(format: "%02x", $0)
        }.joined()
        let session = try TrainingPlanSession(
            id: "personal.plan." + digest, activity: WorkoutActivity(rawValue: kind.rawValue)!,
            start: slot.startUTC, end: slot.endUTC, strengthFocus: focus?.rawValue)
        return PersonalProposal(session: session, day: date, kind: kind, minutes: minutes)
    }

    @discardableResult
    func accept(_ proposed: PersonalProposal, actionID: String) throws -> TrainingPlanReceipt {
        try classes.db.transaction {
            let captured = now()
            let command = try TrainingPlanCommand.accept(
                actionID: actionID, session: proposed.session)
            // A committed retry is recognized by the canonical ledger even after its slot is past.
            if try training.planItem(id: proposed.session.id) == nil {
                guard
                    let fresh = try proposal(
                        on: proposed.day, kind: proposed.kind, minutes: proposed.minutes,
                        captured: captured),
                    fresh.session == proposed.session
                else {
                    throw WorkoutError(
                        "stale-personal-proposal",
                        "Your schedule changed. Generate a new proposal before accepting.")
                }
            }
            return try training.applyPlanCommand(command, recordedAt: captured)
        }
    }

    func plan(id: String) throws -> TrainingPlanItem? { try training.planItem(id: id) }

    @discardableResult
    func complete(_ item: TrainingPlanItem, workout: WorkoutCommand, actionID: String) throws
        -> TrainingPlanReceipt
    {
        try classes.db.transaction {
            try training.applyPlanCommand(
                .saveAndLink(
                    actionID: actionID, itemID: item.session.id,
                    expectedVersion: item.version, workout: workout), recordedAt: now())
        }
    }
}
