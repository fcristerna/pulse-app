#if DEBUG
    import Foundation

    /// Generated daily metrics, nights and workout heart rate for Mac checks and simulator journeys.
    /// Never compiled into release builds.
    actor SyntheticMetrics: HealthMetricSource {
        nonisolated let namespace: String
        enum Mode: Sendable { case normal, unavailable, failing(Set<String>) }

        private var mode = Mode.normal
        private var overrides: [String: [MetricDay]] = [:]
        private var pieces: [SleepPiece]?
        private(set) var reads: [(metric: String, from: Date)] = []

        init(namespace: String = SyntheticHealthChanges.syntheticNamespace) {
            self.namespace = namespace
        }

        func setMode(_ mode: Mode) { self.mode = mode }
        /// Replaces the generated days of one metric.
        func set(_ metric: String, _ days: [MetricDay]) { overrides[metric] = days }
        func setSleep(_ pieces: [SleepPiece]) { self.pieces = pieces }

        func days(_ metric: HealthMetric, from first: Date, to last: Date, zone: TimeZone)
            async throws -> [MetricDay]
        {
            reads.append((metric.id, first))
            switch mode {
            case .unavailable: throw HealthSourceError.unavailable
            case .failing(let ids) where ids.contains(metric.id):
                throw HealthSourceError.failed("synthetic-metric-error")
            default: break
            }
            let firstDay = SleepEnergyCalendar.dayString(first, zone: zone),
                lastDay = SleepEnergyCalendar.dayString(last, zone: zone)
            if let values = overrides[metric.id] {
                return values.filter { $0.day >= firstDay && $0.day <= lastDay }
            }
            guard let shape = Self.shapes[metric.id] else { return [] }
            var result: [MetricDay] = []
            var day = firstDay
            var index = 0
            while day <= lastDay {
                let seed = Double(Self.daySeed(day))
                if shape.every <= 1 || Self.daySeed(day) % shape.every == 0 {
                    let wave = sin(seed * 0.45) * shape.swing + cos(seed * 1.7) * shape.swing * 0.35
                    var value = shape.base + wave
                    if day == lastDay, metric.todayIsPartial { value *= 0.45 }
                    let spread = shape.spread
                    result.append(
                        MetricDay(
                            day: day, value: (value * 100).rounded() / 100,
                            minimum: spread.map { value - $0 },
                            maximum: spread.map { value + $0 * 2.4 }))
                }
                day = try SleepEnergyCalendar.nextDay(day)
                index += 1
            }
            return result
        }

        func sleep(from first: Date, to last: Date) async throws -> [SleepPiece] {
            if case .unavailable = mode { throw HealthSourceError.unavailable }
            if let pieces { return pieces.filter { $0.end > first && $0.end <= last } }
            // A Watch night with stages for every day, and an iPhone "in bed" estimate that must not count.
            var result: [SleepPiece] = []
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/Mazatlan")!
            var night = calendar.startOfDay(for: first)
            while night < last {
                let seed = Self.daySeed(
                    SleepEnergyCalendar.dayString(night, zone: calendar.timeZone))
                let bed = night.addingTimeInterval(TimeInterval((23 * 60 + 10 + seed % 50) * 60))
                var cursor = bed
                let cycle: [(SleepStage, Int)] = [
                    (.core, 22), (.deep, 38 - seed % 9), (.core, 30), (.rem, 18 + seed % 7),
                    (.core, 40), (.deep, 20), (.rem, 26), (.awake, 4), (.core, 45),
                    (.rem, 30), (.core, 52), (.rem, 24 + seed % 11), (.core, 30 + seed % 25),
                ]
                for (stage, minutes) in cycle {
                    let end = cursor.addingTimeInterval(TimeInterval(minutes * 60))
                    if end <= last {
                        result.append(
                            SleepPiece(start: cursor, end: end, stage: stage, app: "Apple Watch"))
                    }
                    cursor = end
                }
                if cursor <= last {
                    result.append(
                        SleepPiece(
                            start: bed.addingTimeInterval(-1_200),
                            end: cursor.addingTimeInterval(900), stage: .inBed, app: "iPhone"))
                }
                night = calendar.date(byAdding: .day, value: 1, to: night)!
            }
            return result.filter { $0.end > first }
        }

        func workoutHeart(start: Date, end: Date) async throws -> [(minute: Int, value: Double)] {
            if case .unavailable = mode { throw HealthSourceError.unavailable }
            let minutes = max(1, Int(end.timeIntervalSince(start) / 60))
            return (0..<minutes).map { minute in
                let warm = min(1, Double(minute) / 6)
                let wave = sin(Double(minute) * 0.35) * 14
                return (minute, (92 + warm * 46 + wave).rounded())
            }
        }

        /// Stable per day, so relaunching shows the same values.
        static func daySeed(_ day: String) -> Int {
            day.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 9_973 }
        }

        private struct Shape {
            let base: Double; let swing: Double; var every = 1; var spread: Double? = nil
        }

        private static let shapes: [String: Shape] = [
            "sleep.respiratoryRate": Shape(base: 14.6, swing: 0.6),
            "sleep.oxygen": Shape(base: 96.4, swing: 0.8),
            "heart.walking": Shape(base: 101, swing: 4),
            "heart.range": Shape(base: 74, swing: 4, spread: 18),
            "heart.recovery": Shape(base: 27, swing: 4, every: 4),
            "day.steps": Shape(base: 8_400, swing: 2_600),
            "day.distance": Shape(base: 6.1, swing: 1.9),
            "day.activeEnergy": Shape(base: 520, swing: 140),
            "day.restingEnergy": Shape(base: 1_720, swing: 25),
            "day.exercise": Shape(base: 38, swing: 18),
            "day.stand": Shape(base: 11, swing: 2),
            "day.flights": Shape(base: 9, swing: 5),
            "workout.effort": Shape(base: 6.2, swing: 1.4, every: 3),
            "workout.runningSpeed": Shape(base: 10.4, swing: 0.6, every: 9),
            "workout.runningPower": Shape(base: 248, swing: 12, every: 9),
            "workout.stride": Shape(base: 1.08, swing: 0.04, every: 9),
            "walk.speed": Shape(base: 5.1, swing: 0.25),
            "walk.step": Shape(base: 72, swing: 2),
            "walk.asymmetry": Shape(base: 2.4, swing: 1.1, every: 2),
            "walk.steadiness": Shape(base: 96, swing: 1, every: 7),
            "walk.stairsUp": Shape(base: 0.42, swing: 0.04, every: 3),
            "body.weight": Shape(base: 78.4, swing: 0.6, every: 3),
            "sound.environment": Shape(base: 68, swing: 5),
            "light.daylight": Shape(base: 46, swing: 26),
        ]
    }
#endif
