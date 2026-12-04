import Foundation

// Every Health metric as daily values, ready for Today, Trends and Data health. A read-only
// projection of the metric store, the sleep nights and the evidence ledger.

struct MetricBoard: Sendable {
    let generatedAt: Date
    let today: String
    let timeZone: String
    /// Daily values per metric ID, oldest first. A metric without data is absent.
    let series: [String: [TrendDay]]
    /// Nights with their stages, oldest first.
    let nights: [SleepNight]
    let groups: [MetricGroupStatus]
    /// The highest heart rate in stored workouts. Nil until enough workouts have heart rate.
    let heartPeak: Double?

    var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }
    func days(_ id: String) -> [TrendDay] { series[id] ?? [] }
    func hasData(_ id: String) -> Bool { !(series[id] ?? []).isEmpty }
    func metrics(in group: HealthMetricGroup) -> [HealthMetric] {
        HealthMetricCatalog.group(group).filter { hasData($0.id) }
    }
    var groupsWithData: [HealthMetricGroup] {
        HealthMetricGroup.allCases.filter { !metrics(in: $0).isEmpty }
    }

    func period(_ metric: HealthMetric, _ range: MetricRange) -> MetricPeriod? {
        try? MetricRules.period(
            metric, daily: days(metric.id), range: range, today: today, zone: zone)
    }

    func night(_ day: String) -> SleepNight? { nights.last { $0.day == day } }

    /// The night that ended today, or the one before if today has none yet.
    var lastNight: SleepNight? {
        guard let night = nights.last, let yesterday = DayMath.adding(today, -1),
            night.day >= yesterday
        else { return nil }
        return night
    }
}

extension PersonalJournal {
    /// Every Apple Health workout of the last `HealthMetricEngine.heartDays` days, for heart rate reads.
    func heartWorkouts(namespace: String) throws -> [(sourceID: String, start: Date, end: Date)] {
        let today = SleepEnergyCalendar.dayString(now(), zone: zone())
        let first = try SleepEnergyCalendar.nextDay(today, adding: -HealthMetricEngine.heartDays)
        return try evidence(from: first, through: today).compactMap { record in
            guard record.key.namespace == namespace, case .workout(let workout) = record.payload
            else { return nil }
            return (record.key.sourceID, workout.start.date, workout.end.date)
        }
    }

    private func evidence(from first: String, through last: String) throws -> [EvidenceObservation]
    {
        let zoneID = Self.storedZoneID(zone())
        let window = try EvidenceWindow(
            start: SleepEnergyCalendar.start(of: first, timeZone: zoneID).original,
            end: SleepEnergyCalendar.start(
                of: SleepEnergyCalendar.nextDay(last, adding: 1),
                timeZone: zoneID
            ).original,
            timeZone: zoneID)
        return try training.evidenceSnapshot(in: window).observations.map(\.observation)
    }

    func metricBoard(namespace: String) throws -> MetricBoard {
        let captured = now()
        let timeZone = zone()
        let today = SleepEnergyCalendar.dayString(captured, zone: timeZone)
        let first = try SleepEnergyCalendar.nextDay(
            today, adding: -(HealthMetricEngine.historyDays - 1))
        let records = try evidence(from: first, through: today)
            .filter { $0.key.namespace == namespace && $0.occurredAt.date <= captured }
        let nights = try metrics.nights(namespace: namespace, from: first)
        var series: [String: [TrendDay]] = [:]
        for metric in HealthMetricCatalog.all {
            var samples: [(date: Date, value: Double)] = []
            if case .evidence(let family) = metric.reading {
                samples = records.compactMap { record in
                    guard record.key.family == family, case .quantity(let quantity) = record.payload
                    else { return nil }
                    return (record.occurredAt.date, quantity.value.doubleValue)
                }
            }
            let days =
                metric.isDaily ? try metrics.days(metric.id, namespace: namespace, from: first) : []
            let daily = try MetricRules.daily(
                metric, days: days, nights: nights, evidence: samples, zone: timeZone)
            if !daily.isEmpty { series[metric.id] = daily }
        }
        let peak = try metrics.workoutHeartPeak(namespace: namespace)
        return MetricBoard(
            generatedAt: captured, today: today, timeZone: Self.storedZoneID(timeZone),
            series: series,
            nights: nights,
            groups: try MetricStatus.groups(store: metrics, namespace: namespace, now: captured),
            heartPeak: peak.flatMap { $0.workouts >= HeartZones.minimumWorkouts ? $0.highest : nil }
        )
    }

    func workoutHeart(namespace: String, sourceID: String) throws -> [(minute: Int, value: Double)]
    {
        try metrics.workoutHeart(namespace: namespace, sourceID: sourceID)
    }
}

// MARK: - Words

/// Sentences for cards, rows and the Today summary. They describe the owner's own history and
/// never give a medical reading.
enum MetricInsight {
    static func isNight(_ metric: HealthMetric) -> Bool {
        if case .night = metric.reading { return true }
        return false
    }

    /// When a value was recorded: "Today so far", "Last night", "Yesterday" or a date.
    static func when(_ day: TrendDay, _ metric: HealthMetric, today: String, zone: TimeZone)
        -> String
    {
        if day.day == today {
            return isNight(metric) ? "Last night" : metric.todayIsPartial ? "Today so far" : "Today"
        }
        if !isNight(metric), day.day == DayMath.adding(today, -1) { return "Yesterday" }
        return shortDate(day.date, zone: zone, today: today)
    }

    /// "Dec 5" within the current year, "Dec 5, 2025" otherwise.
    static func shortDate(_ date: Date, zone: TimeZone, today: String) -> String {
        var style = Date.FormatStyle().month(.abbreviated).day()
        if let year = Int(today.prefix(4)) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            if calendar.component(.year, from: date) != year { style = style.year() }
        }
        style.timeZone = zone
        return date.formatted(style)
    }

    /// Few readings and long gaps are normal for these: estimates, workouts and scales.
    static func isSparse(_ metric: HealthMetric) -> Bool {
        metric.chart == .points || metric.expectedDays == nil && !metric.todayIsPartial
    }

    /// The latest value of a comparable metric against the usual range, when the value is recent.
    static func position(_ metric: HealthMetric, _ period: MetricPeriod, today: String)
        -> TrendPosition?
    {
        guard metric.comparable, let baseline = period.baseline, let latest = period.latestComplete,
            let latestDay = DayMath.ordinal(latest.day), let todayN = DayMath.ordinal(today),
            todayN - latestDay <= TrendRules.latestMaximumAgeDays
        else { return nil }
        return TrendRules.position(latest.value, in: baseline)
    }

    static func positionText(_ position: TrendPosition) -> String {
        switch position {
        case .below: "Below your usual range"
        case .within: "Within your usual range"
        case .above: "Above your usual range"
        }
    }

    /// One or two short lines under a card's value.
    static func cardLines(
        _ metric: HealthMetric, week: MetricPeriod, days: [TrendDay], today: String, zone: TimeZone
    ) -> [String] {
        if isSparse(metric) {
            let recent = days.suffix(2)
            guard recent.count == 2, let previous = recent.first else { return ["First reading"] }
            return [
                "Before: " + MetricText.full(previous.value, metric) + " on "
                    + shortDate(previous.date, zone: zone, today: today)
            ]
        }
        var lines: [String] = []
        if let average = week.average {
            lines.append(
                (metric.todayIsPartial ? "Daily average " : "Average ")
                    + MetricText.full(average, metric) + ", last 7 days")
        }
        if let position = position(metric, week, today: today) {
            lines.append(positionText(position))
        } else if let change = week.change {
            lines.append(MetricText.change(change, metric, range: .week))
        }
        return lines
    }

    /// Spoken and written summary of a period in a detail screen.
    static func periodHeadline(_ metric: HealthMetric, _ period: MetricPeriod) -> (
        label: String, value: String
    )? {
        if isSparse(metric) {
            guard let latest = period.latest else { return nil }
            return ("Latest", MetricText.full(latest.value, metric))
        }
        guard let average = period.average else { return nil }
        return (
            metric.todayIsPartial ? "Daily average" : "Average", MetricText.full(average, metric)
        )
    }
}

// MARK: - Today

/// One tile of the Today summary.
struct TodayTile: Identifiable, Sendable {
    let id: String
    let title: String
    let symbol: String
    let group: HealthMetricGroup?
    let value: String
    let lines: [String]
    /// The metric a tap opens.
    let metricID: String?
}

/// Sleep, recovery, movement and the plan, in the order a morning asks about them.
enum TodaySummary {
    /// `planHint` tells where sessions are planned: Week on the iPhone; the Mac copy cannot plan.
    static func tiles(
        board: MetricBoard?, plans: [TrainingPlanItem], now: Date, zone: TimeZone,
        planHint: String = "Plan sessions in Week."
    ) -> [TodayTile] {
        var tiles: [TodayTile] = []
        if let board {
            if let tile = sleep(board) { tiles.append(tile) }
            if let tile = recovery(board) { tiles.append(tile) }
            if let tile = movement(board) { tiles.append(tile) }
        }
        tiles.append(plan(plans, now: now, zone: zone, hint: planHint))
        return tiles
    }

    static func clock(_ date: Date, zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        return date.formatted(style)
    }

    private static func sleep(_ board: MetricBoard) -> TodayTile? {
        guard board.hasData("sleep.asleep") else { return nil }
        guard let night = board.lastNight else {
            return TodayTile(
                id: "sleep", title: "Sleep", symbol: HealthMetricGroup.sleep.symbol, group: .sleep,
                value: "No sleep yet", lines: ["Wear Apple Watch to bed to record it."],
                metricID: "sleep.asleep")
        }
        var lines = [
            clock(night.start, zone: board.zone) + " – " + clock(night.end, zone: board.zone)
        ]
        if let metric = HealthMetricCatalog.metric("sleep.asleep"),
            let week = board.period(metric, .week),
            let position = MetricInsight.position(metric, week, today: board.today)
        {
            lines.append(MetricInsight.positionText(position))
        }
        return TodayTile(
            id: "sleep", title: "Sleep", symbol: HealthMetricGroup.sleep.symbol, group: .sleep,
            value: MetricText.duration(hours: night.asleep / 3_600), lines: lines,
            metricID: "sleep.asleep")
    }

    private static func recovery(_ board: MetricBoard) -> TodayTile? {
        guard let resting = HealthMetricCatalog.metric("heart.resting"),
            let latest = board.days(resting.id).last,
            let todayN = DayMath.ordinal(board.today), let latestN = DayMath.ordinal(latest.day),
            todayN - latestN <= TrendRules.latestMaximumAgeDays
        else { return nil }
        var lines = ["Resting heart rate"]
        if let week = board.period(resting, .week),
            let position = MetricInsight.position(resting, week, today: board.today)
        {
            lines = ["Resting · " + MetricInsight.positionText(position).lowercased()]
        }
        if let hrv = HealthMetricCatalog.metric("heart.variability"),
            let value = board.days(hrv.id).last,
            let valueN = DayMath.ordinal(value.day),
            todayN - valueN <= TrendRules.latestMaximumAgeDays
        {
            lines.append("HRV " + MetricText.full(value.value, hrv))
        }
        return TodayTile(
            id: "recovery", title: "Recovery", symbol: HealthMetricGroup.recovery.symbol,
            group: .recovery,
            value: MetricText.full(latest.value, resting), lines: lines, metricID: resting.id)
    }

    private static func movement(_ board: MetricBoard) -> TodayTile? {
        guard let steps = HealthMetricCatalog.metric("day.steps") else { return nil }
        let todayValue: (String) -> Double? = { id in
            board.days(id).last.flatMap { $0.day == board.today ? $0.value : nil }
        }
        guard board.hasData(steps.id) || board.hasData("day.activeEnergy") else { return nil }
        var lines: [String] = []
        if let energy = HealthMetricCatalog.metric("day.activeEnergy"),
            let value = todayValue(energy.id)
        {
            lines.append(MetricText.full(value, energy) + " active")
        }
        if let exercise = HealthMetricCatalog.metric("day.exercise"),
            let value = todayValue(exercise.id)
        {
            lines.append(MetricText.full(value, exercise) + " of exercise")
        }
        let value = todayValue(steps.id).map { MetricText.full($0, steps) } ?? "No steps yet"
        return TodayTile(
            id: "movement", title: "Movement", symbol: HealthMetricGroup.day.symbol, group: .day,
            value: value,
            lines: lines.isEmpty ? ["Today so far"] : [lines.joined(separator: " · ")],
            metricID: steps.id)
    }

    private static func plan(_ plans: [TrainingPlanItem], now: Date, zone: TimeZone, hint: String)
        -> TodayTile
    {
        let today = SleepEnergyCalendar.dayString(now, zone: zone)
        let todays = plans.filter { item in
            (try? EvidenceInstant(item.session.start).date).map {
                SleepEnergyCalendar.dayString($0, zone: zone) == today
            } ?? false
        }.filter { !$0.isCancelled }
        let open = todays.filter { !$0.isCompleted }
        if let next = open.first, let start = try? EvidenceInstant(next.session.start).date {
            let name = activityTitle(next.session.activity)
            let more = open.count > 1 ? ["and \(open.count - 1) more"] : []
            return TodayTile(
                id: "plan", title: "Plan", symbol: "calendar", group: nil, value: name,
                lines: [(start > now ? "At " : "Planned at ") + clock(start, zone: zone)] + more,
                metricID: nil)
        }
        if !todays.isEmpty {
            return TodayTile(
                id: "plan", title: "Plan", symbol: "calendar", group: nil, value: "Done",
                lines: [
                    todays.map { activityTitle($0.session.activity) }.formatted(.list(type: .and))
                ], metricID: nil)
        }
        return TodayTile(
            id: "plan", title: "Plan", symbol: "calendar", group: nil, value: "Nothing planned",
            lines: [hint], metricID: nil)
    }

    static func activityTitle(_ activity: WorkoutActivity) -> String {
        activity == .stairStepper ? "Stair stepper" : activity.rawValue.capitalized
    }
}

// MARK: - Heart rate zones

/// Five zones as shares of the highest heart rate Pulse has seen in a workout. Pulse does not
/// know the owner's true maximum, so zones describe effort relative to their own workouts.
enum HeartZones {
    static let minimumWorkouts = 3
    /// Lower bound of zones 1 to 5, as a share of the highest heart rate.
    static let bounds: [Double] = [0.5, 0.6, 0.7, 0.8, 0.9]

    /// 1 to 5, or nil below zone 1.
    static func zone(_ value: Double, peak: Double) -> Int? {
        guard peak > 0 else { return nil }
        let share = value / peak
        return bounds.lastIndex { share >= $0 }.map { $0 + 1 }
    }

    /// Minutes in each zone, zone 1 first.
    static func minutes(_ samples: [(minute: Int, value: Double)], peak: Double) -> [Int] {
        var result = Array(repeating: 0, count: bounds.count)
        for sample in samples {
            if let zone = zone(sample.value, peak: peak) { result[zone - 1] += 1 }
        }
        return result
    }

    /// The beats per minute where a zone starts and ends.
    static func range(_ zone: Int, peak: Double) -> (low: Int, high: Int?) {
        let low = Int((bounds[zone - 1] * peak).rounded())
        let high = zone < bounds.count ? Int((bounds[zone] * peak).rounded()) - 1 : nil
        return (low, high)
    }
}
