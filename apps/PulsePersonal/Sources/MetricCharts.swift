import Charts
import SwiftUI
import UIKit

// One chart system for every Health metric. Colors were checked for contrast
// and color blindness against the list surfaces #FFFFFF and #1C1C1E (December 3, 2026).

enum MetricPalette {
    /// One color per group. Adjacent groups pass the colorblind and normal-vision checks in both modes.
    static func group(_ group: HealthMetricGroup) -> Color {
        switch group {
        case .sleep: dynamic(light: 0x6250D6, dark: 0x9085E9)
        case .recovery: dynamic(light: 0xE34948, dark: 0xE66767)
        case .day: dynamic(light: 0x2A78D6, dark: 0x3987E5)
        case .workout: dynamic(light: 0x1BAF7A, dark: 0x199E70)
        case .movement: dynamic(light: 0xF47230, dark: 0xE76624)
        case .body: dynamic(light: 0x00B894, dark: 0x00A888)
        case .surroundings: dynamic(light: 0xEDA100, dark: 0xC98500)
        }
    }

    /// Asleep stages are one blue ramp, darker as sleep gets deeper; awake is orange.
    static func stage(_ stage: SleepStage) -> Color {
        switch stage {
        case .awake: dynamic(light: 0xF47230, dark: 0xE76624)
        case .rem: dynamic(light: 0x84B9F3, dark: 0x9DC8F7)
        case .core, .asleep, .inBed: dynamic(light: 0x257DE0, dark: 0x338CED)
        case .deep: dynamic(light: 0x0F4A96, dark: 0x1757AC)
        }
    }

    /// Heart rate zones 1 to 5: one red ramp, stronger with effort.
    static func zone(_ zone: Int) -> Color {
        let light: [UInt32] = [0xF19A9A, 0xEA6D6D, 0xE34948, 0xB8302F, 0x8A1F1F]
        let dark: [UInt32] = [0x9E2828, 0xC43A39, 0xE66767, 0xEE9393, 0xF6C0C0]
        return dynamic(light: light[zone - 1], dark: dark[zone - 1])
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            })
    }
}

extension SleepStage {
    var title: String {
        switch self {
        case .awake: "Awake"
        case .rem: "REM"
        case .core: "Core"
        case .deep: "Deep"
        case .asleep: "Asleep"
        case .inBed: "In bed"
        }
    }
}

/// Where a day or a bucket sits on a time axis.
enum MetricAxis {
    static func start(_ day: String, _ clock: NoonClock) -> Date {
        (clock.noon(day) ?? Date()).addingTimeInterval(-12 * 3_600)
    }
    static func end(_ day: String, _ clock: NoonClock) -> Date {
        (clock.noon(day) ?? Date()).addingTimeInterval(12 * 3_600)
    }

    /// The bar for a bucket's whole week or month, inset so neighbors keep a visible gap. The
    /// default leaves bars at 55 % of their slot, as the interface rules ask.
    static func bar(
        _ first: String, _ last: String, _ size: MetricBucketSize, _ clock: NoonClock,
        inset: Double = 0.225
    ) -> (Date, Date) {
        let slot = size.slot(first, last)
        let start = self.start(slot.first, clock), end = self.end(slot.last, clock)
        let pad = end.timeIntervalSince(start) * inset
        return (start.addingTimeInterval(pad), end.addingTimeInterval(-pad))
    }

    /// From the start of the first bucket's week or month to the end of the last one's, so the
    /// current week or month keeps its full slot.
    static func domain(_ period: MetricPeriod, _ clock: NoonClock) -> ClosedRange<Date> {
        let size = period.range.bucket
        let first =
            period.buckets.first.map { size.slot($0.firstDay, $0.lastDay).first } ?? period.firstDay
        let last =
            period.buckets.last.map { size.slot($0.firstDay, $0.lastDay).last } ?? period.lastDay
        return start(first, clock)...end(last, clock)
    }

    /// A value range padded around the data, so small differences stay visible.
    static func padded(_ values: [Double], minimumSpan: Double) -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let span = max(high - low, minimumSpan)
        let middle = (low + high) / 2
        return (middle - span * 0.65)...(middle + span * 0.65)
    }

    static func minimumSpan(_ metric: HealthMetric, _ values: [Double]) -> Double {
        let mean = values.isEmpty ? 0 : abs(values.reduce(0, +) / Double(values.count))
        return max(mean * 0.08, 4 * pow(10, -Double(metric.digits)))
    }
}

/// Axis labels that read the metric's own units: clock times, hours or plain numbers.
struct MetricAxes: ViewModifier {
    let metric: HealthMetric
    let range: MetricRange
    let compact: Bool
    /// Clock times plotted as negative hours, so the evening sits at the top.
    var reversedClock = false
    /// Gridline values; automatic when nil.
    var yValues: [Double]? = nil

    func body(content: Content) -> some View {
        if compact {
            content.chartXAxis(.hidden).chartYAxis(.hidden)
        } else {
            content
                .chartYAxis {
                    if let yValues {
                        AxisMarks(position: .trailing, values: yValues) { value in grid(value) }
                    } else {
                        AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                            value in grid(value)
                        }
                    }
                }
                .chartXAxis {
                    switch range {
                    case .week:
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                        }
                    case .month:
                        AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                            AxisValueLabel(format: .dateTime.day())
                        }
                    case .halfYear:
                        // Centered on the first of each month, so the current month's label fits.
                        AxisMarks(values: .stride(by: .month)) { _ in
                            AxisValueLabel(format: .dateTime.month(.abbreviated), anchor: .top)
                        }
                    case .year:
                        // The year ends with the whole current month, so every label sits in its month.
                        AxisMarks(values: .stride(by: .month)) { _ in
                            AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                        }
                    }
                }
        }
    }

    @AxisMarkBuilder
    private func grid(_ value: AxisValue) -> some AxisMark {
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(PulseTheme.rule)
        AxisValueLabel {
            if let number = value.as(Double.self) { Text(label(number)) }
        }
    }

    private func label(_ number: Double) -> String {
        switch metric.unit {
        case "time": MetricText.clock(reversedClock ? -number : number)
        case "h": number.formatted(.number.precision(.fractionLength(0...1))) + " h"
        default:
            number.formatted(
                .number.notation(.compactName).precision(.fractionLength(0...max(metric.digits, 1)))
            )
        }
    }
}

// MARK: - Chart

/// The chart that fits the metric: bars for totals, a line for averages, points for sparse
/// estimates, a range for heart rate, stages and a schedule for sleep.
struct MetricChart: View {
    let metric: HealthMetric
    let board: MetricBoard
    let period: MetricPeriod
    var compact = false
    @Binding var selection: Date?

    var body: some View {
        Group {
            switch metric.chart {
            case .sleepStages:
                SleepStageChart(
                    board: board, period: period, compact: compact, selection: $selection)
            case .sleepTimes:
                SleepScheduleChart(
                    board: board, range: period.range, compact: compact, selection: $selection)
            default:
                ValueChart(metric: metric, period: period, compact: compact, selection: $selection)
            }
        }
        .environment(\.timeZone, board.zone)
    }
}

/// Buckets with a value, nearest to a touched date.
private func nearest(_ buckets: [MetricBucket], to date: Date) -> MetricBucket? {
    buckets.filter { $0.value != nil }.min {
        abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
    }
}

struct ValueChart: View {
    let metric: HealthMetric
    let period: MetricPeriod
    let compact: Bool
    @Binding var selection: Date?
    @Environment(\.timeZone) private var zone

    private var color: Color { MetricPalette.group(metric.group) }

    var body: some View {
        let clock = NoonClock(zone)
        let buckets = period.buckets.filter { $0.value != nil }
        let selected = compact ? nil : selection.flatMap { nearest(period.buckets, to: $0) }
        Chart {
            if !compact, metric.chart == .line || metric.chart == .points,
                let baseline = period.baseline
            {
                band(baseline, MetricAxis.domain(period, clock))
            }
            ForEach(buckets) { bucket in
                marks(
                    bucket, clock: clock,
                    dimmed: bucket.isPartial || (selected != nil && selected?.id != bucket.id))
            }
            if compact, metric.chart == .line, let last = buckets.last, let value = last.value {
                PointMark(x: .value("Date", last.date), y: .value(metric.title, value))
                    .foregroundStyle(color).symbolSize(30)
            }
            if !compact, metric.chart == .bars, let average = period.average {
                RuleMark(y: .value("Average", average))
                    .foregroundStyle(PulseTheme.muted.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let selected, let value = selected.value {
                callout(selected, value)
            }
        }
        .chartXScale(domain: MetricAxis.domain(period, clock))
        .modifier(ValueScale(metric: metric, period: period, compact: compact))
        .modifier(MetricAxes(metric: metric, range: period.range, compact: compact))
        .modifier(Selecting(enabled: !compact, selection: $selection))
    }

    private func band(_ baseline: TrendBaseline, _ domain: ClosedRange<Date>) -> some ChartContent {
        RectangleMark(
            xStart: .value("Start", domain.lowerBound), xEnd: .value("End", domain.upperBound),
            yStart: .value("Usual low", baseline.low), yEnd: .value("Usual high", baseline.high)
        )
        .foregroundStyle(color.opacity(0.12))
    }

    private func callout(_ bucket: MetricBucket, _ value: Double) -> some ChartContent {
        RuleMark(x: .value("Selected", bucket.date)).foregroundStyle(PulseTheme.muted.opacity(0.4))
            .annotation(
                position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
            ) {
                ChartCallout(
                    value: MetricText.full(value, metric),
                    detail: MetricChartText.bucket(bucket, period.range, metric, zone: zone))
            }
    }

    @ChartContentBuilder
    private func marks(_ bucket: MetricBucket, clock: NoonClock, dimmed: Bool) -> some ChartContent
    {
        let value = bucket.value ?? 0
        switch metric.chart {
        case .bars:
            barMark(bucket, value, clock: clock, dimmed: dimmed)
        case .range:
            rangeMark(bucket, value, clock: clock, dimmed: dimmed)
        case .points:
            PointMark(x: .value("Date", bucket.date), y: .value(metric.title, value))
                .foregroundStyle(color.opacity(dimmed ? 0.45 : 1)).symbolSize(compact ? 22 : 48)
        default:
            lineMark(bucket, value, dimmed: dimmed)
        }
    }

    private func barMark(_ bucket: MetricBucket, _ value: Double, clock: NoonClock, dimmed: Bool)
        -> some ChartContent
    {
        let bar = MetricAxis.bar(bucket.firstDay, bucket.lastDay, period.range.bucket, clock)
        let radius: CGFloat = compact ? 2 : 4
        return RectangleMark(
            xStart: .value("Start", bar.0), xEnd: .value("End", bar.1),
            yStart: .value("Zero", 0), yEnd: .value(metric.title, value)
        )
        .foregroundStyle(color.opacity(dimmed ? 0.4 : 1))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
    }

    @ChartContentBuilder
    private func rangeMark(_ bucket: MetricBucket, _ value: Double, clock: NoonClock, dimmed: Bool)
        -> some ChartContent
    {
        let bar = MetricAxis.bar(
            bucket.firstDay, bucket.lastDay, period.range.bucket, clock, inset: 0.3)
        RectangleMark(
            xStart: .value("Start", bar.0), xEnd: .value("End", bar.1),
            yStart: .value("Lowest", bucket.low ?? value),
            yEnd: .value("Highest", bucket.high ?? value)
        )
        .foregroundStyle(color.opacity(dimmed ? 0.18 : 0.35))
        .clipShape(Capsule())
        PointMark(x: .value("Date", bucket.date), y: .value(metric.title, value))
            .foregroundStyle(color.opacity(dimmed ? 0.5 : 1)).symbolSize(compact ? 14 : 34)
    }

    @ChartContentBuilder
    private func lineMark(_ bucket: MetricBucket, _ value: Double, dimmed: Bool)
        -> some ChartContent
    {
        LineMark(x: .value("Date", bucket.date), y: .value(metric.title, value))
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if !compact {
            PointMark(x: .value("Date", bucket.date), y: .value(metric.title, value))
                .foregroundStyle(color.opacity(dimmed ? 0.45 : 1)).symbolSize(20)
        }
    }
}

/// Totals start at zero; measurements zoom in around their values and the usual range.
private struct ValueScale: ViewModifier {
    let metric: HealthMetric
    let period: MetricPeriod
    let compact: Bool

    func body(content: Content) -> some View {
        if metric.chart == .bars {
            content
        } else {
            // The usual range is drawn only in detail, so only there does it widen the scale.
            let values =
                period.buckets.flatMap { [$0.value, $0.low, $0.high].compactMap { $0 } }
                + (compact ? [] : [period.baseline?.low, period.baseline?.high].compactMap { $0 })
            content.chartYScale(
                domain: MetricAxis.padded(
                    values, minimumSpan: MetricAxis.minimumSpan(metric, values)))
        }
    }
}

private struct Selecting: ViewModifier {
    let enabled: Bool
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        if enabled { content.chartXSelection(value: $selection) } else { content }
    }
}

struct ChartCallout: View {
    let value: String
    let detail: String

    var body: some View {
        VStack(spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(PulseTheme.ink)
            Text(detail).font(.caption).foregroundStyle(PulseTheme.muted)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).strokeBorder(
                PulseTheme.rule.opacity(0.6), lineWidth: 0.5))
    }
}

enum MetricChartText {
    /// "Dec 3", "Week of Nov 24" or "November".
    static func bucket(
        _ bucket: MetricBucket, _ range: MetricRange, _ metric: HealthMetric, zone: TimeZone
    ) -> String {
        let date = NoonClock(zone).noon(bucket.firstDay) ?? bucket.date
        var day = Date.FormatStyle().month(.abbreviated).day()
        day.timeZone = zone
        var month = Date.FormatStyle().month(.wide).year()
        month.timeZone = zone
        var text: String
        switch range.bucket {
        case .day: text = date.formatted(day)
        case .week: text = "Week of " + date.formatted(day)
        case .month: text = date.formatted(month)
        }
        if bucket.isPartial {
            text += metric.todayIsPartial && range.bucket == .day ? " · so far" : " · in progress"
        } else if range.bucket != .day, bucket.daysWithData > 0 {
            text += " · average"
        }
        return text
    }
}

// MARK: - Sleep

/// Nights as stacked stages (deep at the base) for a week or a month; average time asleep per
/// week or month for longer ranges.
struct SleepStageChart: View {
    let board: MetricBoard
    let period: MetricPeriod
    let compact: Bool
    @Binding var selection: Date?

    private struct Piece: Identifiable {
        let id: String
        let day: String
        let stage: SleepStage
        let low: Double
        let high: Double
        let staged: Bool
    }

    static let stack: [SleepStage] = [.deep, .core, .rem, .awake]

    var body: some View {
        if period.range.bucket == .day {
            nightly
        } else if let metric = HealthMetricCatalog.metric("sleep.asleep") {
            ValueChart(metric: metric, period: period, compact: compact, selection: $selection)
        }
    }

    private var nights: [SleepNight] {
        board.nights.filter { $0.day >= period.firstDay && $0.day <= period.lastDay }
    }

    private var nightly: some View {
        let clock = NoonClock(board.zone)
        let pieces = stacked(gap: compact ? 0 : 0.06)
        let selectedDay =
            compact
            ? nil
            : selection.flatMap { date in
                nights.min {
                    abs((clock.noon($0.day) ?? date).timeIntervalSince(date))
                        < abs((clock.noon($1.day) ?? date).timeIntervalSince(date))
                }?.day
            }
        return Chart {
            ForEach(pieces) { piece in
                pieceMark(
                    piece, clock: clock, faded: selectedDay != nil && selectedDay != piece.day)
            }
            if let selectedDay, let night = board.night(selectedDay),
                let noon = clock.noon(selectedDay)
            {
                callout(night, noon)
            }
        }
        .chartXScale(domain: MetricAxis.domain(period, clock))
        .modifier(
            MetricAxes(
                metric: HealthMetricCatalog.metric("sleep.asleep")!, range: period.range,
                compact: compact)
        )
        .modifier(Selecting(enabled: !compact, selection: $selection))
    }

    private func pieceMark(_ piece: Piece, clock: NoonClock, faded: Bool) -> some ChartContent {
        let bar = MetricAxis.bar(piece.day, piece.day, .day, clock)
        let opacity = (piece.staged ? 1 : 0.55) * (faded ? 0.4 : 1)
        return RectangleMark(
            xStart: .value("Start", bar.0), xEnd: .value("End", bar.1),
            yStart: .value("From", piece.low), yEnd: .value("To", piece.high)
        )
        .foregroundStyle(MetricPalette.stage(piece.stage).opacity(opacity))
    }

    private func callout(_ night: SleepNight, _ noon: Date) -> some ChartContent {
        var style = Date.FormatStyle().month(.abbreviated).day()
        style.timeZone = board.zone
        return RuleMark(x: .value("Selected", noon)).foregroundStyle(PulseTheme.muted.opacity(0.4))
            .annotation(
                position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
            ) {
                ChartCallout(
                    value: MetricText.duration(hours: night.asleep / 3_600),
                    detail: noon.formatted(style))
            }
    }

    /// Manual stacking in hours, deep first, with a small surface gap between stages.
    private func stacked(gap: Double) -> [Piece] {
        nights.flatMap { night -> [Piece] in
            guard night.hasStages else {
                return [
                    Piece(
                        id: night.day, day: night.day, stage: .asleep, low: 0,
                        high: night.asleep / 3_600, staged: false)
                ]
            }
            let hours: [SleepStage: Double] = [
                .deep: (night.deep ?? 0) / 3_600, .core: (night.core ?? 0) / 3_600,
                .rem: (night.rem ?? 0) / 3_600, .awake: night.awake / 3_600,
            ]
            var floor = 0.0
            let present = Self.stack.filter { (hours[$0] ?? 0) > 0 }
            return present.enumerated().map { index, stage in
                let height = hours[stage] ?? 0
                let low = floor + (index == 0 ? 0 : gap / 2)
                let high = max(low, floor + height - (index == present.count - 1 ? 0 : gap / 2))
                floor += height
                return Piece(
                    id: night.day + stage.rawValue, day: night.day, stage: stage, low: low,
                    high: high, staged: true)
            }
        }
    }
}

/// When sleep started and ended: one bar per night from falling asleep to waking, evening at the top.
struct SleepScheduleChart: View {
    let board: MetricBoard
    let range: MetricRange
    let compact: Bool
    @Binding var selection: Date?

    private struct Span: Identifiable {
        let id: String
        let first: String
        let last: String
        let date: Date
        let bed: Double
        let wake: Double
        let partial: Bool
    }

    var body: some View {
        if let bedtime = HealthMetricCatalog.metric("sleep.bedtime"),
            let period = board.period(bedtime, range)
        {
            chart(bedtime, period)
        }
    }

    /// Times are plotted as negative hours after 18:00, so evening is at the top and morning below.
    private func chart(_ bedtime: HealthMetric, _ period: MetricPeriod) -> some View {
        let clock = NoonClock(board.zone)
        let spans = self.spans
        let selected =
            compact
            ? nil
            : selection.flatMap { date in
                spans.min {
                    abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                }
            }
        let scale = Self.scale(
            bed: spans.map(\.bed).min() ?? 5, wake: spans.map(\.wake).max() ?? 13)
        return Chart {
            ForEach(spans) { span in
                spanMark(span, clock: clock, faded: selected != nil && selected?.id != span.id)
            }
            if let selected { callout(selected, clock: clock) }
        }
        .chartXScale(domain: MetricAxis.domain(period, clock))
        .chartYScale(domain: scale.domain)
        .modifier(
            MetricAxes(
                metric: bedtime, range: range, compact: compact, reversedClock: true,
                yValues: scale.marks)
        )
        .modifier(Selecting(enabled: !compact, selection: $selection))
    }

    /// Whole hours around the earliest bedtime and the latest wake time, a gridline every hour or
    /// two, with the first and last gridline on the edges of the plot.
    static func scale(bed: Double, wake: Double) -> (domain: ClosedRange<Double>, marks: [Double]) {
        let top = (bed - 0.25).rounded(.down)
        var bottom = (wake + 0.25).rounded(.up)
        let step: Double = bottom - top > 5 ? 2 : 1
        if step == 2, Int(bottom - top) % 2 == 1 { bottom += 1 }
        return (-bottom...(-top), Array(stride(from: -top, through: -bottom, by: -step)))
    }

    private func spanMark(_ span: Span, clock: NoonClock, faded: Bool) -> some ChartContent {
        let bar = MetricAxis.bar(
            span.first, span.last, range.bucket, clock, inset: range.bucket == .day ? 0.3 : 0.25)
        let opacity = (span.partial ? 0.55 : 1) * (faded ? 0.4 : 1)
        return RectangleMark(
            xStart: .value("Start", bar.0), xEnd: .value("End", bar.1),
            yStart: .value("Asleep", -span.bed), yEnd: .value("Awake", -span.wake)
        )
        .foregroundStyle(MetricPalette.group(.sleep).opacity(opacity))
        .clipShape(Capsule())
    }

    private func callout(_ span: Span, clock: NoonClock) -> some ChartContent {
        RuleMark(x: .value("Selected", span.date)).foregroundStyle(PulseTheme.muted.opacity(0.4))
            .annotation(
                position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
            ) {
                ChartCallout(
                    value: MetricText.clock(span.bed) + " – " + MetricText.clock(span.wake),
                    detail: detail(span, clock))
            }
    }

    private func detail(_ span: Span, _ clock: NoonClock) -> String {
        let date = clock.noon(span.first) ?? span.date
        var day = Date.FormatStyle().month(.abbreviated).day()
        day.timeZone = board.zone
        var month = Date.FormatStyle().month(.wide)
        month.timeZone = board.zone
        switch range.bucket {
        case .day: return date.formatted(day)
        case .week: return "Average, week of " + date.formatted(day)
        case .month: return "Average, " + date.formatted(month)
        }
    }

    /// Nights for a week or month; average bedtime and wake time per week or month otherwise.
    private var spans: [Span] {
        guard let bedtime = HealthMetricCatalog.metric("sleep.bedtime"),
            let wake = HealthMetricCatalog.metric("sleep.wake"),
            let beds = board.period(bedtime, range), let wakes = board.period(wake, range)
        else { return [] }
        return zip(beds.buckets, wakes.buckets).compactMap { bed, up in
            guard let start = bed.value, let end = up.value else { return nil }
            return Span(
                id: bed.id, first: bed.firstDay, last: bed.lastDay, date: bed.date, bed: start,
                wake: end, partial: bed.isPartial)
        }
    }
}

/// One night from falling asleep to waking, a row per stage.
struct SleepTimeline: View {
    let night: SleepNight
    let zone: TimeZone

    var body: some View {
        let rows: [SleepStage] =
            night.hasStages ? [.awake, .rem, .core, .deep] : [.awake, .asleep]
        let segments = night.segments.filter {
            $0.end > night.start && $0.start < night.end && rows.contains($0.stage)
        }
        Chart {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                RectangleMark(
                    xStart: .value("Start", max(segment.start, night.start)),
                    xEnd: .value("End", min(segment.end, night.end)),
                    y: .value("Stage", segment.stage.title), height: .ratio(0.7)
                )
                .foregroundStyle(MetricPalette.stage(segment.stage))
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
        }
        .chartXScale(domain: night.start...night.end)
        .chartYScale(domain: rows.map(\.title))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(PulseTheme.rule)
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .chartYAxis { AxisMarks(position: .leading) { _ in AxisValueLabel() } }
        .environment(\.timeZone, zone)
    }
}

/// Minutes and share of each stage, as a legend that also carries the numbers.
struct SleepStageLegend: View {
    let night: SleepNight

    var body: some View {
        let total = max(night.asleep + night.awake, 1)
        let rows: [(SleepStage, TimeInterval)] =
            night.hasStages
            ? [
                (.awake, night.awake), (.rem, night.rem ?? 0), (.core, night.core ?? 0),
                (.deep, night.deep ?? 0),
            ]
            : [(.awake, night.awake), (.asleep, night.asleep)]
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { stage, seconds in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(MetricPalette.stage(stage)).frame(
                        width: 10, height: 10)
                    Text(stage.title).font(.subheadline)
                    Spacer()
                    Text(MetricText.duration(hours: seconds / 3_600)).font(
                        .subheadline.monospacedDigit())
                    Text((seconds / total).formatted(.percent.precision(.fractionLength(0))))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(PulseTheme.muted)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Workout heart rate

struct WorkoutHeartChart: View {
    let minutes: [(minute: Int, value: Double)]
    let peak: Double?

    var body: some View {
        let color = MetricPalette.group(.recovery)
        Chart {
            if let peak {
                ForEach(1...HeartZones.bounds.count, id: \.self) { zone in
                    let range = HeartZones.range(zone, peak: peak)
                    RectangleMark(
                        yStart: .value("Zone start", Double(range.low)),
                        yEnd: .value(
                            "Zone end",
                            Double(range.high.map { $0 + 1 } ?? Int(peak.rounded()) + 10))
                    )
                    .foregroundStyle(MetricPalette.zone(zone).opacity(0.10))
                }
            }
            ForEach(minutes, id: \.minute) { point in
                LineMark(x: .value("Minute", point.minute), y: .value("Heart rate", point.value))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .chartYScale(domain: MetricAxis.padded(minutes.map(\.value), minimumSpan: 30))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel { if let minute = value.as(Int.self) { Text("\(minute) min") } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(PulseTheme.rule)
                AxisValueLabel()
            }
        }
    }
}

/// Minutes in each zone as horizontal bars, with the bpm range named next to each.
struct HeartZoneBars: View {
    let minutes: [Int]
    let peak: Double

    var body: some View {
        let longest = max(minutes.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(minutes.enumerated()).reversed(), id: \.offset) { index, value in
                let zone = index + 1
                let range = HeartZones.range(zone, peak: peak)
                HStack(spacing: 10) {
                    Text("Zone \(zone)").font(.subheadline.weight(.medium)).frame(
                        minWidth: 58, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 3).fill(MetricPalette.zone(zone))
                            .frame(
                                width: max(
                                    value > 0 ? 4 : 0,
                                    proxy.size.width * Double(value) / Double(longest)))
                    }
                    .frame(height: 12)
                    Text("\(value) min").font(.subheadline.monospacedDigit()).frame(
                        minWidth: 52, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "Zone \(zone), \(range.low)" + (range.high.map { " to \($0)" } ?? " and above")
                        + " bpm: \(value) minutes")
                Text("\(range.low)" + (range.high.map { "–\($0)" } ?? "+") + " bpm")
                    .font(.caption).foregroundStyle(PulseTheme.muted).accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Audio Graphs

/// Gives VoiceOver users the chart's title, summary, axes and values as an Audio Graph.
struct MetricDescriptor: AXChartDescriptorRepresentable {
    let title: String
    let summary: String
    let unit: String
    let points: [(Date, Double)]

    func makeChartDescriptor() -> AXChartDescriptor {
        let dates = points.map(\.0), values = points.map(\.1)
        let start = dates.min() ?? Date(), end = dates.max() ?? start
        let low = values.min() ?? 0, high = values.max() ?? 1
        let xAxis = AXNumericDataAxisDescriptor(
            title: "Date",
            range: start
                .timeIntervalSince1970...max(
                    end.timeIntervalSince1970, start.timeIntervalSince1970 + 1),
            gridlinePositions: []
        ) { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) }
        let yAxis = AXNumericDataAxisDescriptor(
            title: unit, range: low...max(high, low + 1), gridlinePositions: []
        ) {
            $0.formatted(.number.precision(.fractionLength(0...1))) + " " + unit
        }
        let series = AXDataSeriesDescriptor(
            name: title, isContinuous: true,
            dataPoints: points.map {
                AXDataPoint(x: $0.0.timeIntervalSince1970, y: $0.1)
            })
        return AXChartDescriptor(
            title: title, summary: summary, xAxis: xAxis, yAxis: yAxis, additionalAxes: [],
            series: [series])
    }
}
