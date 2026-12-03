import Foundation

/// An existing entry that an imported workout may duplicate.
enum HealthMatch: Identifiable {
    /// A saved workout entered by the owner, including one logged from an accepted plan.
    case entry(WorkoutHistoryEntry)
    /// An accepted plan that has no workout yet.
    case plan(TrainingPlanItem)
    /// The same workout recorded by another app at the same time.
    case recording(WorkoutHistoryEntry, app: String)

    var id: String {
        switch self {
        case .entry(let entry): "entry-" + entry.id
        case .plan(let item): "plan-" + item.session.id
        case .recording(let entry, _): "recording-" + entry.id
        }
    }
}

extension PersonalJournal {
    /// Imported times overlap an entry when they fall within this margin of its estimated span.
    static let healthMatchTolerance: TimeInterval = 30 * 60
    /// Share of the shorter recording that another app must cover to be the same workout.
    static let recordingOverlap = 0.5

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
    /// Another import is proposed only when a different app recorded at least half of the same time.
    /// Two recordings from one app are separate workouts, even when they overlap.
    func healthMatches(for pending: WorkoutHistoryEntry) throws -> [HealthMatch] {
        guard pending.observation != nil, let span = Self.span(pending) else { return [] }
        let margin = Self.healthMatchTolerance
        let entries = try logPages(until: span.start.addingTimeInterval(-86_400)).history.filter {
            entry in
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
        return try recordings(matching: pending) + entries.map(HealthMatch.entry)
            + plans.map(HealthMatch.plan)
    }

    /// The same workout recorded by a different app, waiting or already saved.
    func recordings(matching entry: WorkoutHistoryEntry) throws -> [HealthMatch] {
        guard entry.observation != nil, let span = Self.span(entry),
            let own = try detail(for: entry)
        else { return [] }
        let hidden = try activeDuplicates()
        let log = try logPages(until: span.start.addingTimeInterval(-86_400))
        return try (log.inbox + log.history).compactMap { other in
            guard other.id != entry.id, other.observation != nil, hidden[other.id] == nil,
                hidden[entry.id] == nil,
                Self.compatible(other.revision.activity, entry.revision.activity),
                let theirs = try detail(for: other), theirs.appID != own.appID,
                let time = Self.span(other)
            else { return nil }
            let shared = min(span.end, time.end).timeIntervalSince(max(span.start, time.start))
            let shorter = min(
                span.end.timeIntervalSince(span.start), time.end.timeIntervalSince(time.start))
            guard shorter > 0, shared >= shorter * Self.recordingOverlap else { return nil }
            return .recording(other, app: theirs.appName)
        }
    }

    func detail(for entry: WorkoutHistoryEntry) throws -> HealthWorkoutDetail? {
        guard let key = entry.evidenceTiming?.key else { return nil }
        return try healthSync.detail(namespace: key.namespace, sourceID: key.sourceID)
    }

    /// Confirms an imported workout with the owner's details. With a plan, the confirmation and the
    /// plan link commit together.
    @discardableResult
    func confirmHealthWorkout(
        _ pending: WorkoutHistoryEntry, exercises: [WorkoutExercise], feeling: WorkoutFeeling?,
        plan: TrainingPlanItem?, actionID: String,
        combineWith other: WorkoutHistoryEntry? = nil
    ) throws -> WorkoutReceipt? {
        guard pending.observation != nil, pending.revision.phase == .review else {
            throw WorkoutError(
                "invalid-phase", "Only an Apple Health workout waiting for review can be confirmed."
            )
        }
        guard try activeDuplicates()[pending.id] == nil else {
            throw WorkoutError(
                "review-decision-conflict",
                "This workout is marked as a duplicate. Undo that before confirming it.")
        }
        if let other {
            let pair = try combination(pending, other)
            guard pair.main.revision.phase == .review else {
                throw WorkoutError(
                    "invalid-duplicate",
                    "The other recording is already saved. Mark this one as the same workout.")
            }
            // The copy is hidden first. If the confirmation then fails, the decision is taken back.
            try hide(pair.hidden, behind: pair.main)
            do {
                return try confirmHealthWorkout(
                    pair.main, exercises: exercises, feeling: feeling, plan: plan,
                    actionID: actionID)
            } catch {
                try? healthSync.undoDuplicate(sessionID: pair.hidden.id)
                throw error
            }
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
        guard pending.observation != nil, entry.revision.phase == .saved, entry.id != pending.id
        else {
            throw WorkoutError(
                "invalid-duplicate",
                "Choose a saved entry for a workout that is waiting for review.")
        }
        try requireHideable(pending)
        try hide(pending, behind: entry)
    }

    /// Combines two recordings of one workout that are both saved, so it counts once.
    @discardableResult
    func combineSaved(_ a: WorkoutHistoryEntry, _ b: WorkoutHistoryEntry) throws
        -> WorkoutHistoryEntry
    {
        guard a.revision.phase == .saved, b.revision.phase == .saved else {
            throw WorkoutError("invalid-duplicate", "Both recordings need to be saved first.")
        }
        let pair = try combination(a, b)
        try hide(pair.hidden, behind: pair.main)
        return pair.main
    }

    private func hide(_ copy: WorkoutHistoryEntry, behind main: WorkoutHistoryEntry) throws {
        // A decision whose main workout is gone no longer applies and must not block a new one.
        let active = try activeDuplicates()
        for id in try healthSync.duplicateDecisions().keys where active[id] == nil {
            try healthSync.undoDuplicate(sessionID: id)
        }
        try healthSync.recordDuplicate(sessionID: copy.id, of: main.id, at: now())
    }

    /// Nothing the owner added may disappear with a hidden copy.
    private func requireHideable(_ entry: WorkoutHistoryEntry) throws {
        guard entry.observation != nil else {
            throw WorkoutError(
                "invalid-duplicate", "An entry you logged stays as the main workout.")
        }
        guard entry.revision.exercises.isEmpty, entry.revision.feeling == nil,
            try !training.isLinkedToPlan(workoutID: entry.id)
        else {
            throw WorkoutError(
                "duplicate-has-details",
                "This recording has your exercises, effort or a planned session. Keep it as the main workout."
            )
        }
    }

    /// Apple's recording is the main one when possible, because it carries the watch measurements. A copy
    /// with owner details or a plan is never hidden.
    func combination(_ a: WorkoutHistoryEntry, _ b: WorkoutHistoryEntry) throws
        -> (main: WorkoutHistoryEntry, hidden: WorkoutHistoryEntry)
    {
        guard try recordings(matching: a).contains(where: { $0.id == "recording-" + b.id }) else {
            throw WorkoutError("invalid-duplicate", "These recordings are not the same workout.")
        }
        let appleFirst = try detail(for: b)?.isAppleWorkout == true ? (b, a) : (a, b)
        let savedFirst =
            a.revision.phase == b.revision.phase
            ? appleFirst : a.revision.phase == .saved ? (a, b) : (b, a)
        do {
            try requireHideable(savedFirst.1)
            return (savedFirst.0, savedFirst.1)
        } catch let error as WorkoutError
            where error.code == "duplicate-has-details" && a.revision.phase == b.revision.phase
        {
            try requireHideable(savedFirst.0)
            return (savedFirst.1, savedFirst.0)
        }
    }

    /// Totals for a workout and the copies combined with it. Each value comes from one recording and names
    /// its app: Apple's first, then this one, then the rest. Values are never added or averaged.
    func workoutFacts(for entry: WorkoutHistoryEntry) throws -> WorkoutFacts {
        let copies = try activeDuplicates().filter { $0.value == entry.id }.keys.sorted()
        var details = try [detail(for: entry)].compactMap { $0 }
        for id in copies {
            if let key = try training.workoutEvidenceState(sessionID: id).timing?.key,
                let detail = try healthSync.detail(namespace: key.namespace, sourceID: key.sourceID)
            {
                details.append(detail)
            }
        }
        let ordered = details.filter(\.isAppleWorkout) + details.filter { !$0.isAppleWorkout }
        func pick(_ value: (HealthWorkoutDetail) -> Double?) -> WorkoutFact? {
            for detail in ordered {
                if let known = value(detail) {
                    return WorkoutFact(value: known, app: detail.appName)
                }
            }
            return nil
        }
        var apps: [String] = []
        for name in ordered.map(\.appName) where !apps.contains(name) { apps.append(name) }
        return WorkoutFacts(
            apps: apps, energy: pick(\.activeEnergyKilocalories),
            averageHeartRate: pick(\.averageHeartRate),
            maximumHeartRate: pick(\.maximumHeartRate), distance: pick(\.distanceMeters))
    }

    func undoHealthDuplicate(sessionID: String) throws {
        try healthSync.undoDuplicate(sessionID: sessionID)
    }

    /// Imported workouts the owner marked as duplicates, with the entry each one duplicates.
    func healthDuplicates(limit: Int = 50) throws -> [(
        imported: WorkoutHistoryEntry, entry: String
    )] {
        let decisions = try activeDuplicates()
        guard !decisions.isEmpty else { return [] }
        var found: [(imported: WorkoutHistoryEntry, entry: String)] = []
        var start = 0
        while found.count < min(limit, decisions.count) {
            let page = try training.log(limit: 200, offset: start)
            for copy in page.inbox + page.history {
                if let main = decisions[copy.id] { found.append((copy, main)) }
            }
            if page.inbox.count < 200 && page.history.count < 200 { break }
            start += 200
        }
        return Array(found.prefix(limit))
    }
}

struct WorkoutFact: Equatable {
    let value: Double
    let app: String
}

struct WorkoutFacts: Equatable {
    let apps: [String]
    let energy: WorkoutFact?
    let averageHeartRate: WorkoutFact?
    let maximumHeartRate: WorkoutFact?
    let distance: WorkoutFact?
}

extension WorkoutStore {
    func isLinkedToPlan(workoutID: String) throws -> Bool {
        try !database.rows(
            "SELECT 1 FROM training_plan_links WHERE workout_id = ?", [.text(workoutID)],
            map: { $0.integer(0) }
        ).isEmpty
    }
}
