import Foundation

// Trends: one read-only projection of the journal and the Health evidence ledger.
// The projection never writes.

/// One local day's value for a metric.
struct TrendDay: Equatable, Sendable {
    let day: String
    /// Local noon of `day`, so charts place each day in the middle of its slot.
    let date: Date
    let value: Double
    /// Number of samples averaged into `value`.
    let samples: Int
    /// Lowest and highest single reading of the day, for metrics read as daily averages.
    var low: Double? = nil
    var high: Double? = nil
}

/// The owner's usual range for a metric: the interquartile range of daily values before the latest day.
struct TrendBaseline: Equatable, Sendable {
    let median: Double
    let low: Double
    let high: Double
    let days: Int
}

enum TrendPosition: String, Sendable { case below, within, above }

/// A recovery metric read from Apple Health and compared with its own baseline.
struct RecoveryTrend: Sendable {
    let family: EvidenceFamily
    /// Daily values in the chart window, oldest first. Days without a reading are absent.
    let days: [TrendDay]
    let latest: TrendDay?
    /// Nil while fewer than `TrendRules.baselineMinimumDays` daily values precede the latest day.
    let baseline: TrendBaseline?
    let baselineDaysAvailable: Int
    /// Nil when there is no baseline or the latest reading is older than `TrendRules.latestMaximumAgeDays`.
    let position: TrendPosition?
    let latestIsRecent: Bool
}

/// Owner-confirmed training minutes in one Monday-to-Sunday week.
struct TrainingWeek: Equatable, Sendable {
    let startDay: String
    let start: Date
    let minutes: [TrainingGroup: Double]
    let sessions: Int
    /// Confirmed sessions without a known duration; counted as sessions, never as minutes.
    let sessionsWithoutDuration: Int
    var totalMinutes: Double { minutes.values.reduce(0, +) }
}

/// Activity groups for training volume, in their fixed chart order.
enum TrainingGroup: String, CaseIterable, Sendable {
    case strength, cardio, hybrid, sport

    init(_ activity: WorkoutActivity) {
        switch activity {
        case .strength: self = .strength
        case .walk, .run, .stairStepper: self = .cardio
        case .hybrid: self = .hybrid
        case .soccer, .other: self = .sport
        }
    }

    var title: String {
        switch self {
        case .strength: "Strength"
        case .cardio: "Cardio"
        case .hybrid: "Hybrid"
        case .sport: "Sport & other"
        }
    }
}

struct PlanProgress: Equatable, Sendable {
    let planned: Int
    let completed: Int
    let cancelled: Int
    /// Ended without a linked workout and not cancelled.
    let missed: Int
    let upcoming: Int
}

struct EnergyTrend: Sendable {
    /// Check-ins in the chart window, oldest first.
    let days: [TrendDay]
    let thisWeekAverage: Double?
    let thisWeekCount: Int
    let previousWeekAverage: Double?
    let previousWeekCount: Int
}

struct FitnessTrend: Sendable {
    /// Cardio Fitness estimates in the last year, oldest first, one per sample.
    let estimates: [TrendDay]
    var latest: TrendDay? { estimates.last }
    var previous: TrendDay? { estimates.dropLast().last }
}

struct TrendsDashboard: Sendable {
    let generatedAt: Date
    let today: String
    let timeZone: String
    let restingHeartRate: RecoveryTrend
    let heartRateVariability: RecoveryTrend
    let fitness: FitnessTrend
    let energy: EnergyTrend
    /// Oldest first; the last element is the current week.
    let weeks: [TrainingWeek]
    let plan: PlanProgress
    let pendingReviews: Int
    let health: [HealthFeedStatus]
}

enum TrendRules {
    /// Days shown in recovery and energy charts, including today.
    static let chartDays = 28
    /// Days before the latest reading used for the usual range.
    static let baselineDays = 28
    static let baselineMinimumDays = 10
    /// A latest reading older than this is shown but not compared.
    static let latestMaximumAgeDays = 2
    static let trainingWeeks = 6
    static let fitnessDays = 365

    /// Linear interpolation between closest ranks (the common "type 7" definition).
    static func quantile(_ sorted: [Double], _ p: Double) -> Double {
        precondition(!sorted.isEmpty && (0...1).contains(p))
        let rank = p * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down)), upper = Int(rank.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (rank - Double(lower))
    }

    static func baseline(_ values: [Double]) -> TrendBaseline? {
        guard values.count >= baselineMinimumDays else { return nil }
        let sorted = values.sorted()
        return TrendBaseline(
            median: quantile(sorted, 0.5), low: quantile(sorted, 0.25),
            high: quantile(sorted, 0.75), days: values.count)
    }

    static func position(_ value: Double, in baseline: TrendBaseline) -> TrendPosition {
        value < baseline.low ? .below : value > baseline.high ? .above : .within
    }
}

extension PersonalJournal {
    func trends(namespace: String) throws -> TrendsDashboard {
        let captured = now()
        let timeZone = zone()
        let today = SleepEnergyCalendar.dayString(captured, zone: timeZone)
        let zoneID = Self.storedZoneID(timeZone)

        // Health evidence for the last year, split into local days.
        let yearStart = try SleepEnergyCalendar.nextDay(today, adding: -TrendRules.fitnessDays)
        let window = try EvidenceWindow(
            start: SleepEnergyCalendar.start(of: yearStart, timeZone: zoneID).original,
            end: SleepEnergyCalendar.start(
                of: SleepEnergyCalendar.nextDay(today, adding: 1),
                timeZone: zoneID
            ).original,
            timeZone: zoneID)
        let records = try training.evidenceSnapshot(in: window).observations.map(\.observation)
            .filter { $0.key.namespace == namespace && $0.occurredAt.date <= captured }
        func samples(_ family: EvidenceFamily) -> [(date: Date, value: Double)] {
            records.compactMap { record in
                guard record.key.family == family, case .quantity(let quantity) = record.payload
                else { return nil }
                return (record.occurredAt.date, quantity.value.doubleValue)
            }
        }

        let resting = try recoveryTrend(
            .restingHeartRate, samples(.restingHeartRate), today: today, zone: timeZone)
        let variability = try recoveryTrend(
            .hrvSDNN, samples(.hrvSDNN), today: today, zone: timeZone)
        let fitness = FitnessTrend(
            estimates: samples(.vo2Max).sorted { $0.date < $1.date }.map { sample in
                let day = SleepEnergyCalendar.dayString(sample.date, zone: timeZone)
                return TrendDay(day: day, date: sample.date, value: sample.value, samples: 1)
            })

        // Training weeks and the current week's plan, from the same projection as the Week tab.
        var weeks: [TrainingWeek] = []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var plan = PlanProgress(planned: 0, completed: 0, cancelled: 0, missed: 0, upcoming: 0)
        for offset in stride(from: -(TrendRules.trainingWeeks - 1), through: 0, by: 1) {
            guard let anchor = calendar.date(byAdding: .day, value: 7 * offset, to: captured) else {
                continue
            }
            let week = try self.week(containing: anchor)
            var minutes: [TrainingGroup: Double] = [:]
            var unknown = 0
            for workout in week.workouts {
                let kind = TrainingGroup(workout.revision.activity)
                if let seconds = workout.evidenceTiming?.durationSeconds.flatMap(Double.init) {
                    minutes[kind, default: 0] += seconds / 60
                } else if let whole = workout.revision.durationMinutes {
                    minutes[kind, default: 0] += Double(whole)
                } else {
                    unknown += 1
                }
            }
            let start = try SleepEnergyCalendar.start(of: week.window.startDay, timeZone: zoneID)
                .date
            weeks.append(
                TrainingWeek(
                    startDay: week.window.startDay, start: start, minutes: minutes,
                    sessions: week.workouts.count, sessionsWithoutDuration: unknown))
            if offset == 0 {
                var completed = 0, cancelled = 0, missed = 0, upcoming = 0
                for item in week.plans {
                    if item.isCompleted {
                        completed += 1
                    } else if item.isCancelled {
                        cancelled += 1
                    } else if let end = try? EvidenceInstant(item.session.end).date, end <= captured
                    {
                        missed += 1
                    } else {
                        upcoming += 1
                    }
                }
                plan = PlanProgress(
                    planned: week.plans.count, completed: completed, cancelled: cancelled,
                    missed: missed, upcoming: upcoming)
            }
        }

        // Morning energy for the chart window and the two most recent weeks.
        let firstDay = try SleepEnergyCalendar.nextDay(today, adding: -(TrendRules.chartDays - 1))
        let mornings = try self.mornings(fromDay: firstDay, throughDay: today)
        let energyDays = try mornings.map { record in
            TrendDay(
                day: record.entry.morningDay,
                date: try SleepEnergyCalendar.start(of: record.entry.morningDay, timeZone: zoneID)
                    .date.addingTimeInterval(12 * 3_600),
                value: Double(record.entry.energy), samples: 1)
        }
        let monday = weeks.last?.startDay ?? today
        let previousMonday = try SleepEnergyCalendar.nextDay(monday, adding: -7)
        func average(_ days: [TrendDay]) -> Double? {
            days.isEmpty ? nil : days.map(\.value).reduce(0, +) / Double(days.count)
        }
        let thisWeek = energyDays.filter { $0.day >= monday }
        let previousWeek = energyDays.filter { $0.day >= previousMonday && $0.day < monday }
        let energy = EnergyTrend(
            days: energyDays, thisWeekAverage: average(thisWeek), thisWeekCount: thisWeek.count,
            previousWeekAverage: average(previousWeek), previousWeekCount: previousWeek.count)

        return TrendsDashboard(
            generatedAt: captured, today: today, timeZone: zoneID,
            restingHeartRate: resting, heartRateVariability: variability, fitness: fitness,
            energy: energy, weeks: weeks, plan: plan,
            pendingReviews: try healthReviewQueue().count,
            health: try healthStatus(namespace: namespace))
    }

    /// Daily means in the local zone, the usual range from the days before the latest one, and the
    /// latest day's position against it.
    private func recoveryTrend(
        _ family: EvidenceFamily, _ samples: [(date: Date, value: Double)],
        today: String, zone: TimeZone
    ) throws -> RecoveryTrend {
        var byDay: [String: [Double]] = [:]
        for sample in samples {
            byDay[SleepEnergyCalendar.dayString(sample.date, zone: zone), default: []].append(
                sample.value)
        }
        let zoneID = Self.storedZoneID(zone)
        let all = try byDay.keys.sorted().map { day in
            TrendDay(
                day: day,
                date: try SleepEnergyCalendar.start(of: day, timeZone: zoneID).date
                    .addingTimeInterval(12 * 3_600),
                value: byDay[day]!.reduce(0, +) / Double(byDay[day]!.count),
                samples: byDay[day]!.count)
        }
        let chartStart = try SleepEnergyCalendar.nextDay(today, adding: -(TrendRules.chartDays - 1))
        let latest = all.last
        var baselineValues: [Double] = []
        if let latest {
            let from = try SleepEnergyCalendar.nextDay(latest.day, adding: -TrendRules.baselineDays)
            baselineValues = all.filter { $0.day >= from && $0.day < latest.day }.map(\.value)
        }
        let baseline = TrendRules.baseline(baselineValues)
        let recent =
            try latest.map {
                $0.day
                    >= (try SleepEnergyCalendar.nextDay(
                        today, adding: -TrendRules.latestMaximumAgeDays))
            } ?? false
        let position = (recent ? baseline : nil).flatMap { range in
            latest.map { TrendRules.position($0.value, in: range) }
        }
        return RecoveryTrend(
            family: family, days: all.filter { $0.day >= chartStart }, latest: latest,
            baseline: baseline, baselineDaysAvailable: baselineValues.count,
            position: position, latestIsRecent: recent)
    }
}
