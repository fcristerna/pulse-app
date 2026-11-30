import Foundation

private func invalidReview(_ message: String) -> WorkoutError {
    WorkoutError("invalid-weekly-review", message)
}
private func reviewID(_ value: String) -> Data { Data(value.utf8) }
private func sameReviewID(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true;
    case (.some(let x), .some(let y)): return reviewID(x) == reviewID(y);
    default: return false
    }
}

/// Seven local calendar dates. throughDay is inclusive; all instant ranges are half-open.
public struct WeeklyReviewWindow: Encodable, Equatable, Sendable {
    public let startDay: String
    public let endDay: String
    public let throughDay: String
    public let timeZone: String
    public let days: [String]
    public let start: EvidenceInstant
    public let end: EvidenceInstant
    public let elapsedEnd: EvidenceInstant
    private let boundaries: [EvidenceInstant]

    public init(startDay: String, throughDay: String, timeZone: String) throws {
        let days = try (0..<7).map { try SleepEnergyCalendar.nextDay(startDay, adding: $0) }
        guard days.contains(throughDay) else {
            throw invalidReview("The elapsed date must belong to this seven-day review.")
        }
        let boundaryDays = days + [try SleepEnergyCalendar.nextDay(startDay, adding: 7)]
        let boundaries = try boundaryDays.map {
            try SleepEnergyCalendar.start(of: $0, timeZone: timeZone)
        }
        self.startDay = startDay; self.endDay = days[6]; self.throughDay = throughDay;
        self.timeZone = timeZone
        self.days = days; self.boundaries = boundaries; self.start = boundaries[0];
        self.end = boundaries[7]
        self.elapsedEnd = boundaries[days.firstIndex(of: throughDay)! + 1]
    }
    private enum CodingKeys: String, CodingKey {
        case startDay, endDay, throughDay, timeZone, days, start, end, elapsedEnd
    }
    fileprivate func dayIndex(_ time: ReviewWorkoutTime) -> Int? {
        for index in days.indices
        where time.whole >= String(boundaries[index].canonical.prefix(19))
            && time.whole < String(boundaries[index + 1].canonical.prefix(19))
        { return index }
        return nil
    }
    fileprivate func isElapsed(_ time: ReviewWorkoutTime) -> Bool {
        time.whole >= String(start.canonical.prefix(19))
            && time.whole < String(elapsedEnd.canonical.prefix(19))
    }
}

public struct WeeklyReviewWorkoutRecord: Sendable {
    public let entry: WorkoutHistoryEntry
    public let linkedPlanID: String?
    public init(entry: WorkoutHistoryEntry, linkedPlanID: String? = nil) {
        self.entry = entry; self.linkedPlanID = linkedPlanID
    }
}
/// Adapter contract: latest records from a complete bounded window read and consistent plan snapshot.
/// capturedAt is acquisition metadata, not a claim of historical as-of reconstruction.
public struct WeeklyReviewTrainingInput: Sendable {
    public let workouts: [WeeklyReviewWorkoutRecord]
    public let plans: [TrainingPlanItem]
    public let capturedAt: String
    public init(
        workouts: [WeeklyReviewWorkoutRecord], plans: [TrainingPlanItem], capturedAt: String
    ) throws {
        self.workouts = workouts; self.plans = plans
        self.capturedAt = try EvidenceInstant(capturedAt).canonical
    }
}

public enum WeeklyReviewDurationOrigin: String, Encodable, Sendable {
    case manualMinutes, sourceMinutes, sourceActiveSeconds, unknown, sourceRemoved
}
public enum WeeklyReviewPlanStatus: String, Encodable, Sendable {
    case unlinkedElapsed, upcoming, cancelled, linkedThisWeek, linkedOutsideElapsed,
        linkedOutsideWindow, linkedUnavailable
}
public enum WeeklyReviewDiaryState: String, Encodable, Sendable {
    case reported, missing, upcoming, unavailable
}
public struct WeeklyReviewWorkoutFact: Encodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let revision: Int
    public let activity: WorkoutActivity
    public let startedAt: String
    public let phase: WorkoutPhase
    public let durationSeconds: String?
    public let durationOrigin: WeeklyReviewDurationOrigin
    public let sourceRemoved: Bool
    public let linkedPlanID: String?
    public let origin: String
    public let sourceID: String?
    public let exercises: [WorkoutExercise]
    public let feeling: WorkoutFeeling?
    public static func == (a: Self, b: Self) -> Bool {
        sameReviewID(a.id, b.id) && a.revision == b.revision && a.activity == b.activity
            && a.startedAt == b.startedAt && a.phase == b.phase
            && a.durationSeconds == b.durationSeconds
            && a.durationOrigin == b.durationOrigin && a.sourceRemoved == b.sourceRemoved
            && sameReviewID(a.linkedPlanID, b.linkedPlanID) && a.origin == b.origin
            && sameReviewID(a.sourceID, b.sourceID) && a.exercises == b.exercises
            && a.feeling == b.feeling
    }
}
public struct WeeklyReviewPlanFact: Encodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let version: Int
    public let activity: WorkoutActivity
    public let strengthFocus: String?
    public let start: String
    public let end: String
    public let workoutID: String?
    public let status: WeeklyReviewPlanStatus
    public let linkedWorkout: WeeklyReviewWorkoutFact?
    public static func == (a: Self, b: Self) -> Bool {
        sameReviewID(a.id, b.id) && a.version == b.version && a.activity == b.activity
            && a.strengthFocus == b.strengthFocus && a.start == b.start && a.end == b.end
            && sameReviewID(a.workoutID, b.workoutID) && a.status == b.status
            && a.linkedWorkout == b.linkedWorkout
    }
}
public struct WeeklyReviewDiaryFact: Encodable, Equatable, Identifiable, Sendable {
    public var id: String { morningDay }
    public let morningDay: String
    public let timeZone: String
    public let energy: Int
    public let estimatedBedtime: String?
    public let estimatedWakeTime: String?
    public let estimatedWindowSeconds: String?
    public let revision: Int
    public let sequence: Int
    public let actionID: String
    public let recordedAt: String
    public static func == (a: Self, b: Self) -> Bool {
        a.morningDay == b.morningDay && a.timeZone == b.timeZone && a.energy == b.energy
            && a.estimatedBedtime == b.estimatedBedtime
            && a.estimatedWakeTime == b.estimatedWakeTime
            && a.estimatedWindowSeconds == b.estimatedWindowSeconds && a.revision == b.revision
            && a.sequence == b.sequence && sameReviewID(a.actionID, b.actionID)
            && a.recordedAt == b.recordedAt
    }
}
public struct WeeklyReviewDay: Encodable, Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String
    public let isElapsed: Bool
    public let workouts: [WeeklyReviewWorkoutFact]
    public let plans: [WeeklyReviewPlanFact]
    public let diary: WeeklyReviewDiaryFact?
    public let diaryState: WeeklyReviewDiaryState
}
public struct WeeklyReviewEnergyCount: Encodable, Equatable, Sendable {
    public let rating: Int; public let count: Int
}
public struct WeeklyReviewDiarySummary: Encodable, Equatable, Sendable {
    public let elapsedDayCount: Int
    public let reportedMorningCount: Int
    public let missingMorningCount: Int
    public let estimatedWindowCount: Int
    public let bedtimeOnlyCount: Int
    public let wakeOnlyCount: Int
    public let energyOnlyCount: Int
    public let energyCounts: [WeeklyReviewEnergyCount]
}
public struct WeeklyReviewTrainingSummary: Encodable, Equatable, Sendable {
    public let savedWorkoutCount: Int
    public let unlinkedSavedWorkoutCount: Int
    public let pendingReviewCount: Int
    public let sourceRemovedCount: Int
    public let knownDurationCount: Int
    public let unknownDurationCount: Int
    public let knownDurationSeconds: String
    public let planCount: Int
    public let elapsedPlanCount: Int
    public let elapsedCancelledPlanCount: Int
    public let elapsedUnlinkedPlanCount: Int
    public let elapsedLinkedThisWeekCount: Int
    public let elapsedLinkedOutsideElapsedCount: Int
    public let elapsedLinkedOutsideWindowCount: Int
    public let elapsedLinkedUnavailableCount: Int
    public let upcomingPlanCount: Int
}
public struct WeeklyReviewSnapshot: Encodable, Equatable, Sendable {
    public let window: WeeklyReviewWindow
    public let days: [WeeklyReviewDay]
    public let training: WeeklyReviewTrainingSummary?
    public let diary: WeeklyReviewDiarySummary?
    public let trainingCapturedAt: String?
    public let diaryAsOf: String?
    public let diaryAsOfSequence: Int?
}

/// Legacy WorkoutRevision instants are validated UTC but can retain >18 fraction digits.
/// Only whole-second midnight boundaries decide week/day membership; fractions remain exact for ordering.
private struct ReviewWorkoutTime: Comparable {
    let whole: String
    let fraction: String
    init(_ raw: String) throws {
        guard raw.utf8.count >= 20, raw.utf8.count <= 65_536, raw.hasSuffix("Z") else {
            throw invalidReview("A workout start is not canonical UTC.")
        }
        let text = raw.dropLast()
        whole = String(text.prefix(19))
        _ = try EvidenceInstant(whole + "Z")
        let remainder = text.dropFirst(19)
        if remainder.isEmpty {
            fraction = ""
        } else {
            guard remainder.first == ".", remainder.count > 1,
                remainder.dropFirst().utf8.allSatisfy({ (48...57).contains($0) })
            else { throw invalidReview("A workout start has invalid fractional precision.") }
            fraction = String(
                remainder.dropFirst().reversed().drop(while: { $0 == "0" }).reversed())
        }
    }
    static func < (a: Self, b: Self) -> Bool {
        a.whole == b.whole ? a.fraction < b.fraction : a.whole < b.whole
    }
}

public enum WeeklyReview {
    public static func build(
        window: WeeklyReviewWindow, training: WeeklyReviewTrainingInput?, diary: SleepEnergyWeek?
    ) throws -> WeeklyReviewSnapshot {
        var workoutsByDay = Array(repeating: [WeeklyReviewWorkoutFact](), count: 7)
        var plansByDay = Array(repeating: [WeeklyReviewPlanFact](), count: 7)
        var workoutMap: [Data: (WeeklyReviewWorkoutFact, ReviewWorkoutTime)] = [:]
        var planMap: [Data: TrainingPlanItem] = [:]
        if let training {
            guard training.workouts.count <= 4096, training.plans.count <= 4096 else {
                throw invalidReview("The review input exceeds its supported bounded snapshot.")
            }
            for item in training.workouts {
                let fact = try workoutFact(item.entry, linkedPlanID: item.linkedPlanID)
                let time = try ReviewWorkoutTime(fact.startedAt)
                if let existing = workoutMap[reviewID(fact.id)] {
                    guard existing.0 == fact else {
                        throw invalidReview("A workout identity has conflicting review facts.")
                    }
                } else {
                    workoutMap[reviewID(fact.id)] = (fact, time)
                }
            }
            for item in training.plans {
                if let existing = planMap[reviewID(item.session.id)] {
                    let previousProof = try existing.workout.map {
                        try workoutFact($0, linkedPlanID: existing.session.id)
                    }
                    let incomingProof = try item.workout.map {
                        try workoutFact($0, linkedPlanID: item.session.id)
                    }
                    guard existing.version == item.version, existing.session == item.session,
                        existing.isCancelled == item.isCancelled,
                        sameReviewID(existing.workoutID, item.workoutID),
                        previousProof == incomingProof
                    else {
                        throw invalidReview("A planned identity has conflicting review facts.")
                    }
                } else {
                    planMap[reviewID(item.session.id)] = item
                }
            }
            var linkedOwners: [Data: Data] = [:]
            for item in planMap.values {
                if let id = item.workoutID, !item.isCancelled {
                    if let previous = linkedOwners[reviewID(id)],
                        previous != reviewID(item.session.id)
                    {
                        throw invalidReview("One workout cannot complete two accepted plans.")
                    }
                    linkedOwners[reviewID(id)] = reviewID(item.session.id)
                }
            }
            for (fact, time) in workoutMap.values {
                guard let index = window.dayIndex(time),
                    !(fact.phase == .review && fact.sourceRemoved)
                else { continue }
                workoutsByDay[index].append(fact)
            }
            for item in planMap.values {
                let plannedTime = try ReviewWorkoutTime(item.session.start)
                guard let index = window.dayIndex(plannedTime) else { continue }
                let end = try EvidenceInstant(item.session.end)
                let status: WeeklyReviewPlanStatus
                var linked: WeeklyReviewWorkoutFact?
                if item.isCancelled {
                    status = .cancelled
                } else if let workoutID = item.workoutID {
                    var target: (WeeklyReviewWorkoutFact, ReviewWorkoutTime)?
                    if let candidate = workoutMap[reviewID(workoutID)] {
                        if sameReviewID(candidate.0.linkedPlanID, item.session.id),
                            candidate.0.phase == .saved
                        {
                            if let embedded = item.workout {
                                let proof = try workoutFact(embedded, linkedPlanID: item.session.id)
                                if proof == candidate.0 { target = candidate }
                            } else {
                                target = candidate
                            }
                        }
                    } else if let embedded = item.workout, sameReviewID(embedded.id, workoutID),
                        embedded.revision.phase == .saved
                    {
                        let time = try ReviewWorkoutTime(embedded.revision.startedAt)
                        // Embedded history proves outside-window links only. An in-window
                        // absent record or conflicting explicit link must stay unavailable.
                        if window.dayIndex(time) == nil {
                            target = (
                                try workoutFact(embedded, linkedPlanID: item.session.id), time
                            )
                        }
                    }
                    if let target {
                        linked = target.0
                        if window.dayIndex(target.1) == nil {
                            status = .linkedOutsideWindow
                        } else if window.isElapsed(target.1) {
                            status = .linkedThisWeek
                        } else {
                            status = .linkedOutsideElapsed
                        }
                    } else {
                        status = .linkedUnavailable
                    }
                } else {
                    status = end <= window.elapsedEnd ? .unlinkedElapsed : .upcoming
                }
                plansByDay[index].append(
                    WeeklyReviewPlanFact(
                        id: item.session.id, version: item.version,
                        activity: item.session.activity, strengthFocus: item.session.strengthFocus,
                        start: item.session.start, end: item.session.end, workoutID: item.workoutID,
                        status: status, linkedWorkout: linked))
            }
        }
        for index in 0..<7 {
            workoutsByDay[index].sort { a, b in
                let x = try! ReviewWorkoutTime(a.startedAt), y = try! ReviewWorkoutTime(b.startedAt)
                return x == y ? a.id.utf8.lexicographicallyPrecedes(b.id.utf8) : x < y
            }
            plansByDay[index].sort { a, b in
                let x = try! ReviewWorkoutTime(a.start), y = try! ReviewWorkoutTime(b.start)
                return x == y ? a.id.utf8.lexicographicallyPrecedes(b.id.utf8) : x < y
            }
        }
        var diaryMap: [String: SleepEnergyRevision] = [:]
        if let diary {
            guard diary.startDay == window.startDay, diary.rows.count == 7,
                Set(diary.rows.map(\.morningDay)) == Set(window.days), diary.asOfSequence >= 0
            else { throw invalidReview("The diary snapshot does not cover this seven-day window.") }
            var sequences = Set<Int>(), actions = Set<Data>()
            for row in diary.rows {
                if let record = row.record {
                    guard record.entry.morningDay == row.morningDay,
                        record.entry.timeZone == window.timeZone, record.revision > 0,
                        record.sequence > 0,
                        record.sequence <= diary.asOfSequence,
                        sequences.insert(record.sequence).inserted,
                        actions.insert(reviewID(record.actionID)).inserted
                    else { throw invalidReview("A diary fact differs from its morning or cutoff.") }
                    if let cutoff = diary.asOf, record.recordedAt > cutoff {
                        throw invalidReview(
                            "A diary fact exceeds its declared availability cutoff.")
                    }
                    diaryMap[row.morningDay] = record
                }
            }
        }
        let elapsedDays = window.days.filter { $0 <= window.throughDay }
        let days = window.days.enumerated().map { index, day -> WeeklyReviewDay in
            let elapsed = day <= window.throughDay
            let fact: WeeklyReviewDiaryFact?
            let state: WeeklyReviewDiaryState
            if !elapsed {
                fact = nil; state = .upcoming
            } else if diary == nil {
                fact = nil; state = .unavailable
            } else if let record = diaryMap[day] {
                let entry = record.entry
                fact = WeeklyReviewDiaryFact(
                    morningDay: day, timeZone: entry.timeZone, energy: entry.energy,
                    estimatedBedtime: entry.estimatedBedtime,
                    estimatedWakeTime: entry.estimatedWakeTime,
                    estimatedWindowSeconds: entry.estimatedWindowSeconds, revision: record.revision,
                    sequence: record.sequence, actionID: record.actionID,
                    recordedAt: record.recordedAt.original)
                state = .reported
            } else {
                fact = nil; state = .missing
            }
            return WeeklyReviewDay(
                day: day, isElapsed: elapsed, workouts: workoutsByDay[index],
                plans: plansByDay[index], diary: fact, diaryState: state)
        }
        let trainingSummary: WeeklyReviewTrainingSummary?
        if training != nil {
            let elapsed = workoutMap.values.filter { window.isElapsed($0.1) }.map(\.0)
            let saved = elapsed.filter { $0.phase == .saved }
            let pending = elapsed.filter { $0.phase == .review && !$0.sourceRemoved }
            let known = saved.compactMap(\.durationSeconds)
            var sum = Decimal.zero
            for text in known {
                guard var value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
                else { throw invalidReview("A recorded duration is not exact decimal text.") }
                var previous = sum
                guard NSDecimalAdd(&sum, &previous, &value, .plain) == .noError else {
                    throw invalidReview(
                        "Recorded duration exceeds the review's exact numeric range.")
                }
            }
            let plans = plansByDay.flatMap { $0 }
            let ended = plans.filter { try! EvidenceInstant($0.end) <= window.elapsedEnd }
            func count(_ status: WeeklyReviewPlanStatus) -> Int {
                ended.filter { $0.status == status }.count
            }
            trainingSummary = WeeklyReviewTrainingSummary(
                savedWorkoutCount: saved.count,
                unlinkedSavedWorkoutCount: saved.filter { $0.linkedPlanID == nil }.count,
                pendingReviewCount: pending.count,
                sourceRemovedCount: saved.filter(\.sourceRemoved).count,
                knownDurationCount: known.count, unknownDurationCount: saved.count - known.count,
                knownDurationSeconds: NSDecimalNumber(decimal: sum).stringValue,
                planCount: plans.count, elapsedPlanCount: ended.count,
                elapsedCancelledPlanCount: count(.cancelled),
                elapsedUnlinkedPlanCount: count(.unlinkedElapsed),
                elapsedLinkedThisWeekCount: count(.linkedThisWeek),
                elapsedLinkedOutsideElapsedCount: count(.linkedOutsideElapsed),
                elapsedLinkedOutsideWindowCount: count(.linkedOutsideWindow),
                elapsedLinkedUnavailableCount: count(.linkedUnavailable),
                upcomingPlanCount: plans.filter { $0.status == .upcoming }.count)
        } else {
            trainingSummary = nil
        }
        let diarySummary: WeeklyReviewDiarySummary?
        if diary != nil {
            let facts = days.compactMap(\.diary)
            diarySummary = WeeklyReviewDiarySummary(
                elapsedDayCount: elapsedDays.count,
                reportedMorningCount: facts.count,
                missingMorningCount: elapsedDays.count - facts.count,
                estimatedWindowCount: facts.filter {
                    $0.estimatedBedtime != nil && $0.estimatedWakeTime != nil
                }.count,
                bedtimeOnlyCount: facts.filter {
                    $0.estimatedBedtime != nil && $0.estimatedWakeTime == nil
                }.count,
                wakeOnlyCount: facts.filter {
                    $0.estimatedBedtime == nil && $0.estimatedWakeTime != nil
                }.count,
                energyOnlyCount: facts.filter {
                    $0.estimatedBedtime == nil && $0.estimatedWakeTime == nil
                }.count,
                energyCounts: (1...5).map { rating in
                    WeeklyReviewEnergyCount(
                        rating: rating, count: facts.filter { $0.energy == rating }.count)
                })
        } else {
            diarySummary = nil
        }
        return WeeklyReviewSnapshot(
            window: window, days: days, training: trainingSummary, diary: diarySummary,
            trainingCapturedAt: training?.capturedAt, diaryAsOf: diary?.asOf?.original,
            diaryAsOfSequence: diary?.asOfSequence)
    }

    private static func workoutFact(_ entry: WorkoutHistoryEntry, linkedPlanID: String?) throws
        -> WeeklyReviewWorkoutFact
    {
        _ = try ReviewWorkoutTime(entry.revision.startedAt)
        let duration: String?
        let origin: WeeklyReviewDurationOrigin
        if entry.sourceRemoved {
            duration = nil; origin = .sourceRemoved
        } else if let exact = entry.evidenceTiming?.durationSeconds {
            let value = try EvidenceDecimal(exact)
            guard value.decimalValue > 0 else {
                throw invalidReview("Recorded active duration must be positive.")
            }
            duration = value.canonical; origin = .sourceActiveSeconds
        } else if let minutes = entry.revision.durationMinutes {
            duration = NSDecimalNumber(decimal: Decimal(minutes) * 60).stringValue
            origin = entry.origin == "manual" ? .manualMinutes : .sourceMinutes
        } else {
            duration = nil; origin = .unknown
        }
        return WeeklyReviewWorkoutFact(
            id: entry.id, revision: entry.revision.version, activity: entry.revision.activity,
            startedAt: entry.revision.startedAt, phase: entry.revision.phase,
            durationSeconds: duration,
            durationOrigin: origin, sourceRemoved: entry.sourceRemoved, linkedPlanID: linkedPlanID,
            origin: entry.origin,
            sourceID: entry.evidenceTiming?.key.sourceID ?? entry.observation?.externalId,
            exercises: entry.revision.exercises, feeling: entry.revision.feeling)
    }
}
