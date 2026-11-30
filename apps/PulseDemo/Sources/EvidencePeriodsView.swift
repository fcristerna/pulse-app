import SwiftUI

@MainActor
struct EvidencePeriodsView: View {
    let referenceDate: Date
    let onBack: () -> Void
    let readSnapshot: (EvidenceWindow) async throws -> EvidenceSnapshot

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var period = HealthRangePeriod.days30
    @State private var projection: HealthRangeProjection?
    @State private var failed = false
    @State private var refresh = 0
    @State private var detail: PeriodSource?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(action: onBack)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text("Evidence periods").font(PulseTheme.pageTitle).accessibilityAddTraits(
                            .isHeader)
                        Text("Review the observations saved in each period.")
                            .foregroundStyle(PulseTheme.muted)
                    }
                    periodPicker
                    if let projection, projection.selection.period == period {
                        periodSummary(projection)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(projection.families, id: \.family) { family in
                                sourceRow(family)
                                PulseRule()
                            }
                        }
                        reload
                    } else if failed {
                        Text("This period could not be read.").foregroundStyle(PulseTheme.danger)
                            .accessibilityIdentifier("evidence-period-unavailable")
                        reload
                    } else {
                        ProgressView("Reading stored observations…").accessibilityIdentifier(
                            "evidence-period-loading")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("evidence-period-scroll")
        }
        .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper)
        .privacySensitive()
        .task(id: Request(period: period, refresh: refresh)) { await read(period) }
        .sheet(item: $detail) { source in
            EvidencePeriodSourceView(source: source.family)
                .dynamicTypeSize(textSize)
        }
    }

    private var periodPicker: some View {
        Picker("Period", selection: $period) {
            ForEach(HealthRangePeriod.allCases, id: \.self) { value in
                Text("\(value.days) days").tag(value)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("evidence-period-picker")
    }

    private func periodSummary(_ result: HealthRangeProjection) -> some View {
        let window = result.selection.window
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = EvidencePresentation.timeZone
        let last =
            calendar.date(byAdding: .day, value: -1, to: window.end.date) ?? window.start.date
        let formatter = DateIntervalFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return VStack(alignment: .leading, spacing: 6) {
            Text(formatter.string(from: window.start.date, to: last))
                .font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("evidence-period-dates")
            Text("Source capture completeness is unknown.")
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("evidence-period-completeness")
        }
    }

    private func sourceRow(_ family: HealthRangeFamily) -> some View {
        Button {
            detail = PeriodSource(family: family)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(EvidencePresentation.familyTitle(family.family)).font(
                        .body.weight(.semibold))
                    if family.count == 0 {
                        Text("No observations saved in this period.")
                    } else {
                        Text(
                            "\(family.count) saved \(family.count == 1 ? "observation" : "observations") · \(family.observedDayCount) \(family.observedDayCount == 1 ? "day" : "days")"
                        )
                        if let latest = family.latestOccurrence,
                            let date = PeriodSource.wholeSecond(latest)
                        {
                            Text("Latest " + EvidencePresentation.shortDate(date))
                        }
                    }
                }
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("evidence-period-family-" + family.family.rawValue)
    }

    private var reload: some View {
        Button("Reload period") { refresh += 1 }.buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("evidence-period-reload")
    }

    private func read(_ requested: HealthRangePeriod) async {
        failed = false
        do {
            let selection = try HealthRangeSelection(
                period: requested, endingBefore: "2035-03-01",
                timeZone: "America/Mazatlan")
            let snapshot = try await readSnapshot(selection.window)
            guard !Task.isCancelled, requested == period else { return }
            projection = try HealthRangeProjector.project(
                snapshot: snapshot, selection: selection,
                ledgerID: "pulse-sample-evidence",
                asOf: EvidenceInstant(date: referenceDate))
        } catch {
            guard !Task.isCancelled, requested == period else { return }
            projection = nil
            failed = true
        }
    }

    private struct Request: Hashable {
        let period: HealthRangePeriod
        let refresh: Int
    }
}

private struct PeriodSource: Identifiable {
    let family: HealthRangeFamily
    var id: EvidenceFamily { family.family }

    static func wholeSecond(_ instant: EvidenceInstant) -> Date? {
        try? EvidenceInstant(String(instant.canonical.prefix(19)) + "Z").date
    }
}

@MainActor
private struct EvidencePeriodSourceView: View {
    @Environment(\.dismiss) private var dismiss
    let source: HealthRangeFamily

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(EvidencePresentation.familyTitle(source.family)).font(PulseTheme.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Done") { dismiss() }.buttonStyle(PulseSecondaryButtonStyle())
                    .accessibilityIdentifier("evidence-period-detail-done")
            }
            .padding(20)
            PulseRule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let read = source.lastAppliedRead, let date = PeriodSource.wholeSecond(read)
                    {
                        Text("Last applied sample read " + EvidencePresentation.date(date)).font(
                            .subheadline)
                    }
                    if source.family == .dailySteps, source.count > 0 {
                        Text(
                            "\(source.knownDailyTotalCount) known daily totals · \(source.unknownDailyTotalCount) unavailable"
                        )
                        .font(.subheadline)
                        if source.recordedZeroDailyTotalCount > 0 {
                            Text(
                                source.recordedZeroDailyTotalCount == 1
                                    ? "1 observed zero total"
                                    : "\(source.recordedZeroDailyTotalCount) observed zero totals"
                            )
                            .font(.subheadline)
                        }
                    }
                    if source.records.isEmpty {
                        Text("No observations saved in this period.")
                    }
                    ForEach(source.records.reversed(), id: \.observation.key.storageKey) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(EvidencePresentation.amount(record)).font(.body.weight(.semibold))
                            if let date = PeriodSource.wholeSecond(record.observation.occurredAt) {
                                Text(EvidencePresentation.date(date)).font(.subheadline)
                                    .foregroundStyle(PulseTheme.muted)
                            }
                            Text(record.observation.source.sourceName)
                                .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        PulseRule()
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("evidence-period-detail-scroll")
        }
        .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper).privacySensitive()
    }
}
