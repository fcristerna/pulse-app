import CryptoKit
import Foundation

private func rollingError(_ code: String, _ message: String) -> TrainingPlannerError {
    TrainingPlannerError(code, message)
}
private func rollingID(_ id: String) throws {
    guard !id.isEmpty, id.utf8.count <= 256,
        id == id.trimmingCharacters(in: .whitespacesAndNewlines),
        !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw rollingError("invalid-context-id", "Use a nonblank bounded source identity.")
    }
}
private func rollingHash<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
}
private func rollingWholeDate(_ instant: EvidenceInstant) throws -> Date {
    try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z").date
}
private func rollingDay(_ date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
}

/// ISO-style Monday week, anchored explicitly rather than by global Date() or Locale.
public struct RollingTrainingWeek: Codable, Equatable, Sendable {
    public let anchor: EvidenceInstant
    public let timeZone: String
    public let firstDay: String
    public let days: [String]
    public let interval: EvidenceWindow

    public init(anchor: EvidenceInstant, timeZone: String) throws {
        guard TimeZone.knownTimeZoneIdentifiers.contains(timeZone) || timeZone == "UTC",
            let zone = TimeZone(identifier: timeZone)
        else {
            throw rollingError("invalid-context-zone", "Choose a named planning timezone.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = zone
        let day = calendar.startOfDay(for: try rollingWholeDate(anchor))
        let distance = (calendar.component(.weekday, from: day) + 5) % 7
        guard let first = calendar.date(byAdding: .day, value: -distance, to: day),
            let end = calendar.date(byAdding: .day, value: 7, to: first)
        else {
            throw rollingError("invalid-context-week", "The local week cannot be represented.")
        }
        let labels = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
            .map { rollingDay($0, calendar: calendar) }
        guard labels.count == 7, Set(labels).count == 7 else {
            throw rollingError(
                "invalid-context-week", "The selected week has unsupported skipped calendar dates.")
        }
        self.anchor = try EvidenceInstant(anchor.canonical)
        self.timeZone = timeZone
        firstDay = labels[0]
        days = labels
        interval = try EvidenceWindow(
            start: EvidenceInstant(date: first).canonical,
            end: EvidenceInstant(date: end).canonical, timeZone: timeZone)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            anchor: object.decode(EvidenceInstant.self, forKey: .anchor),
            timeZone: object.decode(String.self, forKey: .timeZone))
        guard firstDay == (try object.decode(String.self, forKey: .firstDay)),
            days == (try object.decode([String].self, forKey: .days)),
            interval == (try object.decode(EvidenceWindow.self, forKey: .interval))
        else {
            throw rollingError(
                "invalid-context-week", "Encoded week boundaries disagree with the anchor.")
        }
    }
}

/// Explicit current manual confirmation. No recurrence or calendar-derived free time.
public struct ConfirmedTrainingWindow: Codable, Equatable, Sendable {
    public let id: String
    public let revision: Int
    public let start: EvidenceInstant
    public let end: EvidenceInstant
    public let timeZone: String
    public let kinds: [TrainingKind]

    public init(
        id: String, revision: Int, start: String, end: String,
        timeZone: String, kinds: [TrainingKind]
    ) throws {
        try rollingID(id)
        let low = try EvidenceInstant(start), high = try EvidenceInstant(end)
        guard revision > 0, revision < 9_007_199_254_740_991, high > low,
            TimeZone.knownTimeZoneIdentifiers.contains(timeZone) || timeZone == "UTC",
            !kinds.isEmpty, Set(kinds).count == kinds.count
        else {
            throw rollingError(
                "invalid-confirmed-window",
                "Confirm an ordered interval, named zone and distinct training kinds.")
        }
        self.id = id
        self.revision = revision
        self.start = try EvidenceInstant(low.canonical)
        self.end = try EvidenceInstant(high.canonical)
        self.timeZone = timeZone
        self.kinds = TrainingKind.allCases.filter { kinds.contains($0) }
    }

    /// Existing planner resolver rejects ambiguous folds and nonexistent local clocks.
    public static func local(
        id: String, revision: Int, start: String, end: String,
        timeZone: String, kinds: [TrainingKind]
    ) throws -> Self {
        let low = try TrainingPlanner.resolveLocal(start, timeZone: timeZone)
        let high = try TrainingPlanner.resolveLocal(end, timeZone: timeZone)
        return try Self(
            id: id, revision: revision, start: TrainingPlanner.utcTimestamp(low),
            end: TrainingPlanner.utcTimestamp(high), timeZone: timeZone, kinds: kinds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(String.self, forKey: .id), revision: c.decode(Int.self, forKey: .revision),
            start: c.decode(EvidenceInstant.self, forKey: .start).canonical,
            end: c.decode(EvidenceInstant.self, forKey: .end).canonical,
            timeZone: c.decode(String.self, forKey: .timeZone),
            kinds: c.decode([TrainingKind].self, forKey: .kinds))
    }
}

public struct PlanningBusyObservation: Codable, Equatable, Sendable {
    public let id: String
    public let revision: Int
    public let start: EvidenceInstant
    public let end: EvidenceInstant

    public init(id: String, revision: Int, start: String, end: String) throws {
        try rollingID(id)
        let low = try EvidenceInstant(start), high = try EvidenceInstant(end)
        guard revision > 0, revision < 9_007_199_254_740_991, high > low else {
            throw rollingError(
                "invalid-busy-observation",
                "A busy observation needs ordered instants and a positive revision.")
        }
        self.id = id
        self.revision = revision
        self.start = try EvidenceInstant(low.canonical)
        self.end = try EvidenceInstant(high.canonical)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(String.self, forKey: .id), revision: c.decode(Int.self, forKey: .revision),
            start: c.decode(EvidenceInstant.self, forKey: .start).canonical,
            end: c.decode(EvidenceInstant.self, forKey: .end).canonical)
    }
}

public enum PlanningCalendarOutcome: String, Codable, Sendable {
    case notRequested, completed, unavailable, failed
}

/// Retained observations are independent of the newest read outcome. Scope says
/// what was queried, not whether a human is free or which permissions were granted.
public struct PlanningCalendarSnapshot: Codable, Equatable, Sendable {
    public let outcome: PlanningCalendarOutcome
    public let queriedWindow: EvidenceWindow?
    public let observedAt: EvidenceInstant?
    public let validUntil: EvidenceInstant?
    public let observations: [PlanningBusyObservation]

    public init(
        outcome: PlanningCalendarOutcome, queriedWindow: EvidenceWindow? = nil,
        observedAt: EvidenceInstant? = nil, validUntil: EvidenceInstant? = nil,
        observations: [PlanningBusyObservation] = []
    ) throws {
        guard observations.count <= 128 else {
            throw rollingError(
                "context-workload-limit", "At most 128 busy observations are supported.")
        }
        let hasSnapshot = queriedWindow != nil && observedAt != nil
        guard (queriedWindow == nil) == (observedAt == nil),
            outcome != .completed || hasSnapshot,
            outcome != .notRequested || (!hasSnapshot && observations.isEmpty && validUntil == nil),
            observations.isEmpty || hasSnapshot,
            validUntil == nil || (observedAt != nil && validUntil! >= observedAt!),
            observations.allSatisfy({ observation in
                guard let scope = queriedWindow else { return false }
                return observation.start < scope.end && observation.end > scope.start
            })
        else {
            throw rollingError(
                "invalid-calendar-snapshot",
                "Calendar outcome, retained snapshot and query scope disagree.")
        }
        self.outcome = outcome
        self.queriedWindow = try queriedWindow.map {
            try EvidenceWindow(
                start: $0.start.canonical, end: $0.end.canonical, timeZone: $0.timeZone)
        }
        self.observedAt = try observedAt.map { try EvidenceInstant($0.canonical) }
        self.validUntil = try validUntil.map { try EvidenceInstant($0.canonical) }
        self.observations = observations
    }
    public static var notRequested: Self { try! Self(outcome: .notRequested) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            outcome: c.decode(PlanningCalendarOutcome.self, forKey: .outcome),
            queriedWindow: c.decodeIfPresent(EvidenceWindow.self, forKey: .queriedWindow),
            observedAt: c.decodeIfPresent(EvidenceInstant.self, forKey: .observedAt),
            validUntil: c.decodeIfPresent(EvidenceInstant.self, forKey: .validUntil),
            observations: c.decode([PlanningBusyObservation].self, forKey: .observations))
    }
}

public struct PlanningSourceReference: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case manual, calendar, accepted }
    public let kind: Kind
    public let id: String
    public let revision: Int?
}
public struct NormalizedPlanningInterval: Codable, Equatable, Sendable {
    public let id: String
    public let start: EvidenceInstant
    public let end: EvidenceInstant
    public let kinds: [TrainingKind]
    public let sources: [PlanningSourceReference]
}
public enum PlanningCalendarScope: String, Codable, Sendable { case none, partial, coversWeek }
public enum PlanningCalendarFreshness: String, Codable, Sendable {
    case unknown, declaredValid, expired
}

/// Derived output only: persist the confirmed/source DTOs and rebuild this context.
public struct RollingPlanningContext: Encodable, Equatable, Sendable {
    public let week: RollingTrainingWeek
    public let asOf: EvidenceInstant
    public let availability: [NormalizedPlanningInterval]
    public let busy: [NormalizedPlanningInterval]
    public let calendar: PlanningCalendarSnapshot
    public let calendarScope: PlanningCalendarScope
    public let calendarFreshness: PlanningCalendarFreshness
    public let accepted: [PlannerCommitment]
    public let excludedConfirmationIDs: [String]
    public let fingerprint: String

    private struct Piece {
        let start: EvidenceInstant
        let end: EvidenceInstant
        let kinds: [TrainingKind]
        let sources: [PlanningSourceReference]
    }
    private struct DigestInput: Encodable {
        let version = 1
        let week: RollingTrainingWeek
        let asOf: EvidenceInstant
        let confirmations: [ConfirmedTrainingWindow]
        let calendar: PlanningCalendarSnapshot
        let accepted: [PlannerCommitment]
    }
    private static func sourceOrder(_ lhs: PlanningSourceReference, _ rhs: PlanningSourceReference)
        -> Bool
    {
        if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
        return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8)
    }
    private static func normalized(_ pieces: [Piece], prefix: String) throws
        -> [NormalizedPlanningInterval]
    {
        let boundaries = pieces.flatMap { [$0.start, $0.end] }.sorted()
        let unique = boundaries.reduce(into: [EvidenceInstant]()) { values, value in
            if values.last != value { values.append(value) }
        }
        var result: [NormalizedPlanningInterval] = []
        for index in unique.indices.dropLast() {
            let low = unique[index], high = unique[index + 1]
            let covering = pieces.filter { $0.start <= low && $0.end >= high }
            if covering.isEmpty { continue }
            let kinds = TrainingKind.allCases.filter { kind in
                covering.contains { $0.kinds.contains(kind) }
            }
            var refs: [String: PlanningSourceReference] = [:]
            for source in covering.flatMap(\.sources) {
                refs[source.kind.rawValue + ":" + Data(source.id.utf8).base64EncodedString()] =
                    source
            }
            let sources = refs.values.sorted(by: sourceOrder)
            struct Identity: Encodable {
                let start: String
                let end: String
                let kinds: [TrainingKind]
                let sources: [PlanningSourceReference]
            }
            let identity = Identity(
                start: low.canonical, end: high.canonical, kinds: kinds, sources: sources)
            result.append(
                NormalizedPlanningInterval(
                    id: prefix + (try rollingHash(identity)), start: low, end: high,
                    kinds: kinds, sources: sources))
        }
        guard result.count <= 512 else {
            throw rollingError(
                "context-workload-limit", "The normalized context exceeds 512 intervals.")
        }
        return result
    }

    public static func build(
        week: RollingTrainingWeek, asOf originalClock: EvidenceInstant,
        confirmed: [ConfirmedTrainingWindow], calendar: PlanningCalendarSnapshot = .notRequested,
        accepted: [PlannerCommitment] = []
    ) throws -> Self {
        let asOf = try EvidenceInstant(originalClock.canonical)
        guard confirmed.count <= 18, accepted.count <= 128 else {
            throw rollingError(
                "context-workload-limit",
                "Use at most 18 confirmed windows and 128 accepted commitments.")
        }
        guard calendar.observedAt == nil || calendar.observedAt! <= asOf else {
            throw rollingError(
                "future-calendar-snapshot", "This context predates its calendar observations.")
        }
        var confirmations: [Data: ConfirmedTrainingWindow] = [:]
        for confirmation in confirmed {
            let key = Data(confirmation.id.utf8)
            if let old = confirmations[key], old != confirmation {
                throw rollingError(
                    "conflicting-confirmation",
                    "Supply one current revision for each confirmed window.")
            }
            confirmations[key] = confirmation
        }
        let sortedConfirmed = confirmations.values.sorted {
            $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        var observations: [Data: PlanningBusyObservation] = [:]
        for observation in calendar.observations {
            let key = Data(observation.id.utf8)
            if let old = observations[key], old != observation {
                throw rollingError(
                    "conflicting-busy-observation",
                    "Supply one current busy revision for each source identity.")
            }
            observations[key] = observation
        }
        let sortedBusy = observations.values.sorted {
            $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        let normalizedCalendar = try PlanningCalendarSnapshot(
            outcome: calendar.outcome,
            queriedWindow: calendar.queriedWindow, observedAt: calendar.observedAt,
            validUntil: calendar.validUntil, observations: sortedBusy)
        let low = max(week.interval.start, asOf), high = week.interval.end
        func clipped(
            _ start: EvidenceInstant, _ end: EvidenceInstant,
            kinds: [TrainingKind], sources: [PlanningSourceReference]
        ) -> Piece? {
            let start = max(start, low), end = min(end, high)
            return start < end ? Piece(start: start, end: end, kinds: kinds, sources: sources) : nil
        }
        var manual: [Piece] = [], excluded: [String] = []
        for confirmation in sortedConfirmed {
            let source = PlanningSourceReference(
                kind: .manual, id: confirmation.id, revision: confirmation.revision)
            if let piece = clipped(
                confirmation.start, confirmation.end, kinds: confirmation.kinds, sources: [source])
            {
                manual.append(piece)
            } else {
                excluded.append(confirmation.id)
            }
        }
        var blocking: [Piece] = []
        for observation in sortedBusy {
            let source = PlanningSourceReference(
                kind: .calendar, id: observation.id, revision: observation.revision)
            if let piece = clipped(observation.start, observation.end, kinds: [], sources: [source])
            {
                blocking.append(piece)
            }
        }
        var acceptedByID: [Data: PlannerCommitment] = [:]
        for item in accepted {
            try rollingID(item.id)
            guard let rawStart = item.startUTC, let rawEnd = item.endUTC else {
                throw rollingError(
                    "accepted-instants-required",
                    "Accepted commitments must preserve both explicit instants.")
            }
            let start = try EvidenceInstant(rawStart), end = try EvidenceInstant(rawEnd)
            guard end > start else {
                throw rollingError(
                    "invalid-accepted-interval", "An accepted end must follow its start.")
            }
            let normalized = PlannerCommitment(
                id: item.id,
                start: try TrainingPlanner.localTimestamp(
                    rollingWholeDate(start), timeZone: week.timeZone),
                end: try TrainingPlanner.localTimestamp(
                    rollingWholeDate(end), timeZone: week.timeZone),
                startUTC: start.canonical, endUTC: end.canonical)
            let key = Data(item.id.utf8)
            if let old = acceptedByID[key], old != normalized {
                throw rollingError(
                    "conflicting-accepted-commitment",
                    "An accepted identity has conflicting instants.")
            }
            acceptedByID[key] = normalized
            let source = PlanningSourceReference(kind: .accepted, id: item.id, revision: nil)
            if let piece = clipped(start, end, kinds: [], sources: [source]) {
                blocking.append(piece)
            }
        }
        let acceptedItems = acceptedByID.values.sorted {
            $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        let normalizedManual = try normalized(manual, prefix: "manual.")
        let normalizedBusy = try normalized(blocking, prefix: "busy.")
        var free: [Piece] = []
        for window in normalizedManual {
            var cursor = window.start
            for block in normalizedBusy where block.end > cursor && block.start < window.end {
                if block.start > cursor {
                    free.append(
                        Piece(
                            start: cursor, end: min(block.start, window.end), kinds: window.kinds,
                            sources: window.sources))
                }
                cursor = max(cursor, block.end)
                if cursor >= window.end { break }
            }
            if cursor < window.end {
                free.append(
                    Piece(
                        start: cursor, end: window.end, kinds: window.kinds, sources: window.sources
                    ))
            }
        }
        let availability = try normalized(free, prefix: "rolling.window.")
        let scope: PlanningCalendarScope
        if let queried = calendar.queriedWindow {
            if queried.end <= week.interval.start || queried.start >= week.interval.end {
                scope = .none
            } else {
                scope =
                    queried.start <= week.interval.start && queried.end >= week.interval.end
                    ? .coversWeek : .partial
            }
        } else {
            scope = .none
        }
        let freshness: PlanningCalendarFreshness
        if let until = calendar.validUntil {
            freshness = asOf <= until ? .declaredValid : .expired
        } else {
            freshness = .unknown
        }
        let input = DigestInput(
            week: week, asOf: asOf, confirmations: sortedConfirmed,
            calendar: normalizedCalendar, accepted: acceptedItems)
        return Self(
            week: week, asOf: asOf, availability: availability, busy: normalizedBusy,
            calendar: normalizedCalendar, calendarScope: scope, calendarFreshness: freshness,
            accepted: acceptedItems, excludedConfirmationIDs: excluded,
            fingerprint: try rollingHash(input))
    }

    /// Adapter for the unchanged training planner. Exact overnight intervals remain in the
    /// context, but this bridge refuses a representation that would discard them.
    public func makePlannerInput(
        requests: [PlannerRequest], prior: [String: String] = [:],
        strengthNext: StrengthSequence = .push,
        strengthNotBefore: EvidenceInstant? = nil,
        latestStrengthStart: String = "16:00"
    ) throws -> TrainingPlannerInput {
        guard requests.count <= 12,
            TrainingKind.allCases.allSatisfy({ kind in
                requests.filter { $0.kind == kind }.count <= 4
            }), availability.count <= TrainingPlanner.maximumWindows
        else {
            throw rollingError(
                "context-workload-limit", "Use up to four requests per kind and 128 legacy windows."
            )
        }
        try requests.forEach { try rollingID($0.id) }
        guard Set(requests.map { Data($0.id.utf8) }).count == requests.count,
            Set(requests.map(\.id)).count == requests.count,
            requests.allSatisfy({ (1...10_080).contains($0.minutes) }),
            Set(prior.keys).isSubset(of: Set(requests.map(\.id))),
            Set(accepted.map(\.id)).count == accepted.count
        else {
            throw rollingError(
                "invalid-legacy-request",
                "Request identities, durations or prior references do not fit the legacy contract.")
        }
        var windows: [PlannerAvailabilityWindow] = []
        var windowMapping: [String: [TrainingKind: String]] = [:]
        let zone = TimeZone(identifier: week.timeZone)!
        for interval in availability {
            for kind in interval.kinds where requests.contains(where: { $0.kind == kind }) {
                let low =
                    kind == .strength
                    ? max(interval.start, strengthNotBefore ?? interval.start) : interval.start
                if low >= interval.end { continue }
                let lowWhole = try rollingWholeDate(low),
                    highWhole = try rollingWholeDate(interval.end)
                let lowText = try TrainingPlanner.localTimestamp(lowWhole, timeZone: week.timeZone)
                let highText = try TrainingPlanner.localTimestamp(
                    highWhole, timeZone: week.timeZone)
                guard lowText.prefix(10) == highText.prefix(10) else {
                    throw rollingError(
                        "legacy-cross-midnight",
                        "This exact availability crosses midnight; the existing same-day planner cannot represent it."
                    )
                }
                guard zone.secondsFromGMT(for: lowWhole) == zone.secondsFromGMT(for: highWhole)
                else {
                    throw rollingError(
                        "legacy-offset-transition",
                        "This interval crosses an offset transition; keep its exact instants until the planner supports them."
                    )
                }
                // Inward minute quantization removes no option supported by the
                // solver's quarter-hour starts and whole-minute session durations.
                var start = try TrainingPlanner.resolveLocal(lowText, timeZone: week.timeZone)
                let end = try TrainingPlanner.resolveLocal(highText, timeZone: week.timeZone)
                if try EvidenceInstant(date: start) < low { start = start.addingTimeInterval(60) }
                if start >= end { continue }
                let id = interval.id + "." + kind.rawValue
                windowMapping[interval.id, default: [:]][kind] = id
                windows.append(
                    PlannerAvailabilityWindow(
                        id: id, day: String(lowText.prefix(10)),
                        start: String(
                            try TrainingPlanner.localTimestamp(start, timeZone: week.timeZone)
                                .suffix(5)),
                        end: String(highText.suffix(5)), kinds: [kind]))
            }
        }
        guard windows.count <= TrainingPlanner.maximumWindows else {
            throw rollingError(
                "context-workload-limit",
                "Kind-specific legacy windows exceed the 128-window bound.")
        }
        let mappedRequests = try requests.map { request -> PlannerRequest in
            var required: String?
            if let original = request.requiredWindowID {
                guard let id = windowMapping[original]?[request.kind] else {
                    throw rollingError(
                        "unknown-required-window",
                        "Select an exact compatible normalized interval from the current context.")
                }
                required = id
            }
            return PlannerRequest(
                id: request.id, kind: request.kind, minutes: request.minutes,
                requiredStart: request.requiredStart, requiredWindowID: required)
        }
        var fixed = accepted
        for block in busy where block.sources.contains(where: { $0.kind == .calendar }) {
            fixed.append(
                PlannerCommitment(
                    id: "rolling.calendar." + block.id,
                    start: try TrainingPlanner.localTimestamp(
                        rollingWholeDate(block.start), timeZone: week.timeZone),
                    end: try TrainingPlanner.localTimestamp(
                        rollingWholeDate(block.end), timeZone: week.timeZone),
                    startUTC: block.start.canonical, endUTC: block.end.canonical))
        }
        guard Set(fixed.map(\.id)).count == fixed.count else {
            throw rollingError(
                "conflicting-legacy-fixed-id",
                "A source commitment conflicts with a generated legacy identity.")
        }
        return TrainingPlannerInput(
            timeZone: week.timeZone, asOf: asOf.canonical, weekStart: week.firstDay,
            agendaState: .fresh, windows: windows, fixed: fixed, requests: mappedRequests,
            prior: prior, strengthNext: strengthNext, latestStrengthStart: latestStrengthStart)
    }
}
