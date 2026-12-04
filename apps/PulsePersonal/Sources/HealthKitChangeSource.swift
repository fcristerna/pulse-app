import Foundation
import HealthKit

/// Reads Apple Health through anchored queries. Read-only: Pulse never writes to Apple Health.
final class HealthKitChangeSource: HealthChangeSource {
    static let liveNamespace = "pulse-personal.healthkit.v1"
    var namespace: String { Self.liveNamespace }
    private let store: HKHealthStore

    init(store: HKHealthStore = HKHealthStore()) { self.store = store }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Energy, heart rate and distance are read only as totals of a workout. Routes and location are not read.
    static var readTypes: Set<HKObjectType> {
        Set(
            [
                HKObjectType.workoutType(), HKQuantityType(.restingHeartRate),
                HKQuantityType(.heartRateVariabilitySDNN),
                HKQuantityType(.vo2Max), HKQuantityType(.activeEnergyBurned),
                HKQuantityType(.heartRate),
            ]
                + distanceTypes.map { $0 as HKObjectType })
    }

    static let distanceTypes = [
        HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling),
        HKQuantityType(.distanceSwimming),
    ]

    /// True until the owner has answered the read-access sheet once. HealthKit never reveals whether
    /// read access was granted; denied types simply return no samples.
    func authorizationNeeded() async -> Bool {
        guard Self.isAvailable else { return false }
        let status = try? await store.statusForAuthorizationRequest(
            toShare: [], read: Self.requestedTypes)
        return status != .unnecessary
    }

    /// Workouts and recovery for the evidence ledger, plus every metric in the catalog. Asking again
    /// after an update shows only the types the owner has not answered yet.
    func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: [], read: Self.requestedTypes)
    }

    func changes(for family: EvidenceFamily, since anchor: Data?, limit: Int) async throws
        -> HealthChangeBatch
    {
        guard Self.isAvailable else { throw HealthSourceError.unavailable }
        let start = try anchor.map(Self.decodeAnchor)
        do {
            switch family {
            case .workout:
                let query = HKAnchoredObjectQueryDescriptor(
                    predicates: [.workout()], anchor: start, limit: limit)
                let result = try await query.result(for: store)
                var upserts: [EvidenceObservation] = [], details: [HealthWorkoutDetail] = []
                for workout in result.addedSamples {
                    guard
                        let record = try? HealthRecordMapping.observation(
                            Self.facts(workout), namespace: namespace)
                    else { continue }
                    upserts.append(record)
                    details.append(Self.detail(workout))
                }
                return try Self.batch(
                    upserts, details, read: result.addedSamples.count, result.deletedObjects,
                    result.newAnchor, limit: limit)
            case .restingHeartRate, .hrvSDNN, .vo2Max:
                let query = HKAnchoredObjectQueryDescriptor(
                    predicates: [.quantitySample(type: HKQuantityType(Self.identifier(family)))],
                    anchor: start, limit: limit)
                let result = try await query.result(for: store)
                let unit = Self.unit(family)
                let upserts = result.addedSamples.compactMap { sample in
                    try? HealthRecordMapping.observation(
                        HealthQuantityFacts(
                            id: sample.uuid, family: family,
                            value: sample.quantity.doubleValue(for: unit),
                            start: sample.startDate), namespace: namespace)
                }
                return try Self.batch(
                    upserts, [], read: result.addedSamples.count, result.deletedObjects,
                    result.newAnchor, limit: limit)
            case .heartRate, .dailySteps:
                throw HealthSourceError.failed("health-family-unsupported")
            }
        } catch let error as HKError {
            throw Self.mapped(error)
        }
    }

    static func facts(_ workout: HKWorkout) -> HealthWorkoutFacts {
        HealthWorkoutFacts(
            id: workout.uuid, activityCode: code(workout.workoutActivityType),
            start: workout.startDate, end: workout.endDate, duration: workout.duration)
    }

    static func detail(_ workout: HKWorkout) -> HealthWorkoutDetail {
        let source = workout.sourceRevision.source
        let app = HealthRecordMapping.app(bundleID: source.bundleIdentifier, name: source.name)
        let heart = workout.statistics(for: HKQuantityType(.heartRate))
        let beats = HKUnit.count().unitDivided(by: .minute())
        let distance = distanceTypes.compactMap { workout.statistics(for: $0)?.sumQuantity() }.first
        return HealthWorkoutDetail(
            sourceID: workout.uuid.uuidString.lowercased(), appID: app.id, appName: app.name,
            activeEnergyKilocalories: workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie()),
            distanceMeters: distance?.doubleValue(for: .meter()),
            averageHeartRate: heart?.averageQuantity()?.doubleValue(for: beats),
            maximumHeartRate: heart?.maximumQuantity()?.doubleValue(for: beats))
    }

    static func identifier(_ family: EvidenceFamily) -> HKQuantityTypeIdentifier {
        switch family {
        case .restingHeartRate: .restingHeartRate
        case .hrvSDNN: .heartRateVariabilitySDNN
        case .vo2Max: .vo2Max
        default: .heartRate
        }
    }

    /// The unit matching `EvidenceFamily.canonicalUnit` for each live quantity.
    static func unit(_ family: EvidenceFamily) -> HKUnit {
        switch family {
        case .hrvSDNN: .secondUnit(with: .milli)
        case .vo2Max: HKUnit(from: "ml/(kg*min)")
        default: .count().unitDivided(by: .minute())
        }
    }

    static func code(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .traditionalStrengthTraining: "traditionalStrengthTraining"
        case .functionalStrengthTraining: "functionalStrengthTraining"
        case .coreTraining: "coreTraining"
        case .highIntensityIntervalTraining: "highIntensityIntervalTraining"
        case .mixedCardio: "mixedCardio"
        case .crossTraining: "crossTraining"
        case .walking: "walking"
        case .hiking: "hiking"
        case .running: "running"
        case .soccer: "soccer"
        case .stairClimbing: "stairClimbing"
        case .stairs: "stairs"
        case .cycling: "cycling"
        case .elliptical: "elliptical"
        case .rowing: "rowing"
        case .swimming: "swimming"
        case .yoga: "yoga"
        default: "hk-\(type.rawValue)"
        }
    }

    static func mapped(_ error: HKError) -> HealthSourceError {
        switch error.code {
        case .errorDatabaseInaccessible, .errorHealthDataUnavailable, .errorHealthDataRestricted:
            .unavailable
        case .errorAuthorizationNotDetermined: .failed("health-authorization-needed")
        case .errorAuthorizationDenied: .failed("health-authorization-denied")
        default: .failed("healthkit-\(error.code.rawValue)")
        }
    }

    static func decodeAnchor(_ data: Data) throws -> HKQueryAnchor {
        guard
            let anchor = try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: HKQueryAnchor.self, from: data)
        else {
            throw HealthSourceError.invalidAnchor
        }
        return anchor
    }

    private static func batch(
        _ upserts: [EvidenceObservation], _ details: [HealthWorkoutDetail], read: Int,
        _ deleted: [HKDeletedObject], _ anchor: HKQueryAnchor, limit: Int
    ) throws -> HealthChangeBatch {
        let data = try NSKeyedArchiver.archivedData(
            withRootObject: anchor, requiringSecureCoding: true)
        return HealthChangeBatch(
            upserts: upserts, deletedSourceIDs: deleted.map { $0.uuid.uuidString.lowercased() },
            anchor: data, hasMore: read >= limit, workoutDetails: details,
            skipped: read - upserts.count)
    }
}
