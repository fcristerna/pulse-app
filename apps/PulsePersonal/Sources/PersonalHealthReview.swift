import Foundation

/// An existing entry that an imported workout may duplicate.
enum HealthMatch: Identifiable {
    /// A saved workout entered by the owner, including one logged from an accepted plan.
    case entry(WorkoutHistoryEntry)
    /// An accepted plan that has no workout yet.
    case plan(TrainingPlanItem)

    var id: String {
        switch self {
        case .entry(let entry): "entry-" + entry.id
        case .plan(let item): "plan-" + item.session.id
        }
    }
}

extension PersonalJournal {
    /// Imported times overlap an entry when they fall within this margin of its estimated span.
    static let healthMatchTolerance: TimeInterval = 30 * 60

    /// Source start and end for an imported workout; start plus duration for an owner entry.
    static func span(_ entry: WorkoutHistoryEntry) -> (start: Date, end: Date)? {
        if let timing = entry.evidenceTiming,
            let start = try? EvidenceInstant(timing.sourceStartedAt).date,
            let end = try? EvidenceInstant(timing.sourceEndedAt).date
        {
            return (start, end)
        }
        guard let start = try? EvidenceInstant(entry.revision.startedAt).date else { return nil }
        // Unknown owner durations are treated as an hour for matching only.
        return (
            start,
            start.addingTimeInterval(TimeInterval((entry.revision.durationMinutes ?? 60) * 60))
        )
    }

    private static func compatible(_ a: WorkoutActivity, _ b: WorkoutActivity) -> Bool {
        a == b || a == .other || b == .other
    }

    /// Saved owner entries and open plans whose time and activity resemble an imported workout.
    /// Other imported workouts are never proposed: a distinct source record is a distinct workout,
    /// even when the times overlap.
    func healthMatches(for pending: WorkoutHistoryEntry) throws -> [HealthMatch] {
        guard pending.observation != nil, let span = Self.span(pending) else { return [] }
        let margin = Self.healthMatchTolerance
        let entries = try training.log(limit: 200).history.filter { entry in
            guard entry.observation == nil,
                Self.compatible(entry.revision.activity, pending.revision.activity),
                let other = Self.span(entry)
            else { return false }
            return other.start <= span.end + margin && other.end >= span.start - margin
        }
        let window = try EvidenceWindow(
            start: EvidenceInstant(date: span.start.addingTimeInterval(-86_400)).original,
            end: EvidenceInstant(date: span.end.addingTimeInterval(86_400)).original,
            timeZone: Self.storedZoneID(zone()))
        let plans = try training.trainingPlan(in: window).items.filter { item in
            guard !item.isCancelled, item.workoutID == nil,
                Self.compatible(item.session.activity, pending.revision.activity),
                let start = try? EvidenceInstant(item.session.start).date,
                let end = try? EvidenceInstant(item.session.end).date
            else { return false }
            return start <= span.end + margin && end >= span.start - margin
        }
        return entries.map(HealthMatch.entry) + plans.map(HealthMatch.plan)
    }

    /// Confirms an imported workout with the owner's details. With a plan, the confirmation and the
    /// plan link commit together.
    @discardableResult
    func confirmHealthWorkout(
        _ pending: WorkoutHistoryEntry, exercises: [WorkoutExercise], feeling: WorkoutFeeling?,
        plan: TrainingPlanItem?, actionID: String
    ) throws -> WorkoutReceipt? {
        guard pending.observation != nil, pending.revision.phase == .review else {
            throw WorkoutError(
                "invalid-phase", "Only an Apple Health workout waiting for review can be confirmed."
            )
        }
        guard try healthSync.duplicateDecisions()[pending.id] == nil else {
            throw WorkoutError(
                "review-decision-conflict",
                "This workout is marked as a duplicate. Undo that before confirming it.")
        }
        let command = try WorkoutCommand.review(
            commandId: actionID, sessionId: pending.id,
            expectedRevision: pending.revision.version,
            exercises: exercises, feeling: feeling)
        if let plan {
            return try complete(plan, workout: command, actionID: actionID + ".plan").workoutReceipt
        }
        return try apply(command)
    }

    /// Keeps the owner's entry, with any plan link, and hides the imported copy from review.
    func markHealthDuplicate(_ pending: WorkoutHistoryEntry, of entry: WorkoutHistoryEntry) throws {
        guard pending.observation != nil, pending.revision.phase == .review,
            entry.revision.phase == .saved, entry.id != pending.id
        else {
            throw WorkoutError(
                "invalid-duplicate",
                "Choose a saved entry for a workout that is waiting for review.")
        }
        try healthSync.recordDuplicate(sessionID: pending.id, of: entry.id, at: now())
    }

    func undoHealthDuplicate(sessionID: String) throws {
        try healthSync.undoDuplicate(sessionID: sessionID)
    }

    /// Imported workouts the owner marked as duplicates, with the entry each one duplicates.
    func healthDuplicates(limit: Int = 50) throws -> [(
        imported: WorkoutHistoryEntry, entry: String
    )] {
        let decisions = try healthSync.duplicateDecisions()
        return try training.log(limit: limit).inbox.compactMap { pending in
            decisions[pending.id].map { (pending, $0) }
        }
    }
}
