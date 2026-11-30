import Foundation

/// Read-only app context. It has no accepted-plan or calendar mutation route.
struct DurableAvailabilityContext: Sendable {
    let reference: EvidenceInstant
    let timeZone: String
    let accepted: [PlannerCommitment]
    let calendar: PlanningCalendarSnapshot
    let savedPlannerWeekStart: String?

    init(
        reference: EvidenceInstant, timeZone: String, accepted: [PlannerCommitment],
        calendar: PlanningCalendarSnapshot = .notRequested, savedPlannerWeekStart: String? = nil
    ) throws {
        let week = try RollingTrainingWeek(anchor: reference, timeZone: timeZone)
        _ = try RollingPlanningContext.build(
            week: week, asOf: reference, confirmed: [], calendar: calendar, accepted: accepted)
        self.reference = reference; self.timeZone = timeZone; self.accepted = accepted
        self.calendar = calendar; self.savedPlannerWeekStart = savedPlannerWeekStart
    }
    func week(offset: Int) throws -> RollingTrainingWeek {
        guard (-1...1).contains(offset) else {
            throw WorkoutError(
                "availability-browse-range", "Browse the previous, current or next reference week.")
        }
        let original = try RollingTrainingWeek(anchor: reference, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: timeZone)!
        guard
            let shifted = calendar.date(
                byAdding: .day, value: 7 * offset,
                to: DurableAvailabilityFormat.wholeDate(original.interval.start))
        else {
            throw WorkoutError("availability-browse-range", "This week cannot be displayed.")
        }
        return try RollingTrainingWeek(anchor: EvidenceInstant(date: shifted), timeZone: timeZone)
    }
    var referenceDay: String { DurableAvailabilityFormat.localDay(reference, zone: timeZone) }
    func minimumPreviewClock(for source: ManualAvailabilityWeek) -> EvidenceInstant {
        max(reference, source.asOf ?? reference)
    }
    func commitments(in week: RollingTrainingWeek) -> [PlannerCommitment] {
        accepted.filter {
            let start = try! EvidenceInstant($0.startUTC!), end = try! EvidenceInstant($0.endUTC!)
            return start < week.interval.end && end > week.interval.start
        }.sorted {
            let a = try! EvidenceInstant($0.startUTC!), b = try! EvidenceInstant($1.startUTC!)
            if a != b { return a < b }
            return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
    }
}

/// Full raw source replacement. No normalized context ID is used to prepare writes.
struct DurableAvailabilityChange: Sendable {
    let kind: ManualAvailabilityAction
    let day: String
    let expectedRevision: Int?
    let report: ManualAvailabilityDay?

    static func replacingReport(_ report: ManualAvailabilityDay, state: ManualAvailabilityDayState)
        throws -> Self
    {
        guard state.day == report.day, state.timeZone.utf8.elementsEqual(report.timeZone.utf8)
        else {
            throw WorkoutError("invalid-availability", "Keep the original date and named timezone.")
        }
        if state.isConfirmed {
            guard let revision = state.latestRevision?.revision else {
                throw WorkoutError("invalid-availability", "Reload the current source revision.")
            }
            return Self(kind: .correct, day: report.day, expectedRevision: revision, report: report)
        }
        return Self(
            kind: .confirm, day: report.day, expectedRevision: state.latestRevision?.revision,
            report: report)
    }
    static func noTime(_ state: ManualAvailabilityDayState) throws -> Self {
        try replacingReport(
            ManualAvailabilityDay(day: state.day, timeZone: state.timeZone, windows: []),
            state: state)
    }
    static func remove(_ state: ManualAvailabilityDayState) throws -> Self {
        guard state.isConfirmed, let revision = state.latestRevision?.revision else {
            throw WorkoutError(
                "invalid-availability", "Only a currently confirmed report can be removed.")
        }
        return Self(kind: .remove, day: state.day, expectedRevision: revision, report: nil)
    }
}

struct DurableAvailabilityWindowEdit: Identifiable, Sendable {
    let id = UUID()
    let state: ManualAvailabilityDayState
    let original: ManualAvailabilityWindow?
    let rawWindowID: String

    init(state: ManualAvailabilityDayState, original: ManualAvailabilityWindow? = nil) {
        self.state = state; self.original = original;
        rawWindowID = original?.id ?? UUID().uuidString
    }
    var initialStart: String {
        original.map { DurableAvailabilityFormat.inputTime($0.start, zone: state.timeZone) } ?? ""
    }
    var initialEnd: String {
        original.map { DurableAvailabilityFormat.inputTime($0.end, zone: state.timeZone) } ?? ""
    }
    var initiallyEndsAtMidnight: Bool {
        guard let original, let end = try? EvidenceInstant(original.end),
            let scope = try? ManualAvailabilityCalendar.bounds(state.day, zone: state.timeZone)
        else { return false }
        return end == scope.end
    }
    func change(
        start: String, end: String, nextMidnight: Bool, kinds: [TrainingKind], confirmed: Bool
    ) throws -> DurableAvailabilityChange {
        guard confirmed else {
            throw WorkoutError(
                "invalid-availability", "Confirm that you can use this window before saving it.")
        }
        let low: String
        if let original, start == initialStart {
            low = original.start
        } else {
            low = try TrainingPlanner.utcTimestamp(
                TrainingPlanner.resolveLocal(state.day + "T" + start, timeZone: state.timeZone))
        }
        let high: String
        if nextMidnight {
            let boundary = try ManualAvailabilityCalendar.bounds(state.day, zone: state.timeZone)
                .end
            if let original, try EvidenceInstant(original.end) == boundary {
                high = original.end
            } else {
                high = boundary.canonical
            }
        } else if let original, !initiallyEndsAtMidnight, end == initialEnd {
            high = original.end
        } else {
            high = try TrainingPlanner.utcTimestamp(
                TrainingPlanner.resolveLocal(state.day + "T" + end, timeZone: state.timeZone))
        }
        let replacement = try ManualAvailabilityWindow(
            id: rawWindowID, start: low, end: high, kinds: kinds)
        var windows = state.report?.windows ?? []
        if let original {
            guard
                let index = windows.firstIndex(where: { $0.id.utf8.elementsEqual(original.id.utf8) }
                )
            else {
                throw WorkoutError(
                    "invalid-availability", "Reopen the current saved window before editing it.")
            }
            windows[index] = replacement
        } else {
            windows.append(replacement)
        }
        return try .replacingReport(
            ManualAvailabilityDay(day: state.day, timeZone: state.timeZone, windows: windows),
            state: state)
    }
}

enum DurableAvailabilityFormat {
    static func wholeDate(_ value: EvidenceInstant) -> Date {
        try! EvidenceInstant(String(value.canonical.prefix(19)) + "Z").date
    }
    static func localDay(_ value: EvidenceInstant, zone: String) -> String {
        formatter("yyyy-MM-dd", zone).string(from: wholeDate(value))
    }
    static func inputTime(_ raw: String, zone: String) -> String {
        guard let value = try? EvidenceInstant(raw) else { return "" }
        return formatter("HH:mm", zone).string(from: wholeDate(value))
    }
    static func sourceTime(_ raw: String, zone: String) -> String {
        guard let value = try? EvidenceInstant(raw) else { return raw }
        let whole = wholeDate(value)
        let fraction = String(
            value.canonical.split(separator: ".")[1].dropLast().reversed().drop(while: { $0 == "0" }
            ).reversed())
        if fraction.isEmpty && formatter("ss", zone).string(from: whole) == "00" {
            return formatter("HH:mm", zone).string(from: whole)
        }
        return formatter("HH:mm:ss", zone).string(from: whole)
            + (fraction.isEmpty ? "" : "." + fraction)
    }
    static func dateLabel(_ day: String, zone: String) -> String {
        guard let date = try? TrainingPlanner.resolveLocal(day + "T12:00", timeZone: zone) else {
            return day
        }
        return formatter("EEEE, MMM d", zone).string(from: date)
    }
    static func instant(_ raw: String, zone: String) -> String {
        guard let value = try? EvidenceInstant(raw) else { return raw }
        return formatter("MMM d, yyyy · HH:mm", zone).string(from: wholeDate(value))
    }
    static func weekLabel(_ week: RollingTrainingWeek) -> String {
        guard let last = week.days.last,
            let a = try? TrainingPlanner.resolveLocal(
                week.firstDay + "T12:00", timeZone: week.timeZone),
            let b = try? TrainingPlanner.resolveLocal(last + "T12:00", timeZone: week.timeZone)
        else { return week.firstDay }
        let month = formatter("MMM", week.timeZone), year = formatter("yyyy", week.timeZone),
            day = formatter("d", week.timeZone)
        if year.string(from: a) != year.string(from: b) {
            return formatter("MMM d, yyyy", week.timeZone).string(from: a) + " – "
                + formatter("MMM d, yyyy", week.timeZone).string(from: b)
        }
        if month.string(from: a) == month.string(from: b) {
            return month.string(from: a) + " " + day.string(from: a) + "–" + day.string(from: b)
                + ", " + year.string(from: b)
        }
        return formatter("MMM d", week.timeZone).string(from: a) + " – "
            + formatter("MMM d, yyyy", week.timeZone).string(from: b)
    }
    static func windowKey(day: String, id: String) -> String {
        day + "-" + Data(id.utf8).base64EncodedString()
    }
    static func kind(_ value: TrainingKind) -> String {
        switch value {
        case .strength: "Strength";
        case .hybrid: "Hybrid class";
        case .walk: "Walk / cardio"
        }
    }
    private static func formatter(_ format: String, _ zone: String) -> DateFormatter {
        let value = DateFormatter(); value.locale = Locale(identifier: "en_US_POSIX");
        value.timeZone = TimeZone(identifier: zone)
        value.dateFormat = format; value.isLenient = false; return value
    }
}
