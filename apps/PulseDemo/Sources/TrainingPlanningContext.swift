import Foundation

struct TrainingPlanState {
    let weekStart: String
    let asOfDay: String
    let timeZone: String
    let availability: [PlannerAvailabilityWindow]
    let requests: [PlannerRequest]
    let nextStrength: StrengthSequence
}

struct TrainingPlanSuggestion: Identifiable, Sendable {
    let placement: PlannerPlacement
    let title: String
    let explanation: [String]
    let minutes: Int

    var id: String { placement.requestID }
    var kind: TrainingKind { placement.kind }
    var focus: StrengthSequence? { placement.strengthLabel }
    var day: String { String(placement.localStart.prefix(10)) }
    var start: String { String(placement.localStart.suffix(5)) }
    var end: String { String(placement.localEnd.suffix(5)) }
}

struct TrainingPlanProposal: Sendable {
    let suggestions: [TrainingPlanSuggestion]
    let notes: [String]
    let prior: [String: String]
}

struct TrainingPlanningPreferences: Codable, Sendable {
    var windows: [PlannerAvailabilityWindow]
    var strength: Int
    var hybrid: Int
    var walk: Int

    static let example = Self(
        windows: [
            PlannerAvailabilityWindow(
                id: "sample-hybrid-tue", day: "2035-02-20", start: "17:00", end: "18:00",
                kinds: [.hybrid]),
            PlannerAvailabilityWindow(
                id: "sample-strength-thu", day: "2035-02-22", start: "12:00", end: "14:00",
                kinds: [.strength]),
            PlannerAvailabilityWindow(
                id: "sample-hybrid-fri", day: "2035-02-23", start: "17:00", end: "18:00",
                kinds: [.hybrid]),
            PlannerAvailabilityWindow(
                id: "sample-walk-sat", day: "2035-02-24", start: "09:00", end: "10:00",
                kinds: [.walk]),
        ], strength: 2, hybrid: 2, walk: 0)

    var counts: [(kind: TrainingKind, count: Int)] {
        [(.strength, strength), (.hybrid, hybrid), (.walk, walk)]
    }

    func validate() throws {
        guard counts.allSatisfy({ (0...4).contains($0.count) }), windows.count <= 18,
            Set(windows.map(\.id)).count == windows.count
        else {
            throw WorkoutError(
                "invalid-plan-preferences",
                "Choose up to four sessions per activity and eighteen distinct windows.")
        }
        try windows.forEach(SyntheticTrainingWeek.validate)
    }
}

extension TrainingKind {
    var workoutActivity: WorkoutActivity {
        switch self {
        case .strength: .strength
        case .hybrid: .hybrid
        case .walk: .walk
        }
    }

    var sampleMinutes: Int {
        switch self {
        case .strength: 90
        case .hybrid: 60
        case .walk: 30
        }
    }

    var planTitle: String {
        switch self {
        case .strength: "Strength training"
        case .hybrid: "Hybrid training"
        case .walk: "Walk"
        }
    }
}

enum SyntheticTrainingWeek {
    static let timeZone = "America/Mazatlan"
    static let firstDay = "2035-02-19"
    static let lastDay = "2035-02-25"
    static let initialClock = try! EvidenceInstant("2035-02-19T08:00:00-07:00").date
    static let interval = try! EvidenceWindow(
        start: "2035-02-19T00:00:00-07:00",
        end: "2035-02-26T00:00:00-07:00", timeZone: timeZone)
    static let exampleCommitments = [
        PlannerCommitment(id: "sample-class", start: "2035-02-20T11:00", end: "2035-02-20T12:00"),
        PlannerCommitment(
            id: "sample-work-block", start: "2035-02-22T09:00", end: "2035-02-22T11:00"),
    ]

    static func validate(_ window: PlannerAvailabilityWindow) throws {
        guard (firstDay...lastDay).contains(window.day), !window.kinds.isEmpty,
            Set(window.kinds).count == window.kinds.count,
            try TrainingPlanner.resolveLocal(window.day + "T" + window.end, timeZone: timeZone)
                > TrainingPlanner.resolveLocal(window.day + "T" + window.start, timeZone: timeZone)
        else {
            throw WorkoutError(
                "invalid-availability",
                "Choose an activity and an end time after the start in this sample week.")
        }
    }

    static func localTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: timeZone)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.string(from: date)
    }

    static func clock(for items: [TrainingPlanItem]) -> Date {
        items.reduce(initialClock) { current, item in
            guard let workout = item.workout,
                let instant = try? EvidenceInstant(workout.revision.startedAt)
            else { return current }
            if !workout.sourceRemoved, let timing = workout.evidenceTiming,
                let sourceEnd = try? EvidenceInstant(timing.sourceEndedAt)
            {
                return max(current, sourceEnd.date)
            }
            let seconds = Double(workout.revision.durationMinutes ?? 0) * 60
            return max(current, instant.date.addingTimeInterval(seconds))
        }
    }

    static func inputState(
        _ settings: TrainingPlanningPreferences, items: [TrainingPlanItem],
        nextStrength: StrengthSequence
    ) -> TrainingPlanState {
        let wants = settings.counts.flatMap { entry in
            (0..<entry.count).map { index in
                PlannerRequest(
                    id: "\(entry.kind.rawValue)-\(index + 1)", kind: entry.kind,
                    minutes: entry.kind.sampleMinutes)
            }
        }
        return TrainingPlanState(
            weekStart: firstDay, asOfDay: String(localTimestamp(clock(for: items)).prefix(10)),
            timeZone: timeZone, availability: settings.windows, requests: wants,
            nextStrength: nextStrength)
    }

    static func propose(
        settings: TrainingPlanningPreferences, items: [TrainingPlanItem],
        nextStrength: StrengthSequence, prior: [String: String]
    ) throws -> TrainingPlanProposal {
        let active = items.filter { !$0.isCancelled }
        var taken = Set(items.map(\.session.id))
        let requests = settings.counts.flatMap { kind, count -> [PlannerRequest] in
            let reservedCount = active.filter { $0.session.activity == kind.workoutActivity }.count
            return (0..<max(0, count - reservedCount)).map { _ in
                var ordinal = 1
                var identifier: String
                repeat {
                    identifier = "pulse-demo.plan.\(firstDay).\(kind.rawValue).\(ordinal)"
                    ordinal += 1
                } while taken.contains(identifier)
                taken.insert(identifier)
                return PlannerRequest(id: identifier, kind: kind, minutes: kind.sampleMinutes)
            }
        }
        let reserved = orderedStrength(in: active)
        let lastReserved = reserved.last
        let focus =
            lastReserved?.session.strengthFocus.flatMap(StrengthSequence.init(rawValue:))?.next
            ?? nextStrength
        let windows = try strengthWindows(settings.windows, after: lastReserved?.session.end)
        let input = TrainingPlannerInput(
            timeZone: timeZone, asOf: TrainingPlanner.utcTimestamp(clock(for: items)),
            weekStart: firstDay, agendaState: .fresh, windows: windows,
            fixed: try commitments(active),
            requests: requests,
            prior: prior.filter { entry in requests.contains { $0.id == entry.key } },
            strengthNext: focus)
        let result = try TrainingPlanner.solve(input, method: .adaptive)
        let minutesByID = Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0.minutes) })
        let placements = result.placements.map { placement in
            let explanation = (result.explanations[placement.requestID] ?? []).compactMap(
                explanationText)
            let title =
                placement.strengthLabel.map { $0.rawValue.capitalized + " strength" }
                ?? placement.kind.planTitle
            return TrainingPlanSuggestion(
                placement: placement, title: title,
                explanation: explanation.isEmpty ? ["Fits a compatible time window."] : explanation,
                minutes: minutesByID[placement.requestID] ?? placement.kind.sampleMinutes)
        }
        var notes: [String] = []
        if settings.counts.allSatisfy({ $0.count == 0 }) {
            notes.append("Add a session request when you’re ready to plan.")
        } else if requests.isEmpty {
            notes.append("This week’s requested sessions are already planned or logged.")
        } else if placements.count != requests.count {
            let missing = requests.count - placements.count
            notes.append(
                missing == 1
                    ? "1 session is waiting for a suitable time."
                    : "\(missing) sessions are waiting for suitable times.")
        }
        if result.adoptedSearch {
            notes.append("Comparing the week’s options made room for another session.")
        }
        if result.searchLimited {
            notes.append("The search reached its limit. These are the options it could verify.")
        }
        return TrainingPlanProposal(
            suggestions: placements, notes: notes, prior: result.assignments)
    }

    static func move(
        _ item: TrainingPlanItem, day: String, start: String, end: String,
        windows: [PlannerAvailabilityWindow], items: [TrainingPlanItem]
    ) throws -> PlannerPlacement {
        guard let kind = TrainingKind(rawValue: item.session.activity.rawValue) else {
            throw WorkoutError("invalid-plan", "Choose a supported training activity.")
        }
        let newStart = try TrainingPlanner.resolveLocal(day + "T" + start, timeZone: timeZone)
        let newEnd = try TrainingPlanner.resolveLocal(day + "T" + end, timeZone: timeZone)
        let originalDuration = try EvidenceInstant(item.session.end).date.timeIntervalSince(
            EvidenceInstant(item.session.start).date)
        let newDuration = newEnd.timeIntervalSince(newStart)
        guard (firstDay...lastDay).contains(day), newDuration > 0, newDuration == originalDuration,
            newDuration.truncatingRemainder(dividingBy: 60) == 0
        else {
            throw WorkoutError(
                "invalid-plan-time",
                "Keep the planned duration and choose an available time this week.")
        }
        if kind == .strength {
            try validateStrengthMove(item, date: newStart, items: items)
        }
        let request = PlannerRequest(
            id: item.session.id, kind: kind, minutes: Int(newDuration / 60),
            requiredStart: day + "T" + start)
        let input = TrainingPlannerInput(
            timeZone: timeZone, asOf: TrainingPlanner.utcTimestamp(clock(for: items)),
            weekStart: firstDay, agendaState: .fresh, windows: windows,
            fixed: try commitments(items.filter { $0.session.id != item.session.id }),
            requests: [request],
            prior: [:],
            strengthNext: item.session.strengthFocus.flatMap(StrengthSequence.init(rawValue:))
                ?? .push)
        let proposal = try TrainingPlanner.solve(input, method: .greedy)
        guard let placement = proposal.placements.first else {
            throw WorkoutError(
                "plan-conflict", "Choose a compatible free window for the full session.")
        }
        return placement
    }

    static func orderedStrength(in items: [TrainingPlanItem]) -> [TrainingPlanItem] {
        items.filter { !$0.isCancelled && !$0.isCompleted && $0.session.activity == .strength }
            .sorted { $0.session.start < $1.session.start }
    }

    private static func validateStrengthMove(
        _ item: TrainingPlanItem, date: Date, items: [TrainingPlanItem]
    ) throws {
        let order = orderedStrength(in: items)
        guard let index = order.firstIndex(where: { $0.session.id == item.session.id }) else {
            return
        }
        if index > 0, date < (try EvidenceInstant(order[index - 1].session.end).date) {
            throw WorkoutError(
                "plan-sequence", "Keep this workout after the earlier accepted strength session.")
        }
        if index + 1 < order.count,
            date >= (try EvidenceInstant(order[index + 1].session.start).date)
        {
            throw WorkoutError(
                "plan-sequence", "Keep this workout before the next accepted strength session.")
        }
    }

    private static func strengthWindows(
        _ windows: [PlannerAvailabilityWindow], after cutoff: String?
    ) throws -> [PlannerAvailabilityWindow] {
        guard let cutoff else { return windows }
        let boundary = try EvidenceInstant(cutoff).date
        let local = localTimestamp(boundary)
        let day = String(local.prefix(10))
        let time = String(local.suffix(5))
        return windows.flatMap { window -> [PlannerAvailabilityWindow] in
            guard window.kinds.contains(.strength), window.day <= day else { return [window] }
            if window.day == day && window.start >= time { return [window] }
            let others = window.kinds.filter { $0 != .strength }
            var result: [PlannerAvailabilityWindow] = []
            if !others.isEmpty {
                result.append(
                    PlannerAvailabilityWindow(
                        id: window.id, day: window.day, start: window.start,
                        end: window.end, kinds: others))
            }
            if window.day == day && window.end > time {
                result.append(
                    PlannerAvailabilityWindow(
                        id: window.id + "-strength-order", day: window.day,
                        start: time, end: window.end, kinds: [.strength]))
            }
            return result
        }
    }

    private static func commitments(_ items: [TrainingPlanItem]) throws -> [PlannerCommitment] {
        return exampleCommitments + (try acceptedCommitments(items))
    }

    static func acceptedCommitments(_ items: [TrainingPlanItem]) throws -> [PlannerCommitment] {
        try items.filter { !$0.isCancelled && !$0.isCompleted }.map { item in
            let start = try EvidenceInstant(item.session.start).date
            let end = try EvidenceInstant(item.session.end).date
            return PlannerCommitment(
                id: item.session.id, start: localTimestamp(start), end: localTimestamp(end),
                startUTC: item.session.start, endUTC: item.session.end)
        }
    }

    private static func explanationText(_ code: String) -> String? {
        switch code {
        case "prior_kept": "Keeps your previous draft time."
        case "explicit_start": "Uses the time you selected."
        case "late_preference_override": "Fits after your usual strength start time."
        case "new_placement": "Fits a compatible free window."
        default: nil
        }
    }
}
