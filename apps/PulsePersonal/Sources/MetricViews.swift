import Charts
import SwiftUI

// Cards, rows and detail screens for every Health metric.

/// The metric's symbol in its group color; the words stay in ink.
struct MetricLabel: View {
    let metric: HealthMetric

    var body: some View {
        Label {
            Text(metric.title).foregroundStyle(PulseTheme.ink)
        } icon: {
            Image(systemName: metric.symbol).foregroundStyle(MetricPalette.group(metric.group))
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// Latest value and when it was recorded, with the unit set smaller.
struct MetricValue: View {
    let metric: HealthMetric
    let value: Double

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(MetricText.value(value, metric)).font(
                .system(.title, design: .rounded, weight: .semibold))
            if metric.unit != "time" && metric.unit != "h" {
                Text(metric.unit).font(.subheadline.weight(.medium)).foregroundStyle(
                    PulseTheme.muted)
            }
        }
    }
}

// MARK: - Card (favorites)

struct MetricCard: View {
    let metric: HealthMetric
    let board: MetricBoard

    var body: some View {
        let days = board.days(metric.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                MetricLabel(metric: metric)
                Spacer(minLength: 8)
                if let latest = days.last {
                    Text(MetricInsight.when(latest, metric, today: board.today, zone: board.zone))
                        .font(.caption).foregroundStyle(PulseTheme.muted)
                }
            }
            if let latest = days.last {
                if metric.chart == .sleepTimes, let night = board.night(latest.day) {
                    Text(
                        TodaySummary.clock(night.start, zone: board.zone) + " – "
                            + TodaySummary.clock(night.end, zone: board.zone)
                    )
                    .font(.system(.title, design: .rounded, weight: .semibold))
                } else {
                    MetricValue(metric: metric, value: latest.value)
                }
            }
            if let week = board.period(metric, .week) {
                ForEach(
                    MetricInsight.cardLines(
                        metric, week: week, days: days, today: board.today, zone: board.zone),
                    id: \.self
                ) { line in
                    Text(line).font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            // Sparse metrics need a longer window to show more than one point.
            if let shown = board.period(metric, MetricInsight.isSparse(metric) ? .halfYear : .week)
            {
                MetricChart(
                    metric: metric, board: board, period: shown, compact: true,
                    selection: .constant(nil)
                )
                .frame(height: 72).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Row (groups)

/// Compact row: name, latest value and when, and a small chart of the last weeks.
struct MetricRow: View {
    let metric: HealthMetric
    let board: MetricBoard

    var body: some View {
        let days = board.days(metric.id)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                MetricLabel(metric: metric)
                if let latest = days.last {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(rowValue(latest)).font(.body.weight(.semibold)).monospacedDigit()
                        Text(
                            MetricInsight.when(latest, metric, today: board.today, zone: board.zone)
                        )
                        .font(.caption).foregroundStyle(PulseTheme.muted)
                    }
                }
            }
            Spacer(minLength: 8)
            if let period = board.period(
                metric, MetricInsight.isSparse(metric) ? .halfYear : .month)
            {
                MetricChart(
                    metric: metric, board: board, period: period, compact: true,
                    selection: .constant(nil)
                )
                .frame(width: 92, height: 34).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func rowValue(_ latest: TrendDay) -> String {
        if metric.chart == .sleepTimes, let night = board.night(latest.day) {
            let time = metric.id == "sleep.wake" ? night.end : night.start
            return TodaySummary.clock(time, zone: board.zone)
        }
        return MetricText.full(latest.value, metric)
    }
}

// MARK: - Detail

struct MetricDetailView: View {
    @ObservedObject var model: PersonalModel
    let metric: HealthMetric
    @State private var range: MetricRange = .week
    @State private var selection: Date?
    @State private var showingInfo = false

    var body: some View {
        List {
            if let board = model.board, let period = board.period(metric, range) {
                Section {
                    Picker("Period", selection: $range) {
                        ForEach(MetricRange.allCases) { range in
                            Text(range.rawValue).tag(range).accessibilityLabel(range.title)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("personal.metric.range")
                    VStack(alignment: .leading, spacing: 12) {
                        headline(board, period)
                        MetricChart(
                            metric: metric, board: board, period: period, selection: $selection
                        )
                        .frame(height: 220)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .accessibilityChartDescriptor(descriptor(period))
                        .accessibilityIdentifier("personal.metric.chart")
                        if metric.chart == .sleepStages, range.bucket == .day { StageKey() }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: range) { _, _ in selection = nil }
                Section { stats(board, period) }
                if metric.group == .sleep,
                    metric.chart == .sleepStages || metric.chart == .sleepTimes,
                    let night = selectedNight(board)
                {
                    Section {
                        SleepTimeline(night: night, zone: board.zone).frame(height: 150)
                            .accessibilityHidden(true)
                        SleepStageLegend(night: night)
                        if night.naps > 0 {
                            LabeledContent(
                                "Naps that day",
                                value: MetricText.duration(hours: night.naps / 3_600))
                        }
                        LabeledContent("Recorded by", value: night.app)
                    } header: {
                        Text(
                            night.day == board.today
                                ? "Last night"
                                : "Night ending "
                                    + MetricInsight.shortDate(
                                        NoonClock(board.zone).noon(night.day) ?? Date(),
                                        zone: board.zone, today: board.today))
                    }
                }
                Section {
                    NavigationLink {
                        MetricValuesList(metric: metric, board: board, period: period)
                    } label: {
                        Label("All values", systemImage: "list.bullet")
                    }.accessibilityIdentifier("personal.metric.values")
                    Button {
                        showingInfo = true
                    } label: {
                        Label("How it’s calculated", systemImage: "info.circle")
                    }
                    .accessibilityIdentifier("personal.metric.info")
                } footer: {
                    Text(
                        metric.note
                            + " Read from Apple Health; it describes your own history, not a health assessment."
                    )
                    .foregroundStyle(PulseTheme.muted)
                }
            } else {
                Text("No values yet.").foregroundStyle(PulseTheme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.toggleFavorite(metric.id)
                } label: {
                    Image(systemName: model.isFavorite(metric.id) ? "star.fill" : "star")
                }
                .accessibilityLabel(
                    model.isFavorite(metric.id) ? "Remove from favorites" : "Add to favorites"
                )
                .accessibilityIdentifier("personal.metric.favorite")
            }
        }
        .sheet(isPresented: $showingInfo) {
            MetricInfoSheet(metric: metric).presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func headline(_ board: MetricBoard, _ period: MetricPeriod) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if metric.chart == .sleepTimes, let schedule = scheduleAverages(board) {
                Text("AVERAGE").font(.caption.weight(.semibold)).foregroundStyle(PulseTheme.muted)
                Text(MetricText.clock(schedule.bed) + " – " + MetricText.clock(schedule.wake))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            } else if let headline = MetricInsight.periodHeadline(metric, period) {
                Text(headline.label.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(
                    PulseTheme.muted)
                Text(headline.value).font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .minimumScaleFactor(0.7).lineLimit(1)
            } else {
                Text("No values in \(period.range.span)").font(.headline).foregroundStyle(
                    PulseTheme.muted)
            }
            Text(dates(period, board)).font(.subheadline).foregroundStyle(PulseTheme.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func dates(_ period: MetricPeriod, _ board: MetricBoard) -> String {
        let clock = NoonClock(board.zone)
        guard let first = clock.noon(period.firstDay), let last = clock.noon(period.lastDay) else {
            return ""
        }
        return MetricInsight.shortDate(first, zone: board.zone, today: board.today) + " – "
            + MetricInsight.shortDate(last, zone: board.zone, today: board.today)
    }

    private func scheduleAverages(_ board: MetricBoard) -> (bed: Double, wake: Double)? {
        guard let bedtime = HealthMetricCatalog.metric("sleep.bedtime"),
            let wake = HealthMetricCatalog.metric("sleep.wake"),
            let bed = board.period(bedtime, range)?.average,
            let up = board.period(wake, range)?.average
        else { return nil }
        return (bed, up)
    }

    @ViewBuilder private func stats(_ board: MetricBoard, _ period: MetricPeriod) -> some View {
        if metric.chart == .sleepTimes {
            ForEach(["sleep.bedtime", "sleep.wake"], id: \.self) { id in
                if let field = HealthMetricCatalog.metric(id),
                    let value = board.period(field, range)
                {
                    LabeledContent(field.title) {
                        Text(
                            value.change.map { MetricText.change($0, field, range: range) }
                                ?? "Not enough nights to compare"
                        )
                        .multilineTextAlignment(.trailing)
                    }
                }
            }
        } else if MetricInsight.isSparse(metric) {
            if let latest = period.latest {
                LabeledContent(
                    "Latest",
                    value: MetricText.full(latest.value, metric) + " · "
                        + MetricInsight.shortDate(latest.date, zone: board.zone, today: board.today)
                )
            }
            LabeledContent("Readings in \(range.span)", value: String(period.daysWithData))
            if let average = period.average {
                LabeledContent("Average", value: MetricText.full(average, metric))
            }
        } else {
            LabeledContent("Compared with \(range.before)") {
                Text(
                    period.change.map { MetricText.change($0, metric, range: range) }
                        ?? "Not enough days to compare"
                )
                .multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("personal.metric.change")
            if let baseline = period.baseline {
                LabeledContent(
                    "Usual range",
                    value: MetricText.value(baseline.low, metric) + "–"
                        + MetricText.full(baseline.high, metric))
            }
            if metric.chart == .range {
                readings(board, period)
            } else if let highest = period.highest, period.daysWithData > 1 {
                LabeledContent(
                    "Highest",
                    value: MetricText.full(highest.value, metric) + " · "
                        + MetricInsight.shortDate(
                            highest.date, zone: board.zone, today: board.today))
                if let lowest = period.lowest {
                    LabeledContent(
                        "Lowest",
                        value: MetricText.full(lowest.value, metric) + " · "
                            + MetricInsight.shortDate(
                                lowest.date, zone: board.zone, today: board.today))
                }
            }
            LabeledContent(
                "Days with data", value: "\(period.daysWithData) of \(period.daysInPeriod)")
        }
    }

    /// Range charts draw single readings, so their extremes are readings, not daily averages.
    @ViewBuilder private func readings(_ board: MetricBoard, _ period: MetricPeriod) -> some View {
        let days = board.days(metric.id).filter {
            $0.day >= period.firstDay && $0.day <= period.lastDay
        }
        let highs = days.compactMap { day in day.high.map { (day.date, $0) } }
        let lows = days.compactMap { day in day.low.map { (day.date, $0) } }
        if let top = highs.max(by: { $0.1 < $1.1 }) {
            LabeledContent(
                "Highest reading",
                value: MetricText.full(top.1, metric) + " · "
                    + MetricInsight.shortDate(top.0, zone: board.zone, today: board.today))
        }
        if let bottom = lows.min(by: { $0.1 < $1.1 }) {
            LabeledContent(
                "Lowest reading",
                value: MetricText.full(bottom.1, metric) + " · "
                    + MetricInsight.shortDate(bottom.0, zone: board.zone, today: board.today))
        }
    }

    private func selectedNight(_ board: MetricBoard) -> SleepNight? {
        guard let selection, range.bucket == .day else { return board.nights.last }
        let clock = NoonClock(board.zone)
        return board.nights.min {
            abs((clock.noon($0.day) ?? selection).timeIntervalSince(selection))
                < abs((clock.noon($1.day) ?? selection).timeIntervalSince(selection))
        }
    }

    private func descriptor(_ period: MetricPeriod) -> MetricDescriptor {
        MetricDescriptor(
            title: metric.title,
            summary: MetricInsight.periodHeadline(metric, period).map { $0.label + " " + $0.value }
                ?? "No values",
            unit: metric.unit == "time" ? "hours after 6 PM" : metric.unit,
            points: period.buckets.compactMap { bucket in bucket.value.map { (bucket.date, $0) } })
    }
}

/// Names the stage colors under the nightly chart.
private struct StageKey: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ForEach(SleepStageChart.stack.reversed(), id: \.self) { entry($0).lineLimit(1) }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SleepStageChart.stack.reversed(), id: \.self) { entry($0) }
            }
        }
    }

    private func entry(_ stage: SleepStage) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(MetricPalette.stage(stage)).frame(
                width: 8, height: 8)
            Text(stage.title).font(.caption).foregroundStyle(PulseTheme.muted)
        }
    }
}

// MARK: - Values and calculation

struct MetricValuesList: View {
    let metric: HealthMetric
    let board: MetricBoard
    let period: MetricPeriod

    var body: some View {
        let days = board.days(metric.id).filter {
            $0.day >= period.firstDay && $0.day <= period.lastDay
        }.reversed()
        List {
            Section {
                if days.isEmpty {
                    Text("No values in \(period.range.span).").foregroundStyle(PulseTheme.muted)
                }
                ForEach(Array(days), id: \.day) { day in
                    LabeledContent(
                        MetricInsight.shortDate(day.date, zone: board.zone, today: board.today)
                    ) {
                        Text(text(day)).monospacedDigit()
                    }
                }
            } footer: {
                Text(footer).foregroundStyle(PulseTheme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func text(_ day: TrendDay) -> String {
        var text = MetricText.full(day.value, metric)
        if metric.chart == .range, let low = day.low, let high = day.high {
            text =
                MetricText.value(low, metric) + "–" + MetricText.full(high, metric) + " · avg "
                + MetricText.value(day.value, metric)
        }
        if day.samples > 1 { text += " · \(day.samples) readings" }
        if metric.todayIsPartial, day.day == board.today { text += " · so far" }
        return text
    }

    private var footer: String {
        switch metric.reading {
        case .night: "Each night belongs to the day it ends."
        case .sum, .hours: "Daily totals in your time zone."
        default: "Daily values in your time zone."
        }
    }
}

struct MetricInfoSheet: View {
    let metric: HealthMetric
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("This metric") { Text(metric.note) }
                Section("Each value") { Text(MetricExplanation.value(metric)) }
                Section("Periods") { Text(MetricExplanation.periods(metric)) }
                if metric.comparable {
                    Section("Usual range") {
                        Text(
                            "The middle half of your daily values over the \(TrendRules.baselineDays) days before the latest one. It needs at least \(TrendRules.baselineMinimumDays) days, and describes your own history, not a health assessment."
                        )
                    }
                }
            }
            .navigationTitle(metric.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

enum MetricExplanation {
    static func value(_ metric: HealthMetric) -> String {
        switch metric.reading {
        case .sum:
            "The day’s total from iPhone and Apple Watch. Apple Health counts overlapping time once. Today’s total is still growing, so it is shown lighter and left out of averages."
        case .hours:
            "Hours of the day with at least one minute of standing and moving. Today is still growing."
        case .average:
            "The average of the day’s readings, with the lowest and highest kept for the range."
        case .latest: "The last reading of the day."
        case .evidence: "The average of the day’s readings in your time zone."
        case .night:
            "Each night belongs to the day it ends; the day starts at 6 PM. Pulse uses the app that recorded sleep stages and never adds two apps together. The longest stretch of sleep is the night; shorter ones more than two hours apart are naps."
        }
    }

    static func periods(_ metric: HealthMetric) -> String {
        "Week and Month show each day; 6 Months shows weekly averages and Year monthly averages. The average uses days with data. The comparison with the period before appears only when both have data on at least half of their days."
    }
}

// MARK: - Today

struct TodaySummaryGrid: View {
    @ObservedObject var model: PersonalModel
    /// Opens a metric. The page owns the destination: a list cannot hold one.
    let open: (String) -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let tiles = TodaySummary.tiles(
            board: model.board, plans: model.current?.plans ?? [],
            now: model.journal?.now() ?? Date(), zone: model.journal?.zone() ?? .current)
        if size.isAccessibilitySize {
            VStack(spacing: 10) { ForEach(tiles) { cell($0) } }
        } else {
            // Two tiles per row with equal heights; a tile without a partner takes the whole row.
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { index in
                    GridRow {
                        if index + 1 < tiles.count {
                            cell(tiles[index])
                            cell(tiles[index + 1])
                        } else {
                            cell(tiles[index]).gridCellColumns(2)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ tile: TodayTile) -> some View {
        if let id = tile.metricID, model.board != nil {
            Button {
                open(id)
            } label: {
                TodayTileView(tile: tile)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows details")
            .accessibilityIdentifier("personal.today." + tile.id)
        } else {
            TodayTileView(tile: tile).accessibilityIdentifier("personal.today." + tile.id)
        }
    }
}

private struct TodayTileView: View {
    let tile: TodayTile

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(tile.title).foregroundStyle(PulseTheme.ink)
            } icon: {
                Image(systemName: tile.symbol).foregroundStyle(
                    tile.group.map(MetricPalette.group) ?? PulseTheme.ink)
            }
            .font(.subheadline.weight(.semibold))
            Text(tile.value).font(.system(.title3, design: .rounded, weight: .semibold)).lineLimit(
                2
            ).minimumScaleFactor(0.8)
            ForEach(tile.lines, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Workout heart rate

/// Heart rate through a workout from Apple Health, with time in each zone.
struct WorkoutHeartSection: View {
    let journal: PersonalJournal
    let entry: WorkoutHistoryEntry

    var body: some View {
        if let key = entry.evidenceTiming?.key,
            let minutes = try? journal.workoutHeart(
                namespace: key.namespace, sourceID: key.sourceID), minutes.count >= 2
        {
            let stored = try? journal.metrics.workoutHeartPeak(namespace: key.namespace)
            let peak = stored.flatMap {
                $0.workouts >= HeartZones.minimumWorkouts ? $0.highest : nil
            }
            Section {
                WorkoutHeartChart(minutes: minutes, peak: peak).frame(height: 180)
                    .accessibilityChartDescriptor(
                        MetricDescriptor(
                            title: "Heart rate",
                            summary: "Heart rate during the workout, minute by minute", unit: "bpm",
                            points: minutes.map {
                                (Date(timeIntervalSince1970: Double($0.minute * 60)), $0.value)
                            }))
                if let peak {
                    HeartZoneBars(minutes: HeartZones.minutes(minutes, peak: peak), peak: peak)
                        .padding(.vertical, 4)
                }
            } header: {
                Text("Heart rate").foregroundStyle(PulseTheme.muted)
            } footer: {
                Text(
                    peak == nil
                        ? "Zones appear after \(HeartZones.minimumWorkouts) workouts with heart rate."
                        : "Zones are shares of the highest heart rate in your workouts of the last \(HealthMetricEngine.heartDays) days, not a medical maximum."
                )
                .foregroundStyle(PulseTheme.muted)
            }
        }
    }
}

// MARK: - Data health

struct MetricGroupRow: View {
    let status: MetricGroupStatus
    let now: Date

    var body: some View {
        let tone = HealthTone(state: status.state)
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Label(status.group.title, systemImage: status.group.symbol).font(.headline)
                        .lineLimit(1)
                    Spacer()
                    toneLabel(tone).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(status.group.title, systemImage: status.group.symbol).font(.headline)
                    toneLabel(tone)
                }
            }
            Text(facts).font(.subheadline).foregroundStyle(PulseTheme.muted)
            if status.state != .fresh || status.metricsWithData == 0 {
                Text(status.guidance).font(.footnote).foregroundStyle(PulseTheme.muted)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func toneLabel(_ tone: HealthTone) -> some View {
        Label {
            Text(status.headline).foregroundStyle(PulseTheme.ink)
        } icon: {
            Image(systemName: tone.symbol).foregroundStyle(tone.color)
        }
        .font(.caption.weight(.semibold))
    }

    private var facts: String {
        var parts = ["\(status.metricsWithData) of \(status.metricsTotal) metrics with data"]
        if let success = status.lastSuccess {
            parts.insert(
                now.timeIntervalSince(success) < 60
                    ? "Synced just now"
                    : "Synced "
                        + RelativeDateTimeFormatter().localizedString(for: success, relativeTo: now),
                at: 0)
        }
        return parts.joined(separator: " · ")
    }
}
