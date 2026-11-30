import Foundation

/// Explicit, user-selected start-time bounds; the current reader contract is at most 20 minutes.
public struct WorkoutReadWindow: Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) throws {
        guard start.timeIntervalSinceReferenceDate.isFinite,
            end.timeIntervalSinceReferenceDate.isFinite,
            end > start, end.timeIntervalSince(start) <= 20 * 60
        else {
            throw WorkoutError(
                "invalid-read-window", "Choose a read window of no more than 20 minutes.")
        }
        self.start = start
        self.end = end
    }

    public init(around start: Date) throws {
        try self.init(
            start: start.addingTimeInterval(-10 * 60), end: start.addingTimeInterval(10 * 60))
    }
}

/// HealthKit-independent equivalents of the HealthKit activity types Pulse reads.
public enum WorkoutImportKind: String, Sendable {
    case stairClimbing, stairs, traditionalStrengthTraining, functionalStrengthTraining
    case running, walking, soccer, highIntensityIntervalTraining, mixedCardio, other

    var activity: WorkoutActivity {
        switch self {
        case .stairClimbing: .stairStepper
        case .traditionalStrengthTraining, .functionalStrengthTraining: .strength
        case .walking: .walk
        case .running: .run
        case .highIntensityIntervalTraining, .mixedCardio: .hybrid
        case .soccer: .soccer
        case .stairs, .other: .other
        }
    }
}

public enum WorkoutImportOrigin: Sendable {
    /// A fixture assertion, never an inference from a user-visible source name.
    case syntheticAppleWatch
    case unsupported
}

/// Same minimal value shape as a HealthKit workout, without importing HealthKit or authorizing access.
/// A source display name is not proof of Apple Watch provenance. The fixture supplies origin explicitly.
public struct WorkoutImportSample: Identifiable, Sendable {
    public let id: UUID
    public let kind: WorkoutImportKind
    public let start: Date
    public let end: Date
    public let duration: TimeInterval?
    public let source: String
    public let origin: WorkoutImportOrigin

    public init(
        id: UUID, kind: WorkoutImportKind, start: Date, end: Date,
        duration: TimeInterval?, source: String, origin: WorkoutImportOrigin
    ) {
        self.id = id; self.kind = kind; self.start = start; self.end = end
        self.duration = duration; self.source = source; self.origin = origin
    }
}

public protocol WorkoutImportReading: Sendable {
    func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample]
}

public enum WorkoutImportReadError: Error, Sendable {
    case unavailable
}

public enum WorkoutImportOutcome: String, Sendable {
    case completed, noResults, unavailable, failed
}

public struct WorkoutImportIssue: Sendable {
    public let sampleID: UUID?
    public let code: String
    public let message: String
}

public struct WorkoutImportReport: Sendable {
    public let added: Int
    public let repeated: Int
    public let rejected: Int
    /// Not acknowledged as saved or rejected, including a write whose result was interrupted.
    public let unprocessed: Int
    public let outcome: WorkoutImportOutcome
    public let isCancelled: Bool
    public let message: String
    public let issues: [WorkoutImportIssue]
    /// A completed read, including an empty or partially saved result. Not an authorization assertion.
    /// Nil on a failed/unavailable/cancelled read; the app can retain its preceding timestamp.
    public let lastSuccessfulRead: Date?
}

/// No automatic polling, authorization, entitlement or network dependency. The app initiates each run.
/// Its serial store owner supplies apply; existing durable receipts govern identity and conflicts.
public struct WorkoutImportService: Sendable {
    private let reader: any WorkoutImportReading
    private let now: @Sendable () -> Date

    public init(reader: any WorkoutImportReading, now: @escaping @Sendable () -> Date = Date.init) {
        self.reader = reader
        self.now = now
    }

    public func run(
        window: WorkoutReadWindow,
        apply: @Sendable (WorkoutCommand) async throws -> WorkoutReceipt
    ) async -> WorkoutImportReport {
        let samples: [WorkoutImportSample]
        do {
            try Task.checkCancellation()
            samples = try await reader.findWorkouts(in: window)
        } catch is CancellationError {
            return report(
                outcome: .failed, cancelled: true,
                message: "Import cancelled. No read was completed.")
        } catch WorkoutImportReadError.unavailable {
            return report(
                outcome: .unavailable,
                message: "The sample reader is unavailable. Saved workouts are unchanged.")
        } catch {
            return report(
                outcome: .failed,
                message: "The workout read failed. No import was acknowledged.")
        }

        let readAt = now()
        if Task.isCancelled {
            return report(
                unprocessed: samples.count, outcome: .failed, cancelled: true, readAt: readAt,
                message: "Import cancelled after the read completed. No save was acknowledged.")
        }
        if samples.isEmpty {
            return report(
                outcome: .noResults, readAt: readAt,
                message:
                    "No workouts were returned for this window. You can try again or log a workout manually."
            )
        }

        var added = 0, repeated = 0, rejected = 0
        var issues: [WorkoutImportIssue] = []
        for (index, sample) in samples.enumerated() {
            if Task.isCancelled {
                return report(
                    added: added, repeated: repeated, rejected: rejected,
                    unprocessed: samples.count - index, outcome: .failed, cancelled: true,
                    issues: issues, readAt: readAt,
                    message:
                        "Import cancelled. Acknowledged workouts remain saved; remaining samples were not processed."
                )
            }
            let command: WorkoutCommand
            do {
                let prepared = try prepare(sample, window: window)
                command = prepared.command
                issues.append(contentsOf: prepared.issues)
            } catch let error as WorkoutError {
                rejected += 1
                issues.append(
                    WorkoutImportIssue(
                        sampleID: sample.id, code: error.code, message: error.message))
                continue
            } catch {
                rejected += 1
                issues.append(
                    WorkoutImportIssue(
                        sampleID: sample.id, code: "invalid-sample",
                        message: "A sample could not be represented and was skipped."))
                continue
            }
            do {
                let receipt = try await apply(command)
                if receipt.replay { repeated += 1 } else { added += 1 }
            } catch is CancellationError {
                return report(
                    added: added, repeated: repeated, rejected: rejected,
                    unprocessed: samples.count - index, outcome: .failed, cancelled: true,
                    issues: issues, readAt: readAt,
                    message:
                        "Import cancelled during a save. Acknowledged workouts remain saved; repeat the import to reconcile."
                )
            } catch let error as WorkoutError where Self.isRejectedCommand(error.code) {
                rejected += 1
                issues.append(
                    WorkoutImportIssue(
                        sampleID: sample.id, code: error.code,
                        message:
                            "A conflicting sample was skipped. Its saved observation was preserved."
                    ))
            } catch {
                issues.append(
                    WorkoutImportIssue(
                        sampleID: sample.id, code: "save-failed",
                        message:
                            "A save did not return an acknowledgement. Repeat the import to reconcile."
                    ))
                return report(
                    added: added, repeated: repeated, rejected: rejected,
                    unprocessed: samples.count - index, outcome: .failed, issues: issues,
                    readAt: readAt,
                    message:
                        "Import stopped during a save. Acknowledged workouts remain saved; other samples need another attempt."
                )
            }
        }
        return report(
            added: added, repeated: repeated, rejected: rejected,
            outcome: rejected == 0 ? .completed : .failed, issues: issues, readAt: readAt,
            message: rejected == 0
                ? "Sample import finished. New observations await review; repeats were preserved."
                : "Sample import finished with skipped samples. Acknowledged observations remain saved and await review."
        )
    }

    private func prepare(_ sample: WorkoutImportSample, window: WorkoutReadWindow) throws
        -> (command: WorkoutCommand, issues: [WorkoutImportIssue])
    {
        guard case .syntheticAppleWatch = sample.origin,
            !sample.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw WorkoutError(
                "unsupported-source",
                "A sample without supported synthetic source attribution was skipped.")
        }
        guard sample.start.timeIntervalSinceReferenceDate.isFinite,
            sample.end.timeIntervalSinceReferenceDate.isFinite, sample.end >= sample.start
        else {
            throw WorkoutError(
                "invalid-sample-time",
                "A sample has invalid completed-workout dates and was skipped.")
        }
        guard sample.start >= window.start, sample.start < window.end else {
            throw WorkoutError(
                "outside-read-window",
                "A sample starts outside the selected window and was skipped.")
        }
        var durationMinutes: Int?
        var issues: [WorkoutImportIssue] = []
        if let seconds = sample.duration {
            guard seconds.isFinite, seconds > 0 else {
                throw WorkoutError(
                    "invalid-sample-duration", "A sample has an invalid duration and was skipped.")
            }
            let minutes = seconds / 60
            if minutes >= 1, minutes.rounded(.towardZero) == minutes,
                minutes <= 9_007_199_254_740_991
            {
                durationMinutes = Int(minutes)
            } else {
                // v2 stores whole minutes only. Never round, invent elapsed duration or substitute zero.
                issues.append(
                    WorkoutImportIssue(
                        sampleID: sample.id, code: "duration-precision-omitted",
                        message:
                            "The source duration cannot be stored exactly in whole minutes. This observation keeps duration unknown."
                    ))
            }
        }
        let observation = try WatchObservation(
            source: "apple-watch",
            externalId: SyntheticWorkoutReader.externalID(for: sample.id),
            activity: sample.kind.activity,
            startedAt: canonicalTimestamp(sample.start), durationMinutes: durationMinutes)
        let command = try WorkoutCommand.receive(
            commandId: "pulse-demo.synthetic.receive.v1.\(sample.id.uuidString.lowercased())",
            sessionId: SyntheticWorkoutReader.sessionID(for: sample.id), observation: observation)
        return (command, issues)
    }

    private static func isRejectedCommand(_ code: String) -> Bool {
        ["command-conflict", "source-conflict", "session-conflict"].contains(code)
    }

    private func report(
        added: Int = 0, repeated: Int = 0, rejected: Int = 0, unprocessed: Int = 0,
        outcome: WorkoutImportOutcome, cancelled: Bool = false,
        issues: [WorkoutImportIssue] = [], readAt: Date? = nil,
        message: String
    ) -> WorkoutImportReport {
        WorkoutImportReport(
            added: added, repeated: repeated, rejected: rejected, unprocessed: unprocessed,
            outcome: outcome, isCancelled: cancelled, message: message, issues: issues,
            lastSuccessfulRead: readAt)
    }
}

/// Canonical UTC spelling from Date's represented instant; preserve sub-millisecond source precision.
private func canonicalTimestamp(_ date: Date) -> String {
    let represented = date.timeIntervalSinceReferenceDate
    var whole = floor(represented)
    var nanoseconds = Int(((represented - whole) * 1_000_000_000).rounded())
    if nanoseconds == 1_000_000_000 { whole += 1; nanoseconds = 0 }
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withInternetDateTime]
    let base = formatter.string(from: Date(timeIntervalSinceReferenceDate: whole)).dropLast()
    return "\(base).\(String(format: "%09d", nanoseconds))Z"
}

public enum WorkoutImportScenario: String, CaseIterable, Sendable {
    case stairsAndWalking, strength, delayed, empty, unavailable, partial

    public var title: String {
        switch self {
        case .stairsAndWalking: "Stairs and walking"
        case .strength: "Strength workout"
        case .delayed: "Delayed overlapping workout"
        case .empty: "No returned workouts"
        case .unavailable: "Reader unavailable"
        case .partial: "Partial import and unknown duration"
        }
    }

    public var window: WorkoutReadWindow { SyntheticWorkoutReader.defaultWindow }
    public func makeReader() -> SyntheticWorkoutReader { SyntheticWorkoutReader(scenario: self) }
}

public struct SyntheticWorkoutReader: WorkoutImportReading {
    public let scenario: WorkoutImportScenario
    public init(scenario: WorkoutImportScenario) { self.scenario = scenario }

    private static let anchor = Date(timeIntervalSince1970: 2_054_334_000)  // 2035-02-06 00:20Z
    public static let defaultWindow = try! WorkoutReadWindow(around: anchor)
    public static let stairsID = fixtureID(1)
    public static let walkingID = fixtureID(2)
    public static let strengthID = fixtureID(3)
    public static let delayedID = fixtureID(4)
    public static let missingDurationID = fixtureID(5)
    public static let preciseDurationID = fixtureID(6)
    public static let unsupportedSourceID = fixtureID(7)

    public func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample] {
        try Task.checkCancellation()
        switch scenario {
        case .stairsAndWalking: return Self.stairsAndWalking
        case .strength:
            return [
                Self.sample(
                    id: Self.strengthID, kind: .traditionalStrengthTraining,
                    offset: 0, elapsed: 3_900, duration: 3_900)
            ]
        case .delayed:
            return Self.stairsAndWalking + [
                Self.sample(
                    id: Self.delayedID, kind: .walking,
                    offset: -60, elapsed: 600, duration: 600)
            ]
        case .empty: return []
        case .unavailable: throw WorkoutImportReadError.unavailable
        case .partial:
            return [
                Self.sample(
                    id: Self.missingDurationID, kind: .walking,
                    offset: -120, elapsed: 600, duration: nil),
                Self.sample(
                    id: Self.preciseDurationID, kind: .traditionalStrengthTraining,
                    offset: 0, elapsed: 125, duration: 125),
                Self.sample(
                    id: Self.unsupportedSourceID, kind: .walking,
                    offset: 120, elapsed: 600, duration: 600, origin: .unsupported),
            ]
        }
    }

    private static var stairsAndWalking: [WorkoutImportSample] {
        [
            sample(id: stairsID, kind: .stairClimbing, offset: -240, elapsed: 900, duration: 900),
            sample(id: walkingID, kind: .walking, offset: 120, elapsed: 1_500, duration: 1_500),
        ]
    }

    private static func sample(
        id: UUID, kind: WorkoutImportKind, offset: TimeInterval,
        elapsed: TimeInterval, duration: TimeInterval?,
        origin: WorkoutImportOrigin = .syntheticAppleWatch
    ) -> WorkoutImportSample {
        let start = anchor.addingTimeInterval(offset)
        return WorkoutImportSample(
            id: id, kind: kind, start: start, end: start.addingTimeInterval(elapsed),
            duration: duration, source: "Synthetic Apple Watch fixture", origin: origin)
    }

    private static func fixtureID(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "10000000-0000-4000-8000-%012d", suffix))!
    }

    public static func sessionID(for id: UUID) -> String {
        "pulse-demo.synthetic.workout.\(id.uuidString.lowercased())"
    }
    public static func externalID(for id: UUID) -> String {
        "pulse-demo.synthetic.apple-watch.\(id.uuidString.lowercased())"
    }
}
