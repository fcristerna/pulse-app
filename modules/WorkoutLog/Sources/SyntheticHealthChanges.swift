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

        public init() {}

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
            for entry in page {
                switch entry.change {
                case .add(let observation): upserts.append(observation)
                case .delete(let id): deletions.append(id)
                }
            }
            let hasMore = entries.count > page.count
            // Like an anchored query, a complete read returns the store's current position, which can be
            // past the last returned change. A partial read resumes after its last returned change.
            let position = hasMore ? page.last!.sequence : log.count
            return HealthChangeBatch(
                upserts: upserts, deletedSourceIDs: deletions,
                anchor: Self.anchor(position), hasMore: hasMore)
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
