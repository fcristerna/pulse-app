import Foundation

/// Facts read from one Apple Health workout, before mapping. Kept free of HealthKit types so the
/// mapping can be verified on a Mac.
struct HealthWorkoutFacts: Sendable {
    let id: UUID
    let activityCode: String
    let start: Date
    let end: Date
    /// Source-reported duration; nil or nonpositive values stay unknown.
    let duration: TimeInterval?
}

struct HealthQuantityFacts: Sendable {
    let id: UUID
    let family: EvidenceFamily
    /// Already converted to the family's canonical unit.
    let value: Double
    let start: Date
}

enum HealthRecordMapping {
    /// Device and app names can change when the owner renames a watch, so they are not part of a
    /// record's identity. Every live record carries this stable source description.
    static let source = try! EvidenceSource(sourceName: "Apple Health")

    static func activity(forCode code: String) -> WorkoutActivity {
        switch code {
        case "traditionalStrengthTraining", "functionalStrengthTraining", "coreTraining": .strength
        case "highIntensityIntervalTraining", "mixedCardio", "crossTraining": .hybrid
        case "walking", "hiking": .walk
        case "running": .run
        case "soccer": .soccer
        case "stairClimbing": .stairStepper
        default: .other
        }
    }

    static func observation(_ facts: HealthWorkoutFacts, namespace: String) throws
        -> EvidenceObservation
    {
        let duration = try facts.duration.flatMap { $0 > 0 ? try decimal($0) : nil }
        let timing = try EvidenceWorkout(
            sourceActivityCode: facts.activityCode,
            mappedActivity: activity(forCode: facts.activityCode),
            start: EvidenceInstant(date: facts.start).original,
            end: EvidenceInstant(date: facts.end).original,
            activeDurationSeconds: duration)
        return try EvidenceObservation(
            key: EvidenceObjectKey(
                namespace: namespace, family: .workout,
                sourceID: facts.id.uuidString.lowercased()),
            occurredAt: timing.start, source: source, payload: .workout(timing))
    }

    static func observation(_ facts: HealthQuantityFacts, namespace: String) throws
        -> EvidenceObservation
    {
        guard [.restingHeartRate, .hrvSDNN, .vo2Max, .heartRate].contains(facts.family) else {
            throw WorkoutError(
                "health-family-unsupported", "This Health metric is not a quantity sample.")
        }
        return try EvidenceObservation(
            key: EvidenceObjectKey(
                namespace: namespace, family: facts.family,
                sourceID: facts.id.uuidString.lowercased()),
            occurredAt: EvidenceInstant(date: facts.start), source: source,
            payload: .quantity(
                EvidenceQuantity(
                    value: decimal(facts.value),
                    unit: facts.family.canonicalUnit)))
    }

    /// Millisecond precision. The evidence decimal removes trailing zeros from its canonical form.
    static func decimal(_ value: Double) throws -> String {
        guard value.isFinite, abs(value) < 1e12 else {
            throw WorkoutError("invalid-health-value", "A Health value is not a finite number.")
        }
        return String(format: "%.3f", value)
    }
}
