import Foundation
import HealthKit

/// Reads the catalog's daily metrics, sleep and workout heart rate from Apple Health. Read-only.
final class HealthKitMetricSource: HealthMetricSource {
    var namespace: String { HealthKitChangeSource.liveNamespace }
    private let store: HKHealthStore

    init(store: HKHealthStore = HKHealthStore()) { self.store = store }

    static func quantityType(_ metric: HealthMetric) -> HKQuantityType? {
        metric.healthKit.flatMap {
            HKObjectType.quantityType(
                forIdentifier: HKQuantityTypeIdentifier(rawValue: "HKQuantityTypeIdentifier" + $0))
        }
    }

    /// Every type the catalog reads. A type this iOS version does not know is left out.
    static var readTypes: Set<HKObjectType> {
        var types = Set<HKObjectType>(HealthMetricCatalog.all.compactMap { quantityType($0) })
        types.insert(HKCategoryType(.sleepAnalysis))
        types.insert(HKCategoryType(.appleStandHour))
        return types
    }

    /// Mismatches between the catalog and HealthKit: unknown types, wrong units or statistics.
    static func catalogProblems() -> [String] {
        HealthMetricCatalog.all.compactMap { metric in
            guard let name = metric.healthKit else {
                return metric.isDaily && !isCategory(metric) ? metric.id + ": no type" : nil
            }
            guard let type = quantityType(metric) else {
                return metric.id + ": unknown type " + name
            }
            guard let unitName = metric.healthKitUnit else { return metric.id + ": no unit" }
            guard type.is(compatibleWith: HKUnit(from: unitName)) else {
                return metric.id + ": unit " + unitName
            }
            switch (metric.reading, type.aggregationStyle) {
            case (.sum, .cumulative): return nil
            case (.sum, _): return metric.id + ": not a total"
            case (.average, .cumulative), (.latest, .cumulative):
                return metric.id + ": a total, not a measurement"
            case (.average, _), (.latest, _): return nil
            default: return metric.id + ": reading does not use a quantity type"
            }
        }
    }

    private static func isCategory(_ metric: HealthMetric) -> Bool {
        if case .hours = metric.reading { return true }
        return false
    }

    func days(_ metric: HealthMetric, from first: Date, to last: Date, zone: TimeZone) async throws
        -> [MetricDay]
    {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthSourceError.unavailable }
        do {
            if case .hours(let category) = metric.reading,
                category == HealthMetricCatalog.standCategory
            {
                return try await standHours(from: first, to: last, zone: zone)
            }
            guard let type = Self.quantityType(metric), let unitName = metric.healthKitUnit else {
                return []
            }
            let unit = HKUnit(from: unitName)
            let options: HKStatisticsOptions
            switch metric.reading {
            case .sum: options = .cumulativeSum
            case .latest: options = .mostRecent
            default: options = [.discreteAverage, .discreteMin, .discreteMax]
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let anchor = calendar.startOfDay(for: first)
            let query = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(
                    type: type, predicate: HKQuery.predicateForSamples(withStart: anchor, end: last)
                ),
                options: options, anchorDate: anchor, intervalComponents: DateComponents(day: 1))
            let collection = try await query.result(for: store)
            var result: [MetricDay] = []
            collection.enumerateStatistics(from: anchor, to: last) { statistics, _ in
                let day = SleepEnergyCalendar.dayString(statistics.startDate, zone: zone)
                func scaled(_ quantity: HKQuantity?) -> Double? {
                    quantity.map { $0.doubleValue(for: unit) * metric.scale }
                }
                switch metric.reading {
                case .sum:
                    if let value = scaled(statistics.sumQuantity()) {
                        result.append(MetricDay(day: day, value: value))
                    }
                case .latest:
                    if let value = scaled(statistics.mostRecentQuantity()) {
                        result.append(MetricDay(day: day, value: value))
                    }
                default:
                    if let value = scaled(statistics.averageQuantity()) {
                        result.append(
                            MetricDay(
                                day: day, value: value,
                                minimum: scaled(statistics.minimumQuantity()),
                                maximum: scaled(statistics.maximumQuantity())))
                    }
                }
            }
            return result
        } catch let error as HKError {
            throw HealthKitChangeSource.mapped(error)
        }
    }

    /// Hours with at least one "stood" sample, per local day.
    private func standHours(from first: Date, to last: Date, zone: TimeZone) async throws
        -> [MetricDay]
    {
        let query = HKSampleQueryDescriptor(
            predicates: [
                .categorySample(
                    type: HKCategoryType(.appleStandHour),
                    predicate: HKQuery.predicateForSamples(withStart: first, end: last))
            ],
            sortDescriptors: [])
        var hours: [String: Set<Int>] = [:]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        for sample in try await query.result(for: store)
        where sample.value == HKCategoryValueAppleStandHour.stood.rawValue {
            hours[SleepEnergyCalendar.dayString(sample.startDate, zone: zone), default: []].insert(
                calendar.component(.hour, from: sample.startDate))
        }
        return hours.keys.sorted().map { MetricDay(day: $0, value: Double(hours[$0]!.count)) }
    }

    func sleep(from first: Date, to last: Date) async throws -> [SleepPiece] {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthSourceError.unavailable }
        do {
            let query = HKSampleQueryDescriptor(
                predicates: [
                    .categorySample(
                        type: HKCategoryType(.sleepAnalysis),
                        predicate: HKQuery.predicateForSamples(withStart: first, end: last))
                ],
                sortDescriptors: [SortDescriptor(\.startDate)])
            return try await query.result(for: store).compactMap { sample in
                guard let stage = Self.stage(sample.value) else { return nil }
                return SleepPiece(
                    start: sample.startDate, end: sample.endDate, stage: stage,
                    app: Self.app(sample.sourceRevision))
            }
        } catch let error as HKError {
            throw HealthKitChangeSource.mapped(error)
        }
    }

    static func stage(_ value: Int) -> SleepStage? {
        switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .inBed: .inBed
        case .asleepUnspecified: .asleep
        case .awake: .awake
        case .asleepCore: .core
        case .asleepDeep: .deep
        case .asleepREM: .rem
        default: nil
        }
    }

    /// A device kind or an app name. The owner's device names are never kept.
    static func app(_ revision: HKSourceRevision) -> String {
        let product = revision.productType ?? ""
        if revision.source.bundleIdentifier.hasPrefix("com.apple.health") {
            return product.hasPrefix("Watch")
                ? "Apple Watch" : product.hasPrefix("iPhone") ? "iPhone" : "Apple Health"
        }
        return HealthRecordMapping.app(
            bundleID: revision.source.bundleIdentifier, name: revision.source.name
        ).name
    }

    func workoutHeart(start: Date, end: Date) async throws -> [(minute: Int, value: Double)] {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthSourceError.unavailable }
        do {
            let query = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(
                    type: HKQuantityType(.heartRate),
                    predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
                options: .discreteAverage, anchorDate: start,
                intervalComponents: DateComponents(minute: 1))
            let collection = try await query.result(for: store)
            let beats = HKUnit.count().unitDivided(by: .minute())
            var result: [(minute: Int, value: Double)] = []
            collection.enumerateStatistics(
                from: start, to: min(end, start.addingTimeInterval(6 * 3_600))
            ) { statistics, _ in
                if let value = statistics.averageQuantity()?.doubleValue(for: beats) {
                    result.append((Int(statistics.startDate.timeIntervalSince(start) / 60), value))
                }
            }
            return result
        } catch let error as HKError {
            throw HealthKitChangeSource.mapped(error)
        }
    }
}

extension HealthKitChangeSource {
    /// Everything the permission sheet lists.
    static var requestedTypes: Set<HKObjectType> {
        readTypes.union(HealthKitMetricSource.readTypes)
    }

    /// Type names for the privacy check: what the permission sheet will list.
    static var readTypeNames: [String] { requestedTypes.map(\.identifier) }
}
