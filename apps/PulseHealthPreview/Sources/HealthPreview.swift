import Foundation

enum HealthPreviewFamily: String, CaseIterable, Identifiable, Sendable {
    case workouts, cardioFitness, heartRate, restingHeartRate, heartRateVariability,
        respiratoryRate, bodyMass

    var id: Self { self }

    var title: String {
        switch self {
        case .workouts: "Workouts"
        case .cardioFitness: "Cardio Fitness"
        case .heartRate: "Heart rate"
        case .restingHeartRate: "Resting heart rate"
        case .heartRateVariability: "Heart rate variability"
        case .respiratoryRate: "Respiratory rate"
        case .bodyMass: "Body weight"
        }
    }

    var unit: String? {
        switch self {
        case .workouts: nil
        case .cardioFitness: "mL/kg/min"
        case .heartRate, .restingHeartRate: "bpm"
        case .heartRateVariability: "ms (SDNN)"
        case .respiratoryRate: "breaths/min"
        case .bodyMass: "kg"
        }
    }
}

struct HealthPreviewWindow: Equatable, Sendable {
    static let maximumDuration: TimeInterval = 31 * 24 * 60 * 60
    let start: Date
    let end: Date

    init(start: Date, end: Date) throws {
        guard start.timeIntervalSinceReferenceDate.isFinite,
            end.timeIntervalSinceReferenceDate.isFinite,
            end > start, end.timeIntervalSince(start) <= Self.maximumDuration
        else {
            throw HealthPreviewError.invalidWindow
        }
        self.start = start
        self.end = end
    }

    func contains(_ date: Date) -> Bool {
        start <= date && date < end
    }
}

enum HealthPreviewWorkout: Equatable, Sendable {
    case stairs, stairStepper, traditionalStrength, functionalStrength, walking, running
    case soccer, highIntensityIntervals, mixedCardio, hiking
    case other(UInt)

    var title: String {
        switch self {
        case .stairs: "Stairs"
        case .stairStepper: "Stair Stepper"
        case .traditionalStrength: "Traditional Strength Training"
        case .functionalStrength: "Functional Strength Training"
        case .walking: "Walking"
        case .running: "Running"
        case .soccer: "Soccer"
        case .highIntensityIntervals: "High Intensity Interval Training"
        case .mixedCardio: "Mixed Cardio"
        case .hiking: "Hiking"
        case .other(let rawValue): "Workout (type \(rawValue))"
        }
    }
}

enum HealthPreviewValue: Equatable, Sendable {
    case quantity(Double)
    case workout(HealthPreviewWorkout, sourceDuration: TimeInterval)
}

struct HealthPreviewSample: Equatable, Identifiable, Sendable {
    let id: UUID
    let family: HealthPreviewFamily
    let start: Date
    let end: Date
    let value: HealthPreviewValue
    let sourceName: String
    /// HealthKit's time zone for creation, when provided. The selected display zone remains separate.
    let creationZone: String?

    fileprivate func isValid(
        in window: HealthPreviewWindow, for selectedFamily: HealthPreviewFamily
    ) -> Bool {
        guard family == selectedFamily, window.contains(start), end >= start,
            end.timeIntervalSinceReferenceDate.isFinite,
            !sourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        switch value {
        case .quantity(let amount):
            return family.unit != nil && amount.isFinite && amount >= 0
        case .workout(_, let sourceDuration):
            return family == .workouts && sourceDuration.isFinite && sourceDuration >= 0
        }
    }
}

enum HealthPreviewError: Error, Equatable, Sendable {
    case invalidWindow, sourceUnavailable, invalidSample, conflictingIdentity, resultBound,
        unsupportedFamily
}

protocol HealthPreviewReading: Sendable {
    func requestReadAccess(for family: HealthPreviewFamily) async throws
    func samples(for family: HealthPreviewFamily, in window: HealthPreviewWindow, limit: Int)
        async throws
        -> [HealthPreviewSample]
}

struct HealthPreviewReport: Equatable, Sendable {
    let family: HealthPreviewFamily
    let window: HealthPreviewWindow
    let outcome: Outcome

    enum Outcome: Equatable, Sendable {
        case readable([HealthPreviewSample])
        case noReadableRecords
    }
}

struct HealthPreviewService: Sendable {
    static let capacity = 200
    private let reader: any HealthPreviewReading

    init(reader: any HealthPreviewReading) {
        self.reader = reader
    }

    /// This method is called only after an explicit user action. A fulfilled request says nothing about read access.
    func read(_ family: HealthPreviewFamily, in window: HealthPreviewWindow) async throws
        -> HealthPreviewReport
    {
        try Task.checkCancellation()
        try await reader.requestReadAccess(for: family)
        try Task.checkCancellation()
        let returned = try await reader.samples(for: family, in: window, limit: Self.capacity + 1)
        try Task.checkCancellation()

        guard returned.count <= Self.capacity else { throw HealthPreviewError.resultBound }
        var unique: [UUID: HealthPreviewSample] = [:]
        for sample in returned {
            guard sample.isValid(in: window, for: family) else {
                throw HealthPreviewError.invalidSample
            }
            if let existing = unique[sample.id], existing != sample {
                throw HealthPreviewError.conflictingIdentity
            }
            unique[sample.id] = sample
        }
        let ordered = unique.values.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start
        }
        return HealthPreviewReport(
            family: family, window: window,
            outcome: ordered.isEmpty ? .noReadableRecords : .readable(ordered))
    }
}
