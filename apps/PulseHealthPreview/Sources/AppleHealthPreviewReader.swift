import Foundation
import HealthKit

actor AppleHealthPreviewReader: HealthPreviewReading {
    private let store = HKHealthStore()

    func requestReadAccess(for family: HealthPreviewFamily) async throws {
        try requireAvailable()
        let type: HKObjectType
        if family == .workouts {
            type = HKObjectType.workoutType()
        } else {
            type = try quantitySpec(for: family).type
        }
        try await store.requestAuthorization(toShare: [], read: [type])
    }

    func samples(for family: HealthPreviewFamily, in window: HealthPreviewWindow, limit: Int)
        async throws
        -> [HealthPreviewSample]
    {
        try requireAvailable()
        let predicate = HKQuery.predicateForSamples(
            withStart: window.start, end: window.end, options: [.strictStartDate]
        )
        if family == .workouts {
            let query = HKSampleQueryDescriptor(
                predicates: [.workout(predicate)],
                sortDescriptors: [SortDescriptor(\HKWorkout.startDate, order: .reverse)],
                limit: limit
            )
            return try await query.result(for: store).map { sample in
                project(
                    sample, family: .workouts,
                    value: .workout(
                        workoutKind(sample.workoutActivityType), sourceDuration: sample.duration))
            }
        }
        let spec = try quantitySpec(for: family)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: spec.type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.startDate, order: .reverse)],
            limit: limit
        )
        return try await query.result(for: store).map { sample in
            project(
                sample, family: family,
                value: .quantity(sample.quantity.doubleValue(for: spec.unit)))
        }
    }

    private func requireAvailable() throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthPreviewError.sourceUnavailable
        }
    }

    private func project(_ sample: HKSample, family: HealthPreviewFamily, value: HealthPreviewValue)
        -> HealthPreviewSample
    {
        let reportedZone = sample.metadata?[HKMetadataKeyTimeZone] as? String
        let creationZone = reportedZone.flatMap { TimeZone(identifier: $0)?.identifier }
        return HealthPreviewSample(
            id: sample.uuid, family: family, start: sample.startDate, end: sample.endDate,
            value: value, sourceName: sample.sourceRevision.source.name, creationZone: creationZone)
    }

    private func quantitySpec(for family: HealthPreviewFamily) throws -> (
        type: HKQuantityType, unit: HKUnit
    ) {
        let rate = HKUnit.count().unitDivided(by: .minute())
        switch family {
        case .workouts: throw HealthPreviewError.unsupportedFamily
        case .cardioFitness:
            let perKilogram = HKUnit.literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo))
            return (HKQuantityType(.vo2Max), perKilogram.unitDivided(by: .minute()))
        case .heartRate: return (HKQuantityType(.heartRate), rate)
        case .restingHeartRate: return (HKQuantityType(.restingHeartRate), rate)
        case .heartRateVariability:
            return (HKQuantityType(.heartRateVariabilitySDNN), .secondUnit(with: .milli))
        case .respiratoryRate: return (HKQuantityType(.respiratoryRate), rate)
        case .bodyMass: return (HKQuantityType(.bodyMass), .gramUnit(with: .kilo))
        }
    }

    private func workoutKind(_ type: HKWorkoutActivityType) -> HealthPreviewWorkout {
        switch type {
        case .stairClimbing: .stairStepper
        case .stairs: .stairs
        case .traditionalStrengthTraining: .traditionalStrength
        case .functionalStrengthTraining: .functionalStrength
        case .walking: .walking
        case .running: .running
        case .soccer: .soccer
        case .highIntensityIntervalTraining: .highIntensityIntervals
        case .mixedCardio: .mixedCardio
        case .hiking: .hiking
        default: .other(type.rawValue)
        }
    }
}
