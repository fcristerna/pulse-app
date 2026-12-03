#if DEBUG
    import Foundation

    /// Deterministic in-memory Health reader for Mac scenarios and simulator builds. Never compiled into release.
    /// It follows the anchored-query contract: changes after an anchor, deletions as explicit IDs, and
    /// a reader without an anchor reports the current set and no deletions.
    public actor SyntheticHealthChanges: HealthChangeSource {
        public static let syntheticNamespace = "pulse-personal.synthetic-health.v1"
        public nonisolated var namespace: String { Self.syntheticNamespace }

        public enum Mode: Sendable { case normal, unavailable, failing }

        private enum Change {
            case add(EvidenceObservation)
            case delete(String)
        }

        private var log: [(sequence: Int, family: EvidenceFamily, change: Change)] = []
        private var mode = Mode.normal
        public private(set) var reads = 0

        private var details: [String: HealthWorkoutDetail] = [:]
        /// Source IDs the reader pretends it cannot represent.
        private var unreadable = Set<String>()

        public func markUnreadable(_ ids: Set<String>) { unreadable = ids }
        public func set(_ detail: HealthWorkoutDetail) { details[detail.sourceID] = detail }

        public init(initial: [EvidenceObservation] = [], details: [HealthWorkoutDetail] = []) {
            self.details = Dictionary(uniqueKeysWithValues: details.map { ($0.sourceID, $0) })
            log = initial.enumerated().map {
                ($0.offset + 1, $0.element.key.family, .add($0.element))
            }
        }

        /// The same walk as "sw5", recorded by a second app.
        public static let twinID = "sw5-route"

        /// Apps and totals for the sample workouts. The second app stores distance but no calories or heart rate.
        public static let sampleDetails: [HealthWorkoutDetail] =
            [
                ("sw0", 290, 149, 172), ("sw1", 402, 121, 148), ("sw2", 118, 104, 126),
                ("sw3", 131, 138, 161), ("sw4", 371, 118, 144), ("sw5", 96, 102, 119),
            ].map {
                HealthWorkoutDetail(
                    sourceID: $0.0, appID: HealthWorkoutDetail.appleWorkoutID,
                    appName: "Apple Workout",
                    activeEnergyKilocalories: $0.1, averageHeartRate: $0.2, maximumHeartRate: $0.3)
            }
            + [
                HealthWorkoutDetail(
                    sourceID: twinID, appID: "com.example.route-recorder",
                    appName: "Route Recorder", distanceMeters: 1_640)
            ]

        /// Three generated weeks ending at `end`: daily resting heart rate and HRV, two Cardio Fitness
        /// estimates and a few workouts, timed in the given zone. For simulator journeys and design work only.
        public static func sampleHistory(endingAt end: Date, zone: TimeZone) throws
            -> [EvidenceObservation]
        {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let today = calendar.startOfDay(for: end)
            func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) throws -> (Date, String) {
                let day = calendar.date(byAdding: .day, value: dayOffset, to: today)!
                let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
                return (date, try EvidenceInstant(date: date).original)
            }
            var records: [EvidenceObservation] = []
            for offset in -20...0 {
                let (morning, stamp) = try at(offset, 7, 30)
                guard morning <= end else { continue }
                // A gentle weekly rhythm with small day-to-day noise; the last three days show a recovery dip.
                let index = Double(offset + 20)
                let noise = [0.0, 0.6, -0.4, 0.2, -0.7, 0.5, -0.1][(offset + 20) % 7]
                let dip = offset > -3
                records.append(
                    try quantity(
                        .restingHeartRate, "rhr\(offset + 20)",
                        value: String(
                            format: "%.0f", 57 + 1.4 * sin(index * 0.9) + noise + (dip ? 2.5 : 0)),
                        at: stamp))
                records.append(
                    try quantity(
                        .hrvSDNN, "hrv\(offset + 20)",
                        value: String(
                            format: "%.1f",
                            44 + 3 * sin(index * 0.6 + 1) + noise * 2 - (dip ? 5 : 0)), at: stamp))
            }
            for (id, offset, value) in [("vo2a", -12, "40.6"), ("vo2b", -3, "41.3")] {
                let (date, stamp) = try at(offset, 18, 40)
                if date <= end {
                    records.append(try quantity(.vo2Max, id, value: value, at: stamp))
                }
            }
            let sessions: [(String, String, WorkoutActivity, Int, Int, TimeInterval)] = [
                ("sw0", "running", .run, -40, 7, 1_800),
                ("sw1", "traditionalStrengthTraining", .strength, -8, 17, 3_920.5),
                ("sw2", "walking", .walk, -5, 18, 1_510),
                ("sw3", "stairClimbing", .stairStepper, -4, 7, 901.5),
                ("sw4", "traditionalStrengthTraining", .strength, -1, 17, 3_605.25),
                ("sw5", "walking", .walk, -1, 19, 1_200),
                (twinID, "walking", .walk, -1, 19, 1_190),
            ]
            for (id, code, activity, offset, hour, seconds) in sessions {
                let (start, startStamp) = try at(offset, hour)
                let finish = start.addingTimeInterval(seconds)
                guard finish <= end else { continue }
                records.append(
                    try workout(
                        id, code: code, activity: activity, start: startStamp,
                        end: try EvidenceInstant(date: finish).original,
                        activeSeconds: String(format: "%.2f", seconds)))
            }
            return records
        }

        public func setMode(_ mode: Mode) { self.mode = mode }

        public func add(_ observation: EvidenceObservation) {
            log.append((log.count + 1, observation.key.family, .add(observation)))
        }

        public func delete(_ family: EvidenceFamily, sourceID: String) {
            log.append((log.count + 1, family, .delete(sourceID)))
        }

        public func changes(for family: EvidenceFamily, since anchor: Data?, limit: Int)
            async throws -> HealthChangeBatch
        {
            reads += 1
            switch mode {
            case .unavailable: throw HealthSourceError.unavailable
            case .failing: throw HealthSourceError.failed("synthetic-reader-error")
            case .normal: break
            }
            let after = try anchor.map(Self.position) ?? 0
            guard after <= log.count else { throw HealthSourceError.invalidAnchor }
            var entries = log.filter { $0.family == family && $0.sequence > after }
            if anchor == nil {
                var deleted = Set<String>()
                for entry in entries {
                    if case .delete(let id) = entry.change { deleted.insert(id) }
                }
                entries = entries.filter { entry in
                    guard case .add(let observation) = entry.change else { return false }
                    return !deleted.contains(observation.key.sourceID)
                }
            }
            let page = Array(entries.prefix(limit))
            var upserts: [EvidenceObservation] = []
            var deletions: [String] = []
            var skipped = 0
            for entry in page {
                switch entry.change {
                case .add(let observation):
                    if unreadable.contains(observation.key.sourceID) {
                        skipped += 1
                    } else {
                        upserts.append(observation)
                    }
                case .delete(let id): deletions.append(id)
                }
            }
            let hasMore = entries.count > page.count
            // Like an anchored query, a complete read returns the store's current position, which can be
            // past the last returned change. A partial read resumes after its last returned change.
            let position = hasMore ? page.last!.sequence : log.count
            return HealthChangeBatch(
                upserts: upserts, deletedSourceIDs: deletions,
                anchor: Self.anchor(position), hasMore: hasMore,
                workoutDetails: upserts.compactMap { details[$0.key.sourceID] }, skipped: skipped)
        }

        private static let magic = Data("PSA1".utf8)

        static func anchor(_ position: Int) -> Data {
            var value = UInt64(position).bigEndian
            return magic + Data(bytes: &value, count: 8)
        }

        static func position(_ anchor: Data) throws -> Int {
            guard anchor.count == 12, anchor.prefix(4) == magic else {
                throw HealthSourceError.invalidAnchor
            }
            let value = anchor.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard value <= UInt64(Int.max) else { throw HealthSourceError.invalidAnchor }
            return Int(value)
        }

        public static let source = try! EvidenceSource(sourceName: "Synthetic Apple Watch")

        public static func workout(
            _ id: String, code: String, activity: WorkoutActivity, start: String, end: String,
            activeSeconds: String?
        ) throws -> EvidenceObservation {
            let timing = try EvidenceWorkout(
                sourceActivityCode: code, mappedActivity: activity,
                start: start, end: end, activeDurationSeconds: activeSeconds)
            return try EvidenceObservation(
                key: EvidenceObjectKey(
                    namespace: syntheticNamespace, family: .workout, sourceID: id),
                occurredAt: timing.start, source: source, payload: .workout(timing))
        }

        public static func quantity(
            _ family: EvidenceFamily, _ id: String, value: String, at instant: String
        ) throws -> EvidenceObservation {
            try EvidenceObservation(
                key: EvidenceObjectKey(namespace: syntheticNamespace, family: family, sourceID: id),
                occurredAt: EvidenceInstant(instant), source: source,
                payload: .quantity(EvidenceQuantity(value: value, unit: family.canonicalUnit)))
        }
    }
#endif
