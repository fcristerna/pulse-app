import Charts
import SwiftUI
import UIKit

// Trends tab.

/// Chart colors validated for the Pulse paper and dark surfaces (contrast and color-blindness check, November 29, 2026).
enum TrendsPalette {
    static let restingHeartRate = dynamic(light: 0xE34948, dark: 0xE66767)
    static let heartRateVariability = dynamic(light: 0x6250D6, dark: 0x9085E9)
    /// Shared by Cardio Fitness and cardio training on purpose: both describe aerobic work.
    static let cardio = dynamic(light: 0x1BAF7A, dark: 0x199E70)
    /// Owner-reported energy is Pulse's own record, so it uses the Pulse ink.
    static let energy = PulseTheme.ink

    static func group(_ group: TrainingGroup) -> Color {
        switch group {
        case .strength: dynamic(light: 0x2A78D6, dark: 0x3987E5)
        case .cardio: cardio
        case .hybrid: dynamic(light: 0xEDA100, dark: 0xC98500)
        case .sport: dynamic(light: 0xE87BA4, dark: 0xD55181)
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            })
    }
}

// MARK: - Text

private enum TrendText {
    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// "Dec 5" within the current year, "Dec 5, 2025" otherwise.
    static func day(_ date: Date, zone: TimeZone, reference: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var style =
            calendar.component(.year, from: date) == calendar.component(.year, from: reference)
            ? Date.FormatStyle().month(.abbreviated).day()
            : Date.FormatStyle().month(.abbreviated).day().year()
        style.timeZone = zone
        return date.formatted(style)
    }

    // Card sentences add what the large value does not already say.

    static func recoveryCard(_ trend: RecoveryTrend, unit: String, digits: Int, zone: TimeZone)
        -> String
    {
        guard let latest = trend.latest else {
            return "No readings yet. Apple Health records it while the watch is worn."
        }
        guard trend.latestIsRecent else {
            return
                "Last reading on \(day(latest.date, zone: zone)). Newer readings appear when the watch is worn."
        }
        guard let baseline = trend.baseline, let position = trend.position else {
            return
                "Building your usual range: \(trend.baselineDaysAvailable) of \(TrendRules.baselineMinimumDays) days."
        }
        let words =
            switch position {
            case .below: "Below"
            case .within: "Within"
            case .above: "Above"
            }
        return "\(words) your usual range of \(range(baseline, digits: digits)) \(unit)."
    }

    static func trainingCard(_ week: TrainingWeek?, plan: PlanProgress) -> String {
        var parts: [String] = []
        if let week {
            parts.append(
                week.sessions == 0
                    ? "No confirmed workouts yet"
                    : "\(week.sessions) \(week.sessions == 1 ? "session" : "sessions")")
            if week.sessionsWithoutDuration > 0 {
                parts.append("\(week.sessionsWithoutDuration) without a duration")
            }
        }
        if plan.planned > 0 {
            parts.append("\(plan.completed) of \(plan.planned) planned sessions done")
        }
        return parts.joined(separator: " · ")
    }

    static func energyCard(_ trend: EnergyTrend) -> String {
        guard trend.thisWeekAverage != nil else {
            return trend.days.isEmpty
                ? "No morning check-ins in the last four weeks." : "No check-ins yet this week."
        }
        var text =
            "From \(trend.thisWeekCount) \(trend.thisWeekCount == 1 ? "check-in" : "check-ins")"
        if let previous = trend.previousWeekAverage {
            text += "; \(number(previous, digits: 1)) the week before"
        }
        return text + "."
    }

    static func fitnessCard(_ trend: FitnessTrend, zone: TimeZone) -> String {
        guard let latest = trend.latest else {
            return "No estimates in the last year. Apple Health needs outdoor walks, runs or hikes."
        }
        var text = day(latest.date, zone: zone)
        if let previous = trend.previous {
            text +=
                " · previous \(number(previous.value, digits: 1)) on \(day(previous.date, zone: zone))"
        }
        return text
    }

    static func range(_ baseline: TrendBaseline, digits: Int) -> String {
        number(baseline.low, digits: digits) + "–" + number(baseline.high, digits: digits)
    }

    static func recovery(_ trend: RecoveryTrend, unit: String, digits: Int, zone: TimeZone)
        -> String
    {
        guard let latest = trend.latest else {
            return "No readings yet. Apple Health records it while the watch is worn."
        }
        let value = number(latest.value, digits: digits) + " " + unit
        guard trend.latestIsRecent else {
            return
                "Latest reading: \(value) on \(day(latest.date, zone: zone)). Newer readings appear when the watch is worn."
        }
        guard let baseline = trend.baseline, let position = trend.position else {
            return
                "\(value). Building your usual range: \(trend.baselineDaysAvailable) of \(TrendRules.baselineMinimumDays) days."
        }
        let words =
            switch position {
            case .below: "below"
            case .within: "within"
            case .above: "above"
            }
        return "\(value), \(words) your usual range of \(range(baseline, digits: digits)) \(unit)."
    }

    static func training(_ week: TrainingWeek?, plan: PlanProgress) -> String {
        guard let week else { return "No training data yet." }
        var text =
            week.sessions == 0
            ? "No confirmed workouts this week"
            : "\(number(week.totalMinutes, digits: 0)) min in \(week.sessions) \(week.sessions == 1 ? "session" : "sessions") this week"
        if week.sessionsWithoutDuration > 0 {
            text += " (\(week.sessionsWithoutDuration) without a duration)"
        }
        if plan.planned > 0 {
            text += ". \(plan.completed) of \(plan.planned) planned sessions done"
        }
        return text + "."
    }

    static func energy(_ trend: EnergyTrend) -> String {
        guard let average = trend.thisWeekAverage else {
            return trend.days.isEmpty
                ? "No morning check-ins in the last four weeks." : "No check-ins yet this week."
        }
        var text =
            "Average \(number(average, digits: 1)) of 5 this week from \(trend.thisWeekCount) \(trend.thisWeekCount == 1 ? "check-in" : "check-ins")"
        if let previous = trend.previousWeekAverage {
            text += "; \(number(previous, digits: 1)) the week before"
        }
        return text + "."
    }

    static func fitness(_ trend: FitnessTrend, zone: TimeZone) -> String {
        guard let latest = trend.latest else {
            return "No estimates in the last year. Apple Health needs outdoor walks, runs or hikes."
        }
        var text =
            "Latest \(number(latest.value, digits: 1)) mL/kg/min on \(day(latest.date, zone: zone))"
        if let previous = trend.previous {
            text += "; \(number(previous.value, digits: 1)) on \(day(previous.date, zone: zone))"
        }
        return text + "."
    }
}

// MARK: - Tab

struct PersonalTrendsView: View {
    @ObservedObject var model: PersonalModel

    var body: some View {
        if let trends = model.trends {
            let zone = TimeZone(identifier: trends.timeZone) ?? .current
            Section { TrendsStatusRow(model: model, trends: trends) }
            Section {
                NavigationLink {
                    RecoveryDetail(
                        trend: trends.restingHeartRate, title: "Resting heart rate", unit: "bpm",
                        digits: 0, color: TrendsPalette.restingHeartRate, zone: zone)
                } label: {
                    RecoveryCard(
                        trend: trends.restingHeartRate, title: "Resting heart rate",
                        symbol: "heart.fill",
                        unit: "bpm", digits: 0, color: TrendsPalette.restingHeartRate, zone: zone)
                }.accessibilityIdentifier("personal.trends.restingHeartRate")
                NavigationLink {
                    RecoveryDetail(
                        trend: trends.heartRateVariability, title: "Heart rate variability",
                        unit: "ms",
                        digits: 0, color: TrendsPalette.heartRateVariability, zone: zone)
                } label: {
                    RecoveryCard(
                        trend: trends.heartRateVariability, title: "Heart rate variability",
                        symbol: "waveform.path.ecg",
                        unit: "ms", digits: 0, color: TrendsPalette.heartRateVariability, zone: zone
                    )
                }.accessibilityIdentifier("personal.trends.hrv")
            } header: {
                Text("Recovery")
            } footer: {
                Text(
                    "Your usual range is the middle half of your daily values over the previous four weeks. It describes your own history, not a health assessment."
                )
                .foregroundStyle(PulseTheme.muted)
            }
            Section("Training") {
                NavigationLink {
                    TrainingDetail(weeks: trends.weeks, plan: trends.plan, zone: zone)
                } label: {
                    TrainingCard(weeks: trends.weeks, plan: trends.plan, zone: zone)
                }.accessibilityIdentifier("personal.trends.training")
            }
            Section("Energy and fitness") {
                NavigationLink {
                    EnergyDetail(trend: trends.energy, zone: zone)
                } label: {
                    EnergyCard(trend: trends.energy, zone: zone)
                }.accessibilityIdentifier("personal.trends.energy")
                NavigationLink {
                    FitnessDetail(trend: trends.fitness, zone: zone)
                } label: {
                    FitnessCard(trend: trends.fitness, zone: zone)
                }.accessibilityIdentifier("personal.trends.fitness")
            }
        } else {
            Text("Trends appear once Pulse has data.").foregroundStyle(PulseTheme.muted)
        }
    }
}

private struct TrendsStatusRow: View {
    @ObservedObject var model: PersonalModel
    let trends: TrendsDashboard

    var body: some View {
        let attention = trends.health.filter { HealthTone($0) >= .warning }.count
        let tone: HealthTone = attention > 0 ? .warning : model.healthConnected ? .good : .neutral
        NavigationLink {
            PersonalHealthView(model: model)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: tone.symbol).foregroundStyle(tone.color).font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        attention > 0
                            ? (attention == 1
                                ? "1 Health metric needs attention"
                                : "\(attention) Health metrics need attention")
                            : trends.health.contains { $0.state == .catchingUp }
                                ? "Reading your Health history"
                                : model.healthConnected
                                    ? "Health data up to date" : "Apple Health not connected"
                    )
                    .font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }.accessibilityIdentifier("personal.trends.status")
    }

    private var detail: String {
        var parts: [String] = []
        if let synced = trends.health.compactMap(\.lastSuccess).max() {
            let seconds = trends.generatedAt.timeIntervalSince(synced)
            parts.append(
                seconds < 60
                    ? "Synced just now"
                    : "Synced "
                        + RelativeDateTimeFormatter().localizedString(
                            for: synced, relativeTo: trends.generatedAt))
        }
        if trends.pendingReviews > 0 {
            parts.append(
                trends.pendingReviews == 1
                    ? "1 workout to review" : "\(trends.pendingReviews) workouts to review")
        }
        return parts.isEmpty ? "Open Data health" : parts.joined(separator: " · ")
    }
}

// MARK: - Cards

/// Card anatomy shared by every Trends card: colored symbol and name, one summary sentence,
/// a large value when there is one, and a small preview chart.
private struct TrendCard<Preview: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let summary: String
    let value: String?
    let unit: String
    @ViewBuilder let preview: Preview

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The symbol carries the metric color; the name stays in ink so it is readable on every card.
            Label {
                Text(title).foregroundStyle(PulseTheme.ink)
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            .font(.subheadline.weight(.semibold))
            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(.title, design: .rounded, weight: .semibold))
                    Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(PulseTheme.muted)
                }
            }
            Text(summary).font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
            preview.accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct RecoveryCard: View {
    let trend: RecoveryTrend
    let title: String
    let symbol: String
    let unit: String
    let digits: Int
    let color: Color
    let zone: TimeZone

    var body: some View {
        TrendCard(
            title: title, symbol: symbol, color: color,
            summary: TrendText.recoveryCard(trend, unit: unit, digits: digits, zone: zone),
            value: trend.latest.map { TrendText.number($0.value, digits: digits) }, unit: unit
        ) {
            RecoveryChart(trend: trend, color: color, detailed: false, selection: .constant(nil))
                .frame(height: 72)
        }
    }
}

private struct TrainingCard: View {
    let weeks: [TrainingWeek]
    let plan: PlanProgress
    let zone: TimeZone

    var body: some View {
        TrendCard(
            title: "Training volume", symbol: "figure.strengthtraining.traditional",
            color: PulseTheme.ink,
            summary: TrendText.trainingCard(weeks.last, plan: plan),
            value: weeks.last.map { TrendText.number($0.totalMinutes, digits: 0) },
            unit: "min this week"
        ) {
            VStack(alignment: .leading, spacing: 6) {
                TrainingChart(
                    weeks: weeks, zone: zone, plotHeight: 52, detailed: false,
                    selection: .constant(nil)
                ).frame(height: 52)
                TrainingLegend(weeks: weeks)
            }
        }
    }
}

private struct EnergyCard: View {
    let trend: EnergyTrend
    let zone: TimeZone

    var body: some View {
        TrendCard(
            title: "Morning energy", symbol: "sun.max.fill", color: PulseTheme.ink,
            summary: TrendText.energyCard(trend),
            value: trend.thisWeekAverage.map { TrendText.number($0, digits: 1) },
            unit: "of 5 this week"
        ) {
            EnergyChart(trend: trend, detailed: false, selection: .constant(nil)).frame(height: 72)
        }
    }
}

private struct FitnessCard: View {
    let trend: FitnessTrend
    let zone: TimeZone

    var body: some View {
        TrendCard(
            title: "Cardio Fitness", symbol: "lungs.fill", color: TrendsPalette.cardio,
            summary: TrendText.fitnessCard(trend, zone: zone),
            value: trend.latest.map { TrendText.number($0.value, digits: 1) }, unit: "mL/kg/min"
        ) {
            FitnessChart(trend: trend, detailed: false, selection: .constant(nil)).frame(height: 72)
        }
    }
}

// MARK: - Charts

/// A dynamic value range padded around the data and the usual range, so differences stay visible.
private func paddedDomain(_ values: [Double], minimumSpan: Double) -> ClosedRange<Double> {
    guard let low = values.min(), let high = values.max() else { return 0...1 }
    let span = max(high - low, minimumSpan)
    let middle = (low + high) / 2
    return (middle - span * 0.65)...(middle + span * 0.65)
}

private struct RecoveryChart: View {
    let trend: RecoveryTrend
    let color: Color
    let detailed: Bool
    @Binding var selection: Date?

    var body: some View {
        let values =
            trend.days.map(\.value) + [trend.baseline?.low, trend.baseline?.high].compactMap { $0 }
        Chart {
            if let baseline = trend.baseline, let first = trend.days.first?.date,
                let last = trend.days.last?.date
            {
                RectangleMark(
                    xStart: .value("Start", first.addingTimeInterval(-43_200)),
                    xEnd: .value("End", last.addingTimeInterval(43_200)),
                    yStart: .value("Usual low", baseline.low),
                    yEnd: .value("Usual high", baseline.high)
                )
                .foregroundStyle(color.opacity(0.12))
            }
            ForEach(trend.days, id: \.day) { day in
                LineMark(x: .value("Day", day.date), y: .value("Value", day.value))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if detailed {
                    PointMark(x: .value("Day", day.date), y: .value("Value", day.value))
                        .foregroundStyle(color).symbolSize(18)
                }
            }
            if let latest = trend.days.last {
                PointMark(x: .value("Day", latest.date), y: .value("Value", latest.value))
                    .foregroundStyle(color).symbolSize(detailed ? 70 : 50)
            }
            if detailed, let selection, let day = nearest(trend.days, to: selection) {
                RuleMark(x: .value("Selected", day.date)).foregroundStyle(.secondary.opacity(0.5))
                PointMark(x: .value("Day", day.date), y: .value("Value", day.value))
                    .foregroundStyle(color).symbolSize(70)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        SelectionLabel(
                            value: TrendText.number(day.value, digits: 0), date: day.date)
                    }
            }
        }
        .chartYScale(domain: paddedDomain(values, minimumSpan: 6))
        .modifier(TrendAxes(detailed: detailed))
        .modifier(Scrubbing(detailed: detailed, selection: $selection))
    }
}

private struct TrainingChart: View {
    let weeks: [TrainingWeek]
    let zone: TimeZone
    /// Plot height in points, used to turn a 2 pt separator into value units.
    let plotHeight: Double
    let detailed: Bool
    @Binding var selection: String?

    private struct Segment: Identifiable {
        let id: String
        let label: String
        let group: TrainingGroup
        let low: Double
        let high: Double
        let isTop: Bool
    }

    /// Each bar is labeled with its own Monday, so the axis always matches the weeks.
    private func label(_ week: TrainingWeek) -> String { TrendText.day(week.start, zone: zone) }

    var body: some View {
        let top = max(weeks.map(\.totalMinutes).max() ?? 0, 60)
        let domainTop = (top / 30).rounded(.up) * 30
        let gap = domainTop * 2 / plotHeight
        Chart {
            ForEach(segments(gap: gap)) { segment in
                BarMark(
                    x: .value("Week", segment.label),
                    yStart: .value("From", segment.low), yEnd: .value("To", segment.high),
                    width: .ratio(0.55)
                )
                .foregroundStyle(TrendsPalette.group(segment.group))
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: segment.isTop ? 4 : 0,
                        topTrailingRadius: segment.isTop ? 4 : 0))
            }
            if detailed, let selection, let week = weeks.first(where: { label($0) == selection }) {
                RuleMark(x: .value("Selected", selection)).foregroundStyle(.secondary.opacity(0.25))
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        SelectionLabel(
                            value: TrendText.number(week.totalMinutes, digits: 0) + " min",
                            date: week.start,
                            prefix: "Week of")
                    }
            }
        }
        .chartYScale(domain: 0...domainTop)
        .chartXScale(domain: weeks.map(label))
        .chartXAxis {
            // Labels only: no vertical gridlines between bars.
            if detailed { AxisMarks { AxisValueLabel(collisionResolution: .greedy) } }
        }
        .chartYAxis {
            if detailed {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(
                        PulseTheme.rule)
                    AxisValueLabel()
                }
            }
        }
        .modifier(CategoryScrubbing(detailed: detailed, selection: $selection))
    }

    /// Manual stacking in the fixed group order, with a 2 pt surface gap between segments.
    private func segments(gap: Double) -> [Segment] {
        weeks.flatMap { week -> [Segment] in
            let groups = TrainingGroup.allCases.filter { (week.minutes[$0] ?? 0) > 0 }
            var floor = 0.0
            return groups.enumerated().map { index, group in
                let height = week.minutes[group] ?? 0
                let isTop = index == groups.count - 1
                let low = floor + (index == 0 ? 0 : gap / 2)
                let high = max(low, floor + height - (isTop ? 0 : gap / 2))
                floor += height
                return Segment(
                    id: week.startDay + group.rawValue, label: label(week), group: group,
                    low: low, high: high, isTop: isTop)
            }
        }
    }
}

private struct TrainingLegend: View {
    let weeks: [TrainingWeek]

    var body: some View {
        let present = TrainingGroup.allCases.filter { group in
            weeks.contains { ($0.minutes[group] ?? 0) > 0 }
        }
        // One line when it fits, one name per line at larger text sizes.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { ForEach(present, id: \.self) { entry($0).lineLimit(1) } }
            VStack(alignment: .leading, spacing: 4) { ForEach(present, id: \.self) { entry($0) } }
        }
    }

    private func entry(_ group: TrainingGroup) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(TrendsPalette.group(group)).frame(
                width: 8, height: 8)
            Text(group.title).font(.caption).foregroundStyle(PulseTheme.muted)
        }
    }
}

private struct EnergyChart: View {
    let trend: EnergyTrend
    let detailed: Bool
    @Binding var selection: Date?

    var body: some View {
        Chart {
            ForEach(trend.days, id: \.day) { day in
                LineMark(x: .value("Day", day.date), y: .value("Energy", day.value))
                    .foregroundStyle(TrendsPalette.energy.opacity(detailed ? 0.35 : 0.2))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                PointMark(x: .value("Day", day.date), y: .value("Energy", day.value))
                    .foregroundStyle(TrendsPalette.energy).symbolSize(detailed ? 60 : 22)
            }
            if detailed, let selection, let day = nearest(trend.days, to: selection) {
                RuleMark(x: .value("Selected", day.date)).foregroundStyle(.secondary.opacity(0.5))
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        SelectionLabel(
                            value: TrendText.number(day.value, digits: 0) + " of 5", date: day.date)
                    }
            }
        }
        // The 1–5 scale is the meaningful range for every possible check-in.
        .chartYScale(domain: 0.5...5.5)
        .chartYAxis {
            if detailed {
                AxisMarks(position: .trailing, values: [1, 2, 3, 4, 5]) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(
                        PulseTheme.rule)
                    AxisValueLabel()
                }
            }
        }
        .chartXAxis(detailed ? .automatic : .hidden)
        .modifier(Scrubbing(detailed: detailed, selection: $selection))
    }
}

private struct FitnessChart: View {
    let trend: FitnessTrend
    let detailed: Bool
    @Binding var selection: Date?

    var body: some View {
        Chart {
            ForEach(trend.estimates, id: \.date) { estimate in
                LineMark(x: .value("Date", estimate.date), y: .value("VO2 max", estimate.value))
                    .foregroundStyle(TrendsPalette.cardio.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                PointMark(x: .value("Date", estimate.date), y: .value("VO2 max", estimate.value))
                    .foregroundStyle(TrendsPalette.cardio).symbolSize(detailed ? 70 : 50)
            }
            if detailed, let selection, let estimate = nearest(trend.estimates, to: selection) {
                RuleMark(x: .value("Selected", estimate.date)).foregroundStyle(
                    .secondary.opacity(0.5)
                )
                .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                    SelectionLabel(
                        value: TrendText.number(estimate.value, digits: 1), date: estimate.date)
                }
            }
        }
        .chartYScale(domain: paddedDomain(trend.estimates.map(\.value), minimumSpan: 4))
        .modifier(TrendAxes(detailed: detailed))
        .modifier(Scrubbing(detailed: detailed, selection: $selection))
    }
}

private func nearest(_ days: [TrendDay], to date: Date) -> TrendDay? {
    days.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
}

/// Previews hide axes; details use a trailing value axis with few hairline gridlines.
private struct TrendAxes: ViewModifier {
    let detailed: Bool

    func body(content: Content) -> some View {
        if detailed {
            content
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(
                            PulseTheme.rule)
                        AxisValueLabel()
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
        } else {
            content.chartXAxis(.hidden).chartYAxis(.hidden)
        }
    }
}

private struct CategoryScrubbing: ViewModifier {
    let detailed: Bool
    @Binding var selection: String?

    func body(content: Content) -> some View {
        if detailed { content.chartXSelection(value: $selection) } else { content }
    }
}

/// Details let the owner scrub the whole plot area; previews are not interactive.
private struct Scrubbing: ViewModifier {
    let detailed: Bool
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        if detailed { content.chartXSelection(value: $selection) } else { content }
    }
}

private struct SelectionLabel: View {
    let value: String
    let date: Date
    var prefix: String? = nil

    var body: some View {
        VStack(spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold))
            Text(
                [prefix, date.formatted(.dateTime.month(.abbreviated).day())].compactMap { $0 }
                    .joined(separator: " ")
            )
            .font(.caption).foregroundStyle(PulseTheme.muted)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Detail screens

/// Detail anatomy: summary, full chart with scrubbing and Audio Graphs, how it is calculated, values table.
private struct TrendDetail<ChartContent: View, Legend: View, Rows: View>: View {
    let title: String
    let summary: String
    let explanation: String
    let descriptor: TrendDescriptor
    @ViewBuilder let chart: ChartContent
    @ViewBuilder let legend: Legend
    @ViewBuilder let rows: Rows

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(summary).font(.headline).fixedSize(horizontal: false, vertical: true)
                    // Axis labels stop growing where they would collide. Every value is also in the list below.
                    chart.frame(height: 220).dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .accessibilityChartDescriptor(descriptor)
                    legend
                }
                .padding(.vertical, 6)
            }
            Section("How it’s calculated") {
                Text(explanation).font(.subheadline).foregroundStyle(PulseTheme.muted)
            }
            Section("Values") { rows }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecoveryDetail: View {
    let trend: RecoveryTrend
    let title: String
    let unit: String
    let digits: Int
    let color: Color
    let zone: TimeZone
    @State private var selection: Date?

    var body: some View {
        TrendDetail(
            title: title,
            summary: TrendText.recovery(trend, unit: unit, digits: digits, zone: zone),
            explanation:
                "Each point is the average of that day’s readings in your time zone. The shaded band is your usual range: the middle half of your daily values over the 28 days before the latest reading. It needs at least \(TrendRules.baselineMinimumDays) days. A reading older than \(TrendRules.latestMaximumAgeDays) days is shown but not compared.",
            descriptor: TrendDescriptor(
                title: title,
                summary: TrendText.recovery(trend, unit: unit, digits: digits, zone: zone),
                unit: unit, points: trend.days.map { ($0.date, $0.value) })
        ) {
            RecoveryChart(trend: trend, color: color, detailed: true, selection: $selection)
        } legend: {
            EmptyView()
        } rows: {
            if trend.days.isEmpty {
                Text("No readings in the last four weeks.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(trend.days.reversed(), id: \.day) { day in
                LabeledContent(TrendText.day(day.date, zone: zone)) {
                    Text(
                        TrendText.number(day.value, digits: digits) + " " + unit
                            + (day.samples > 1 ? " · \(day.samples) readings" : ""))
                }
            }
        }
    }
}

private struct TrainingDetail: View {
    let weeks: [TrainingWeek]
    let plan: PlanProgress
    let zone: TimeZone
    @State private var selection: String?

    var body: some View {
        TrendDetail(
            title: "Training volume", summary: TrendText.training(weeks.last, plan: plan),
            explanation:
                "Minutes of confirmed workouts per Monday-to-Sunday week. Apple Health workouts count after you review them and use their exact duration. Workouts without a duration count as sessions only. Planned sessions are counted as done when a workout is linked to them.",
            descriptor: TrendDescriptor(
                title: "Training volume", summary: TrendText.training(weeks.last, plan: plan),
                unit: "min", points: weeks.map { ($0.start, $0.totalMinutes) })
        ) {
            TrainingChart(
                weeks: weeks, zone: zone, plotHeight: 190, detailed: true, selection: $selection)
        } legend: {
            TrainingLegend(weeks: weeks)
        } rows: {
            if plan.planned > 0 {
                LabeledContent(
                    "Planned this week",
                    value:
                        "\(plan.completed) done · \(plan.missed) missed · \(plan.cancelled) cancelled · \(plan.upcoming) upcoming"
                )
            }
            ForEach(weeks.reversed(), id: \.startDay) { week in
                LabeledContent("Week of " + TrendText.day(week.start, zone: zone)) {
                    Text(
                        TrendText.number(week.totalMinutes, digits: 0) + " min · \(week.sessions) "
                            + (week.sessions == 1 ? "session" : "sessions"))
                }
            }
        }
    }
}

private struct EnergyDetail: View {
    let trend: EnergyTrend
    let zone: TimeZone
    @State private var selection: Date?

    var body: some View {
        TrendDetail(
            title: "Morning energy", summary: TrendText.energy(trend),
            explanation:
                "Your morning check-ins on the 1 to 5 scale over the last four weeks. Weekly averages use only the days with a check-in.",
            descriptor: TrendDescriptor(
                title: "Morning energy", summary: TrendText.energy(trend),
                unit: "of 5", points: trend.days.map { ($0.date, $0.value) })
        ) {
            EnergyChart(trend: trend, detailed: true, selection: $selection)
        } legend: {
            EmptyView()
        } rows: {
            if trend.days.isEmpty {
                Text("No check-ins in the last four weeks.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(trend.days.reversed(), id: \.day) { day in
                LabeledContent(
                    TrendText.day(day.date, zone: zone),
                    value: TrendText.number(day.value, digits: 0) + " of 5")
            }
        }
    }
}

private struct FitnessDetail: View {
    let trend: FitnessTrend
    let zone: TimeZone
    @State private var selection: Date?

    var body: some View {
        TrendDetail(
            title: "Cardio Fitness", summary: TrendText.fitness(trend, zone: zone),
            explanation:
                "Apple Health’s VO₂ max estimates from the last year. Estimates come from qualifying outdoor walks, runs or hikes, so they can be weeks apart.",
            descriptor: TrendDescriptor(
                title: "Cardio Fitness", summary: TrendText.fitness(trend, zone: zone),
                unit: "mL/kg/min", points: trend.estimates.map { ($0.date, $0.value) })
        ) {
            FitnessChart(trend: trend, detailed: true, selection: $selection)
        } legend: {
            EmptyView()
        } rows: {
            if trend.estimates.isEmpty {
                Text("No estimates in the last year.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(trend.estimates.reversed(), id: \.date) { estimate in
                LabeledContent(
                    TrendText.day(estimate.date, zone: zone),
                    value: TrendText.number(estimate.value, digits: 1) + " mL/kg/min")
            }
        }
    }
}

// MARK: - Audio Graphs

/// Gives VoiceOver users the chart's title, summary, axes and values as an Audio Graph.
private struct TrendDescriptor: AXChartDescriptorRepresentable {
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
            title: title, summary: summary, xAxis: xAxis, yAxis: yAxis,
            additionalAxes: [], series: [series])
    }
}
