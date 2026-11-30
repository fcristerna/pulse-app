import Foundation

public enum SampleEvidenceRequest: Sendable {
    case page(EvidencePage)
    case unavailable(EvidenceFeed)
    case failed(EvidenceFeed, message: String)
}

public enum SampleEvidenceScenario: String, CaseIterable, Sendable {
    case initial, replay, lateAndReplacement, deleteLatest, empty, unavailable, partial, staleClock

    public var title: String {
        switch self {
        case .initial: "Initial read"
        case .replay: "Replay initial pages"
        case .lateAndReplacement: "Late sample and source updates"
        case .deleteLatest: "Remove latest estimate"
        case .empty: "Completed empty read"
        case .unavailable: "Sources unavailable"
        case .partial: "Partial refresh"
        case .staleClock: "Advance sample clock 25 hours"
        }
    }
    public var now: Date {
        let stamp: String
        switch self {
        case .initial: stamp = "2035-02-22T18:00:00Z"
        case .replay: stamp = "2035-02-22T18:02:00Z"
        case .lateAndReplacement: stamp = "2035-02-22T18:05:00Z"
        case .deleteLatest: stamp = "2035-02-22T18:10:00Z"
        case .partial: stamp = "2035-02-22T18:15:00Z"
        case .empty: stamp = "2035-02-22T18:20:00Z"
        case .unavailable: stamp = "2035-02-22T18:25:00Z"
        case .staleClock: stamp = "2035-02-23T19:00:00Z"
        }
        return try! EvidenceInstant(stamp).date
    }
    /// Ordered explicit requests. This is a deterministic fixture, not an automatic/background reader.
    public func requests() throws -> [SampleEvidenceRequest] {
        switch self {
        case .initial, .replay:
            return try SampleHealthEvidence.initialPages().map(SampleEvidenceRequest.page)
        case .lateAndReplacement:
            return try SampleHealthEvidence.lateAndReplacementPages().map(
                SampleEvidenceRequest.page)
        case .deleteLatest:
            return try SampleHealthEvidence.deletionPages().map(SampleEvidenceRequest.page)
        case .empty: return try SampleHealthEvidence.emptyPages().map(SampleEvidenceRequest.page)
        case .unavailable: return SampleHealthEvidence.feeds.map(SampleEvidenceRequest.unavailable)
        case .partial:
            let heart = try SampleHealthEvidence.quantity(
                .heartRate, id: "heart-d", value: "88",
                at: "2035-02-22T08:00:00-07:00")
            let page = try EvidencePage(
                feed: SampleHealthEvidence.feed(.heartRate), pageID: "heart-p2",
                expectedCheckpoint: "heart-cursor-1", nextCheckpoint: "heart-cursor-2",
                operations: [.upsert(heart)])
            return [
                .page(page),
                .failed(
                    SampleHealthEvidence.feed(.vo2Max),
                    message:
                        "The sample VO₂ page has an invalid unit and was rejected before saving."),
            ]
        case .staleClock: return []  // A clock change is not a read or permission check.
        }
    }
}

/// E01–E14's fixed synthetic namespace, date window, identity and values.
/// Later pages intentionally require the named preceding checkpoint; the store owns replay/atomicity.
public enum SampleHealthEvidence {
    public static let namespace = "pulse-demo.synthetic.p3d.v1"
    public static let window = try! EvidenceWindow(
        start: "2035-02-01T00:00:00-07:00",
        end: "2035-03-01T00:00:00-07:00", timeZone: "America/Mazatlan")
    public static let initialNow = SampleEvidenceScenario.initial.now
    public static let workoutID = UUID(uuidString: "10000000-0000-4000-8000-000000000010")!
    public static let source = try! EvidenceSource(
        sourceName: "Synthetic Apple Watch evidence",
        deviceName: "Series 7 fixture · no device read")
    public static let feeds: [EvidenceFeed] = EvidenceFamily.allCases.map { family in
        let name: String
        switch family {
        case .workout: name = "workouts-1"
        case .vo2Max: name = "vo2-1"
        case .heartRate: name = "heart-1"
        case .restingHeartRate: name = "resting-1"
        case .hrvSDNN: name = "sdnn-1"
        case .dailySteps: name = "steps-1"
        }
        return try! EvidenceFeed(id: name, namespace: namespace, family: family, window: window)
    }
    public static func feed(_ family: EvidenceFamily) -> EvidenceFeed {
        feeds.first { $0.family == family }!
    }
    public static func key(_ family: EvidenceFamily, _ sourceID: String) throws -> EvidenceObjectKey
    {
        try EvidenceObjectKey(namespace: namespace, family: family, sourceID: sourceID)
    }
    public static func quantity(
        _ family: EvidenceFamily, id: String, value: String, at: String,
        unit: String? = nil
    ) throws -> EvidenceObservation {
        try EvidenceObservation(
            key: key(family, id), occurredAt: EvidenceInstant(at), source: source,
            payload: .quantity(EvidenceQuantity(value: value, unit: unit ?? family.canonicalUnit)))
    }
    public static func workout() throws -> EvidenceObservation {
        let timing = try EvidenceWorkout(
            sourceActivityCode: "traditionalStrengthTraining", mappedActivity: .strength,
            start: "2035-02-21T10:00:00.125Z", end: "2035-02-21T11:06:00.125Z",
            activeDurationSeconds: "3901.25")
        return try EvidenceObservation(
            key: key(.workout, workoutID.uuidString.lowercased()),
            occurredAt: timing.start, source: source, payload: .workout(timing))
    }
    public static func steps(
        id: String, revision: Int, total: String?, day: String = "2035-02-21",
        sourceCounts: [String: String] = ["Watch fixture": "5000", "Phone fixture": "3000"]
    ) throws -> EvidenceObservation {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Mazatlan")
        formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else {
            throw WorkoutError("invalid-evidence", "The fixture day is invalid.")
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
        let nextDay = formatter.string(from: calendar.date(byAdding: .day, value: 1, to: date)!)
        let interval = try EvidenceWindow(
            start: day + "T00:00:00-07:00", end: nextDay + "T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        let payload = try EvidenceDailySteps(
            day: day, interval: interval, aggregationPolicy: "fixture-reconciled-v1",
            revision: revision, total: total, sourceCounts: sourceCounts)
        return try EvidenceObservation(
            key: key(.dailySteps, id), occurredAt: interval.start, source: source,
            payload: .dailySteps(payload))
    }
    public static func initialPages() throws -> [EvidencePage] {
        let vo2 = try [
            quantity(.vo2Max, id: "vo2-a", value: "39.2", at: "2035-02-03T08:00:00-07:00"),
            quantity(.vo2Max, id: "vo2-b", value: "40.0", at: "2035-02-10T08:00:00-07:00"),
            quantity(.vo2Max, id: "vo2-c", value: "41.5", at: "2035-02-21T08:00:00-07:00"),
        ]
        let heart = try [
            quantity(.heartRate, id: "heart-a", value: "60", at: "2035-02-21T08:00:00-07:00"),
            quantity(.heartRate, id: "heart-b", value: "120", at: "2035-02-21T12:00:00-07:00"),
            quantity(.heartRate, id: "heart-c", value: "90", at: "2035-02-21T16:00:00-07:00"),
        ]
        let sdnn = try [
            quantity(.hrvSDNN, id: "sdnn-a", value: "25", at: "2035-02-20T08:00:00-07:00"),
            quantity(.hrvSDNN, id: "sdnn-b", value: "45", at: "2035-02-21T08:00:00-07:00"),
        ]
        return try [
            EvidencePage(
                feed: feed(.workout), pageID: "workouts-p1", expectedCheckpoint: nil,
                nextCheckpoint: "workouts-cursor-1", operations: [.upsert(workout())]),
            EvidencePage(
                feed: feed(.vo2Max), pageID: "vo2-p1", expectedCheckpoint: nil,
                nextCheckpoint: "vo2-cursor-1", operations: vo2.map(EvidenceOperation.upsert)),
            EvidencePage(
                feed: feed(.heartRate), pageID: "heart-p1", expectedCheckpoint: nil,
                nextCheckpoint: "heart-cursor-1", operations: heart.map(EvidenceOperation.upsert)),
            EvidencePage(
                feed: feed(.restingHeartRate), pageID: "resting-p1", expectedCheckpoint: nil,
                nextCheckpoint: "resting-cursor-1",
                operations: [
                    .upsert(
                        quantity(
                            .restingHeartRate,
                            id: "resting-a", value: "58", at: "2035-02-21T08:00:00-07:00"))
                ]),
            EvidencePage(
                feed: feed(.hrvSDNN), pageID: "sdnn-p1", expectedCheckpoint: nil,
                nextCheckpoint: "sdnn-cursor-1", operations: sdnn.map(EvidenceOperation.upsert)),
            EvidencePage(
                feed: feed(.dailySteps), pageID: "steps-p1", expectedCheckpoint: nil,
                nextCheckpoint: "steps-cursor-1",
                operations: [
                    .upsert(steps(id: "steps-2035-02-21-v1", revision: 1, total: "7200")),
                    .upsert(
                        steps(
                            id: "steps-2035-02-20-unknown", revision: 1, total: nil,
                            day: "2035-02-20")),
                    .upsert(
                        steps(
                            id: "steps-2035-02-19-zero", revision: 1, total: "0", day: "2035-02-19",
                            sourceCounts: [:])),
                ]),
        ]
    }
    public static func lateAndReplacementPages() throws -> [EvidencePage] {
        try [
            EvidencePage(
                feed: feed(.vo2Max), pageID: "vo2-p2", expectedCheckpoint: "vo2-cursor-1",
                nextCheckpoint: "vo2-cursor-2",
                operations: [
                    .upsert(
                        quantity(
                            .vo2Max, id: "vo2-d", value: "39.6", at: "2035-02-06T08:00:00-07:00")),
                    .replace(
                        old: key(.vo2Max, "vo2-b"),
                        new: quantity(
                            .vo2Max,
                            id: "vo2-b2", value: "40.6", at: "2035-02-10T08:00:00-07:00")),
                ]),
            EvidencePage(
                feed: feed(.restingHeartRate), pageID: "resting-p2",
                expectedCheckpoint: "resting-cursor-1",
                nextCheckpoint: "resting-cursor-2",
                operations: [
                    .replace(
                        old: key(.restingHeartRate, "resting-a"),
                        new: quantity(
                            .restingHeartRate, id: "resting-a2", value: "56",
                            at: "2035-02-21T08:00:00-07:00"))
                ]),
            EvidencePage(
                feed: feed(.dailySteps), pageID: "steps-p2", expectedCheckpoint: "steps-cursor-1",
                nextCheckpoint: "steps-cursor-2",
                operations: [
                    .replace(
                        old: key(.dailySteps, "steps-2035-02-21-v1"),
                        new: steps(id: "steps-2035-02-21-v2", revision: 2, total: "7500"))
                ]),
        ]
    }
    public static func deletionPages() throws -> [EvidencePage] {
        try [
            EvidencePage(
                feed: feed(.vo2Max), pageID: "vo2-p3", expectedCheckpoint: "vo2-cursor-2",
                nextCheckpoint: "vo2-cursor-3", operations: [.remove(key(.vo2Max, "vo2-c"))])
        ]
    }
    public static func emptyPages() throws -> [EvidencePage] {
        try [
            EvidencePage(
                feed: feed(.vo2Max), pageID: "vo2-p4", expectedCheckpoint: "vo2-cursor-3",
                nextCheckpoint: "vo2-cursor-4", operations: [])
        ]
    }
}
