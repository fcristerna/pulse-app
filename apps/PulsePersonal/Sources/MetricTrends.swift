import Foundation

// Periods, averages and comparisons for every metric.

enum MetricRange: String, CaseIterable, Identifiable, Sendable {
    case week = "W", month = "M", halfYear = "6M", year = "Y"
    var id: String { rawValue }

    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .halfYear: 182
        case .year: 365
        }
    }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .halfYear: "6 months"
        case .year: "Year"
        }
    }

    /// The comparison period, for sentences: "8 min more than the 7 days before".
    var before: String {
        switch self {
        case .week: "the 7 days before"
        case .month: "the 30 days before"
        case .halfYear: "the 6 months before"
        case .year: "the year before"
        }
    }

    /// The period itself, for sentences: "Average over the last 7 days".
    var span: String {
        switch self {
        case .week: "the last 7 days"
        case .month: "the last 30 days"
        case .halfYear: "the last 6 months"
        case .year: "the last year"
        }
    }

    /// Long periods are drawn per week or per month so the chart stays readable.
    var bucket: MetricBucketSize {
        switch self {
        case .week, .month: .day
        case .halfYear: .week
        case .year: .month
        }
    }
}

enum MetricBucketSize: Sendable {
    case day, week, month

    /// The whole Monday week or calendar month a bucket belongs to, so a partial first or last
    /// bucket is drawn at full width.
    func slot(_ firstDay: String, _ lastDay: String) -> (first: String, last: String) {
        guard let first = DayMath.ordinal(firstDay) else { return (firstDay, lastDay) }
        switch self {
        case .day:
            return (firstDay, lastDay)
        case .week:
            let monday = first - DayMath.weekday(first)
            return (DayMath.day(monday), DayMath.day(monday + 6))
        case .month:
            let p = DayMath.parts(first)
            return (
                DayMath.day(DayMath.ordinal(year: p.year, month: p.month, day: 1)),
                DayMath.day(DayMath.monthEnd(first))
            )
        }
    }
}

/// One mark on a chart: a day, a week or a month.
struct MetricBucket: Equatable, Identifiable, Sendable {
    var id: String { firstDay }
    let firstDay: String
    let lastDay: String
    /// Local noon of the bucket's middle day, so marks sit in the middle of their slot.
    let date: Date
    /// Average of the daily values. Nil when no day has data.
    let value: Double?
    /// Lowest and highest daily value in the bucket.
    let minimum: Double?
    let maximum: Double?
    /// Lowest and highest single reading, for range charts such as heart rate.
    let low: Double?
    let high: Double?
    let daysWithData: Int
    /// Today's value can still grow.
    let isPartial: Bool
}

/// A metric over one range, with the period before it for comparison.
struct MetricPeriod: Sendable {
    let metric: HealthMetric
    let range: MetricRange
    let firstDay: String
    let lastDay: String
    let buckets: [MetricBucket]
    /// Mean of complete days with data.
    let average: Double?
    let previousAverage: Double?
    let daysWithData: Int
    let daysInPeriod: Int
    let highest: TrendDay?
    let lowest: TrendDay?
    let latest: TrendDay?
    /// The latest day that is not today's partial total.
    let latestComplete: TrendDay?
    /// The usual range from the 28 days before the latest complete day, for comparable metrics.
    let baseline: TrendBaseline?

    /// Only when both periods have data on at least half of their days.
    var change: Double? {
        guard let average, let previousAverage, daysWithData * 2 >= daysInPeriod,
            previousDays * 2 >= daysInPeriod
        else { return nil }
        return average - previousAverage
    }
    let previousDays: Int
}

enum MetricRules {
    /// Daily values for any metric, oldest first, whatever store it lives in.
    static func daily(
        _ metric: HealthMetric, days: [MetricDay], nights: [SleepNight],
        evidence: [(date: Date, value: Double)], zone: TimeZone
    ) throws -> [TrendDay] {
        let clock = NoonClock(zone)
        func noon(_ day: String) throws -> Date {
            guard let date = clock.noon(day) else {
                throw WorkoutError("invalid-metric-day", "A metric day is not a calendar date.")
            }
            return date
        }
        switch metric.reading {
        case .sum, .average, .latest, .hours:
            return try days.map {
                TrendDay(
                    day: $0.day, date: try noon($0.day), value: $0.value, samples: 1,
                    low: $0.minimum, high: $0.maximum)
            }
        case .evidence:
            var byDay: [String: [Double]] = [:]
            for sample in evidence {
                byDay[SleepEnergyCalendar.dayString(sample.date, zone: zone), default: []].append(
                    sample.value)
            }
            return try byDay.keys.sorted().map { day in
                let values = byDay[day]!
                return TrendDay(
                    day: day, date: try noon(day),
                    value: values.reduce(0, +) / Double(values.count), samples: values.count)
            }
        case .night(let field):
            return try nights.compactMap { night in
                let value: Double?
                switch field {
                case .asleep: value = night.asleep / 3_600
                case .deep: value = night.deep.map { $0 / 3_600 }
                case .rem: value = night.rem.map { $0 / 3_600 }
                case .core: value = night.core.map { $0 / 3_600 }
                case .awake: value = night.awake / 60
                case .bedtime: value = clockHours(night.start, zone: zone)
                case .wake: value = clockHours(night.end, zone: zone)
                }
                return try value.map {
                    TrendDay(day: night.day, date: try noon(night.day), value: $0, samples: 1)
                }
            }
        }
    }

    /// Hours after 18:00 the day before, so 23:30 is 5.5 and 07:00 is 13. Averages of bedtimes then
    /// stay correct across midnight.
    static func clockHours(_ date: Date, zone: TimeZone) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hours = Double(parts.hour!) + Double(parts.minute!) / 60 + Double(parts.second!) / 3_600
        return (hours - Double(SleepNights.dayStartsAtHour) + 24).truncatingRemainder(
            dividingBy: 24)
    }

    static func period(
        _ metric: HealthMetric, daily: [TrendDay], range: MetricRange, today: String,
        zone: TimeZone
    ) throws -> MetricPeriod {
        guard let last = DayMath.ordinal(today) else {
            throw WorkoutError("invalid-metric-day", "Today is not a calendar date.")
        }
        let first = last - (range.days - 1), previousFirst = first - range.days
        let clock = NoonClock(zone)
        var byDay: [Int: TrendDay] = [:]
        for day in daily {
            if let n = DayMath.ordinal(day.day), n >= previousFirst, n <= last { byDay[n] = day }
        }
        func complete(_ day: TrendDay) -> Bool { !(metric.todayIsPartial && day.day == today) }
        let inPeriod = (first...last).compactMap { byDay[$0] }
        let counted = inPeriod.filter(complete)
        let previous = (previousFirst..<first).compactMap { byDay[$0] }
        func mean(_ days: [TrendDay]) -> Double? {
            days.isEmpty ? nil : days.map(\.value).reduce(0, +) / Double(days.count)
        }

        // Buckets: every day, or calendar weeks starting Monday, or calendar months.
        var buckets: [MetricBucket] = []
        var cursor = first
        while cursor <= last {
            var end = cursor
            switch range.bucket {
            case .day: break
            case .week: end = cursor + 6 - DayMath.weekday(cursor)
            case .month: end = DayMath.monthEnd(cursor)
            }
            end = min(end, last)
            let values = (cursor...end).compactMap { byDay[$0] }
            let countable = values.filter(complete)
            let shown = countable.isEmpty ? values : countable
            let middle = DayMath.day(cursor + (end - cursor) / 2)
            buckets.append(
                MetricBucket(
                    firstDay: DayMath.day(cursor), lastDay: DayMath.day(end),
                    date: clock.noon(middle) ?? Date(timeIntervalSince1970: 0),
                    value: mean(shown), minimum: shown.map(\.value).min(),
                    maximum: shown.map(\.value).max(),
                    low: shown.map { $0.low ?? $0.value }.min(),
                    high: shown.map { $0.high ?? $0.value }.max(),
                    daysWithData: countable.count, isPartial: countable.count < values.count))
            cursor = end + 1
        }

        // Usual range: the 28 days before the latest complete day.
        var baseline: TrendBaseline?
        let latestComplete = daily.last(where: complete)
        if metric.comparable, let latest = latestComplete,
            let latestDay = DayMath.ordinal(latest.day)
        {
            let from = latestDay - TrendRules.baselineDays
            baseline = TrendRules.baseline(
                daily.filter { day in
                    guard let n = DayMath.ordinal(day.day) else { return false }
                    return n >= from && n < latestDay
                }.map(\.value))
        }
        return MetricPeriod(
            metric: metric, range: range, firstDay: DayMath.day(first), lastDay: today,
            buckets: buckets,
            average: mean(counted), previousAverage: mean(previous), daysWithData: counted.count,
            daysInPeriod: range.days - (metric.todayIsPartial ? 1 : 0),
            highest: counted.max { $0.value < $1.value },
            lowest: counted.min { $0.value < $1.value },
            latest: daily.last, latestComplete: latestComplete, baseline: baseline,
            previousDays: previous.count)
    }

    static func daysBetween(_ first: String, _ last: String) throws -> Int {
        guard let a = DayMath.ordinal(first), let b = DayMath.ordinal(last) else {
            throw WorkoutError("invalid-metric-day", "A metric day is not a calendar date.")
        }
        return b - a
    }
}

/// Civil-day arithmetic on "yyyy-MM-dd" text without a calendar, for loops over years of days.
/// Ordinal 0 is 1970-01-01. Algorithm: H. Hinnant, "chrono-compatible low-level date algorithms".
enum DayMath {
    static func ordinal(_ day: String) -> Int? {
        let u = Array(day.utf8)
        guard u.count == 10, u[4] == 45, u[7] == 45 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let digit = Int(u[index]) - 48
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
            (1...12).contains(month), day >= 1, day <= length(year: year, month: month)
        else { return nil }
        return ordinal(year: year, month: month, day: day)
    }

    static func ordinal(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    static func parts(_ ordinal: Int) -> (year: Int, month: Int, day: Int) {
        let z = ordinal + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    static func day(_ ordinal: Int) -> String {
        let p = parts(ordinal)
        return String(format: "%04d-%02d-%02d", p.year, p.month, p.day)
    }

    static func adding(_ day: String, _ days: Int) -> String? {
        ordinal(day).map { self.day($0 + days) }
    }

    /// Monday is 0 and Sunday 6. January 1, 1970 was a Thursday.
    static func weekday(_ ordinal: Int) -> Int { ((ordinal % 7) + 10) % 7 }

    /// The last day of the ordinal's month.
    static func monthEnd(_ ordinal: Int) -> Int {
        let p = parts(ordinal)
        return self.ordinal(year: p.year, month: p.month, day: length(year: p.year, month: p.month))
    }

    static func length(year: Int, month: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}

/// Local noon of a day, where every chart places that day's mark. Noon never falls in a
/// daylight-saving gap.
struct NoonClock {
    private let calendar: Calendar

    init(_ zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
    }

    func noon(_ day: String) -> Date? {
        guard let n = DayMath.ordinal(day) else { return nil }
        let p = DayMath.parts(n)
        return calendar.date(
            from: DateComponents(year: p.year, month: p.month, day: p.day, hour: 12))
    }
}

/// Text for values, so every screen formats a metric the same way.
enum MetricText {
    static func value(_ value: Double, _ metric: HealthMetric) -> String {
        if metric.unit == "time" { return clock(value) }
        if metric.unit == "h" { return duration(hours: value) }
        return value.formatted(.number.precision(.fractionLength(metric.digits)))
    }

    /// The number and its unit, e.g. "7 h 20 min", "8,412 steps" or "23:40".
    static func full(_ value: Double, _ metric: HealthMetric) -> String {
        switch metric.unit {
        case "time", "h": self.value(value, metric)
        default: self.value(value, metric) + " " + metric.unit
        }
    }

    static func duration(hours: Double) -> String {
        let minutes = Int((hours * 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    /// Clock time from hours after 18:00.
    static func clock(_ hoursAfterSix: Double) -> String {
        let minutes =
            Int(((hoursAfterSix + Double(SleepNights.dayStartsAtHour)) * 60).rounded()) % (24 * 60)
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    static func change(_ change: Double, _ metric: HealthMetric, range: MetricRange? = nil)
        -> String
    {
        let before = range?.before ?? "the period before"
        let size: String
        switch metric.unit {
        case "time", "h": size = duration(hours: abs(change))
        default:
            size =
                abs(change).formatted(.number.precision(.fractionLength(metric.digits))) + " "
                + metric.unit
        }
        if abs(change) < pow(10, -Double(metric.digits)) / 2 { return "Same as " + before }
        let direction: String
        switch metric.reading {
        case .night(.bedtime), .night(.wake): direction = change > 0 ? "later" : "earlier"
        case .sum, .hours, .night: direction = change > 0 ? "more" : "less"
        default: direction = change > 0 ? "higher" : "lower"
        }
        return size + " " + direction + " than " + before
    }
}
