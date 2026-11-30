import Charts
import SwiftUI

@MainActor
struct ConditioningView: View {
    @ObservedObject var model: WorkoutLogModel
    let onSources: () -> Void
    let onPeriods: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selection: EvidenceSampleSelection?
    @State private var chartDate: Date?

    private var samples: [EvidenceRecord] {
        EvidencePresentation.records(model.evidenceSnapshot, family: .vo2Max)
    }
    private var latest: EvidenceRecord? { samples.last }
    private var coverage: EvidenceCoverage? {
        model.evidenceSnapshot?.coverage.first { $0.family == .vo2Max }
    }
    private var selectedPoint: EvidenceRecord? {
        guard let chartDate else { return nil }
        return samples.min {
            abs($0.observation.occurredAt.date.timeIntervalSince(chartDate))
                < abs($1.observation.occurredAt.date.timeIntervalSince(chartDate))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Cardio Fitness").font(PulseTheme.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                if let latest {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { latestValue(latest) }
                        VStack(alignment: .leading, spacing: 4) { latestValue(latest) }
                    }
                    Text(
                        EvidencePresentation.shortDate(latest.observation.occurredAt.date)
                            + " · Estimate from source"
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("conditioning-latest-date")
                }
            }

            if samples.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No samples in this period.")
                        .font(.body.weight(.medium))
                        .accessibilityIdentifier("conditioning-empty")
                    Text(
                        "Open Sources & Coverage to read sample evidence. Workouts and manual logging remain available in Today."
                    )
                    .font(.body).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                plot
                Text(
                    "\(samples.count) \(samples.count == 1 ? "estimate" : "estimates") in this period"
                )
                .font(.subheadline).foregroundStyle(PulseTheme.muted)
                .accessibilityIdentifier("conditioning-sample-count")
                if let selectedPoint {
                    Button {
                        selection = EvidenceSampleSelection(selectedPoint)
                    } label: {
                        Label(
                            "View " + EvidencePresentation.value(selectedPoint) + " estimate from "
                                + EvidencePresentation.shortDate(
                                    selectedPoint.observation.occurredAt.date),
                            systemImage: "info.circle"
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(PulseSecondaryButtonStyle())
                    .accessibilityIdentifier("conditioning-selected-point")
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("February 1–28, 2035 · America/Mazatlan")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(EvidencePresentation.freshness(coverage, now: model.evidenceNow))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("conditioning-read-status")
                if let error = model.lastEvidenceError {
                    Text(error).font(.subheadline).foregroundStyle(PulseTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(action: onSources) {
                Label("Sources & Coverage", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("sources-coverage")

            Button(action: onPeriods) {
                Label("Browse evidence periods", systemImage: "calendar")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("evidence-periods")

            if !samples.isEmpty {
                PulseRule()
                VStack(alignment: .leading, spacing: 0) {
                    Text("Observed estimates").font(PulseTheme.sectionTitle)
                        .accessibilityAddTraits(.isHeader).padding(.bottom, 12)
                    Text("Each row is a recorded estimate. Days between estimates are unobserved.")
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
                    ForEach(samples, id: \.observation.key.storageKey) { record in
                        EvidenceSampleRow(record: record) {
                            selection = EvidenceSampleSelection(record)
                        }
                        PulseRule()
                    }
                }
            }
        }
        .sheet(item: $selection) { selected in
            EvidenceSampleDetail(model: model, selected: selected)
                .dynamicTypeSize(dynamicTypeSize)
        }
    }

    @ViewBuilder private func latestValue(_ latest: EvidenceRecord) -> some View {
        Text(EvidencePresentation.value(latest))
            .font(.system(.largeTitle, design: .serif, weight: .medium)).monospacedDigit()
            .accessibilityIdentifier("conditioning-latest-value")
        Text("mL/kg/min").font(.body).foregroundStyle(PulseTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var plot: some View {
        Chart {
            ForEach(samples, id: \.observation.key.storageKey) { record in
                if case .quantity(let quantity) = record.observation.payload {
                    PointMark(
                        x: .value("Recorded date", record.observation.occurredAt.date),
                        y: .value("VO₂ max", quantity.value.doubleValue)
                    )
                    .foregroundStyle(PulseTheme.ink).symbolSize(65)
                    .accessibilityLabel(
                        EvidencePresentation.shortDate(record.observation.occurredAt.date)
                    )
                    .accessibilityValue(
                        quantity.value.canonical + " millilitres per kilogram per minute")
                }
            }
            if let selectedPoint, case .quantity(let quantity) = selectedPoint.observation.payload {
                RuleMark(x: .value("Selected date", selectedPoint.observation.occurredAt.date))
                    .foregroundStyle(PulseTheme.muted.opacity(0.5)).lineStyle(
                        StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(
                    x: .value("Selected date", selectedPoint.observation.occurredAt.date),
                    y: .value("Selected VO₂ max", quantity.value.doubleValue)
                )
                .foregroundStyle(PulseTheme.ink).symbol(.diamond).symbolSize(120)
                .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: EvidencePresentation.windowStart...EvidencePresentation.windowEnd)
        .chartYScale(domain: 38.0...43.0)
        .chartXAxis {
            if dynamicTypeSize.isAccessibilitySize {
                AxisMarks(values: .stride(by: .day, count: 14)) { _ in
                    AxisTick().foregroundStyle(PulseTheme.rule)
                    AxisValueLabel(format: .dateTime.day()).foregroundStyle(PulseTheme.muted)
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisTick().foregroundStyle(PulseTheme.rule)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .foregroundStyle(PulseTheme.muted)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [38.0, 40.0, 42.0]) { _ in
                AxisGridLine().foregroundStyle(PulseTheme.rule)
                AxisValueLabel().foregroundStyle(PulseTheme.muted)
            }
        }
        .chartXSelection(value: $chartDate)
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 300 : 220)
        .environment(\.timeZone, EvidencePresentation.timeZone)
        .accessibilityLabel("Cardio Fitness estimates, February 2035")
        .accessibilityValue(
            "\(samples.count) dated estimates. Values between samples are unknown. A readable sample list follows."
        )
        .accessibilityIdentifier("conditioning-chart")
    }
}

struct EvidenceSampleSelection: Identifiable {
    let record: EvidenceRecord
    var id: String { record.observation.key.storageKey }
    init(_ record: EvidenceRecord) { self.record = record }
}

@MainActor
struct EvidenceSampleRow: View {
    let record: EvidenceRecord
    let action: () -> Void

    private var amount: String {
        [EvidencePresentation.value(record), EvidencePresentation.unit(record)].filter {
            !$0.isEmpty
        }.joined(separator: " ")
    }

    private var spokenLabel: String {
        var parts = [
            amount, EvidencePresentation.date(record.observation.occurredAt.date),
            record.observation.source.sourceName,
        ]
        if record.replacementFor != nil { parts.append("Updated by source") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: action) { rowContent }
            .buttonStyle(.plain)
            .accessibilityIdentifier("evidence-sample-" + record.observation.key.sourceID)
            .accessibilityLabel(spokenLabel)
    }

    private var rowContent: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(amount).font(.body.weight(.semibold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text(EvidencePresentation.date(record.observation.occurredAt.date))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if record.replacementFor != nil {
                    Text("Updated by source").font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(
                true)
        }
        .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

@MainActor
struct EvidenceSampleDetail: View {
    @ObservedObject var model: WorkoutLogModel
    let selected: EvidenceSampleSelection
    @Environment(\.dismiss) private var dismiss

    private var current: EvidenceRecord? {
        model.evidenceSnapshot?.observations.first { $0.observation.key.storageKey == selected.id }
    }

    private var removal: EvidenceTombstone? {
        model.evidenceSnapshot?.tombstones.first { $0.key.storageKey == selected.id }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                    if let record = current {
                        Text(EvidencePresentation.familyTitle(record.observation.key.family))
                            .font(PulseTheme.pageTitle).fixedSize(horizontal: false, vertical: true)
                        DetailFact(
                            label: "Value", value: EvidencePresentation.amount(record),
                            identifier: "evidence-detail-value")
                        if record.replacementFor != nil {
                            Text("Updated by source").font(.body.weight(.medium))
                                .accessibilityIdentifier("evidence-detail-replacement")
                        }
                        DetailFact(
                            label: "Recorded", value: record.observation.occurredAt.original,
                            identifier: "evidence-detail-recorded")
                        DetailFact(
                            label: "Source", value: record.observation.source.sourceName,
                            identifier: "evidence-detail-source")
                        DetailFact(
                            label: "Device",
                            value: record.observation.source.deviceName ?? "Not supplied",
                            identifier: "evidence-detail-device")
                        DetailFact(
                            label: "Received", value: record.acceptedAt.original,
                            identifier: "evidence-detail-received")
                        payloadDetails(record)
                    } else if let removal {
                        Text(
                            removal.replacementKey == nil
                                ? "This sample was removed by the source."
                                : "This sample was replaced by the source."
                        )
                        .font(PulseTheme.sectionTitle).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("evidence-detail-removed")
                        Text("The active chart and sample list have been updated.")
                            .foregroundStyle(PulseTheme.muted)
                    } else {
                        Text("Sample details unavailable")
                            .font(PulseTheme.sectionTitle).fixedSize(
                                horizontal: false, vertical: true)
                        Text("Return to the sample list or refresh the source to try again.")
                            .foregroundStyle(PulseTheme.muted)
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("evidence-detail-scroll")
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle("Source sample").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("evidence-detail-done")
                }
            }
        }
        .tint(PulseTheme.ink)
    }

    @ViewBuilder private func payloadDetails(_ record: EvidenceRecord) -> some View {
        switch record.observation.payload {
        case .quantity:
            EmptyView()
        case .workout(let timing):
            DetailFact(
                label: "Source started", value: timing.start.original,
                identifier: "evidence-detail-start")
            DetailFact(
                label: "Source ended", value: timing.end.original, identifier: "evidence-detail-end"
            )
            DetailFact(
                label: "Elapsed interval", value: timing.elapsedSeconds + " s",
                identifier: "evidence-detail-elapsed")
        case .dailySteps(let steps):
            DetailFact(label: "Local day", value: steps.day, identifier: "evidence-detail-day")
            DetailFact(
                label: "Interval",
                value: steps.interval.start.original + " to " + steps.interval.end.original,
                identifier: "evidence-detail-interval")
            DetailFact(
                label: "Time zone", value: steps.interval.timeZone,
                identifier: "evidence-detail-zone")
            Text("Source counts are provenance; the supplied reconciled total is not their sum.")
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            ForEach(steps.sourceCounts.keys.sorted(), id: \.self) { source in
                DetailFact(
                    label: source, value: (steps.sourceCounts[source] ?? "Not recorded") + " steps",
                    identifier: "evidence-detail-step-source-" + source)
            }
        }
    }
}

enum EvidencePresentation {
    static let timeZone = TimeZone(identifier: "America/Mazatlan")!
    static let windowStart = ISO8601DateFormatter().date(from: "2035-02-01T00:00:00-07:00")!
    static let windowEnd = ISO8601DateFormatter().date(from: "2035-03-01T00:00:00-07:00")!

    static func records(_ snapshot: EvidenceSnapshot?, family: EvidenceFamily) -> [EvidenceRecord] {
        (snapshot?.observations ?? []).filter { $0.observation.key.family == family }.sorted {
            if $0.observation.occurredAt.sortKey != $1.observation.occurredAt.sortKey {
                return $0.observation.occurredAt.sortKey < $1.observation.occurredAt.sortKey
            }
            return $0.observation.key.storageKey < $1.observation.key.storageKey
        }
    }

    static func value(_ record: EvidenceRecord) -> String {
        switch record.observation.payload {
        case .quantity(let quantity): quantity.value.canonical
        case .dailySteps(let steps): steps.total?.canonical ?? "Daily total unavailable"
        case .workout(let timing): timing.activeDurationSeconds?.canonical ?? "Not recorded"
        }
    }

    static func amount(_ record: EvidenceRecord) -> String {
        [value(record), unit(record)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func unit(_ record: EvidenceRecord) -> String {
        switch record.observation.payload {
        case .quantity(let quantity): quantity.unit == "count/min" ? "bpm" : quantity.unit
        case .dailySteps(let steps): steps.total == nil ? "" : "steps"
        case .workout(let timing): timing.activeDurationSeconds == nil ? "" : "s active"
        }
    }

    static func familyTitle(_ family: EvidenceFamily) -> String {
        switch family {
        case .workout: "Workout timing"
        case .vo2Max: "Cardio Fitness"
        case .heartRate: "Heart rate"
        case .restingHeartRate: "Resting heart rate"
        case .hrvSDNN: "HRV · SDNN"
        case .dailySteps: "Daily steps"
        }
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US"); formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d, yyyy, h:mm a zzz"
        return formatter.string(from: date)
    }

    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US"); formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    static func seconds(_ raw: String?) -> String {
        guard let raw else { return "Not recorded" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = 9
        return
            (formatter.string(
                from: NSDecimalNumber(string: raw, locale: Locale(identifier: "en_US_POSIX")))
            ?? raw) + " s"
    }

    static func freshness(_ coverage: EvidenceCoverage?, now: Date) -> String {
        guard let last = coverage?.lastAppliedRead else { return "Sample refresh not run" }
        if now.timeIntervalSince(last.date) > 86_400 {
            return "Showing samples from the last successful refresh: " + date(last.date)
        }
        return "Last successful sample refresh: " + date(last.date)
    }
}
