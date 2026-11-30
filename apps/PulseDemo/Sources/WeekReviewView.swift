import SwiftUI

@MainActor
struct WeekReviewView: View {
    @ObservedObject var model: SleepEnergyLogModel
    let feedback: String?
    let onBack: () -> Void
    let onOpenDay: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var summary: WeeklyDiarySummary? {
        guard let week = model.snapshot else { return nil }
        return try? WeeklyDiarySummary(week: week, throughDay: model.currentDay)
    }

    var body: some View {
        let summary = summary
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(action: onBack)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    heading(summary)
                    if let feedback {
                        Label(feedback, systemImage: "checkmark.circle.fill")
                            .font(.body.weight(.medium)).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("review-save-feedback")
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    if let summary {
                        coverage(summary)
                        if summary.recordedCount > 0 {
                            energyDistribution(summary)
                            estimates(summary)
                        }
                        if !summary.eligibleDays.isEmpty {
                            mornings(summary)
                        }
                        snapshotNote(summary)
                    } else if model.isLoading {
                        ProgressView("Opening the weekly review…").accessibilityIdentifier(
                            "review-loading")
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Weekly review unavailable").font(PulseTheme.sectionTitle)
                            Text("Reload the diary to review its saved check-ins.")
                                .foregroundStyle(PulseTheme.muted).fixedSize(
                                    horizontal: false, vertical: true)
                            Button("Reload check-ins") { Task { await model.load() } }
                                .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                                    "review-reload")
                        }
                        .accessibilityIdentifier("review-unavailable")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("week-review-scroll")
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
    }

    private func heading(_ summary: WeeklyDiarySummary?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                .accessibilityIdentifier("review-sample-context")
            Text("Week in Review").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            Text(weekRangeLabel).font(.body).fixedSize(horizontal: false, vertical: true)
            if let summary {
                let horizon =
                    summary.lastIncludedDay.map {
                        "Mornings through " + DiaryPresentation.dayLabel($0, zone: model.timeZone)
                    } ?? "Week starts "
                    + DiaryPresentation.dayLabel(summary.weekStart, zone: model.timeZone)
                Text(horizon)
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("review-horizon")
            }
        }
    }

    private func coverage(_ summary: WeeklyDiarySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recorded mornings").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            if summary.eligibleDays.isEmpty {
                Text("This week has not started.").font(.body).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("review-not-started")
            } else {
                Text("\(summary.recordedCount) of \(summary.eligibleDays.count) mornings recorded")
                    .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review-coverage")
                Text("\(summary.missingDays.count) not recorded")
                    .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                        "review-missing-count")
            }
            Text("\(summary.upcomingDays.count) upcoming")
                .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                    "review-upcoming-count")
            if !summary.eligibleDays.isEmpty && summary.recordedCount == 0 {
                Text("Start with an energy rating. Sleep times are optional.")
                    .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("review-empty")
                if let day = summary.lastIncludedDay {
                    Button("Record a morning") { onOpenDay(day) }
                        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                            "review-record-morning")
                }
            }
        }
    }

    private func energyDistribution(_ summary: WeeklyDiarySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PulseRule()
            Text("Reported energy").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            ForEach(summary.energyCounts, id: \.energy) { bucket in energyRow(bucket) }
        }
    }

    private func energyRow(_ bucket: DiaryEnergyCount) -> some View {
        let label = "\(bucket.energy) · " + DiaryPresentation.energyAnchor(bucket.energy)
        let count = morningCount(bucket.count)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 5) {
                    Text(label).font(.body.weight(.medium))
                    Text(count).font(.body).monospacedDigit().foregroundStyle(PulseTheme.muted)
                }
            } else {
                HStack(spacing: 12) {
                    Text(label).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        ForEach(0..<bucket.count, id: \.self) { _ in
                            Circle().fill(PulseTheme.ink).frame(width: 7, height: 7)
                        }
                    }
                    .accessibilityHidden(true)
                    Text(count).font(.body).monospacedDigit().foregroundStyle(PulseTheme.muted)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label + ", " + count)
        .accessibilityIdentifier("review-energy-\(bucket.energy)")
    }

    private func estimates(_ summary: WeeklyDiarySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PulseRule()
            Text("Sleep-time estimates").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            Text("Completeness among the \(summary.recordedCount) recorded check-ins.")
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            ForEach(summary.estimateCounts, id: \.completeness) { bucket in
                estimateCountRow(bucket)
            }
        }
    }

    private func estimateCountRow(_ bucket: DiaryEstimateCount) -> some View {
        let title = estimateTitle(bucket.completeness)
        let count = morningCount(bucket.count)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.body).fixedSize()
                Spacer(minLength: 0)
                Text(count).font(.body).monospacedDigit().foregroundStyle(PulseTheme.muted)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body).fixedSize(horizontal: false, vertical: true)
                Text(count).font(.body).monospacedDigit().foregroundStyle(PulseTheme.muted)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore).accessibilityLabel(title + ", " + count)
        .accessibilityIdentifier("review-estimates-" + bucket.completeness.rawValue)
    }

    private func mornings(_ summary: WeeklyDiarySummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PulseRule().padding(.bottom, 16)
            Text("Mornings in this review").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader
            )
            .padding(.bottom, 8)
            Text("Open a morning to inspect or correct its check-in.")
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .padding(.bottom, 8)
            ForEach(summary.eligibleDays, id: \.self) { day in
                let record = summary.records.first { $0.entry.morningDay == day }
                morningRow(day, record: record)
                PulseRule()
            }
        }
    }

    private func morningRow(_ day: String, record: SleepEnergyRevision?) -> some View {
        let date = DiaryPresentation.dayLabel(day, zone: model.timeZone)
        let status =
            record.map { DiaryPresentation.energySummary($0.entry.energy) } ?? "Not recorded"
        return Button {
            onOpenDay(day)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(date).font(.body.weight(.medium))
                    Text(status).font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(date + ", " + status)
        .accessibilityIdentifier("review-morning-" + day)
    }

    private func snapshotNote(_ summary: WeeklyDiarySummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "Uses the latest saved version of each included morning. Later edits update this review."
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
            if let cutoff = summary.snapshotAsOf {
                Text(
                    "Diary updates through "
                        + DiaryPresentation.estimateLabel(cutoff.original, zone: model.timeZone)
                )
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("review-snapshot-time")
            }
            Text(model.timeZone).font(.subheadline).foregroundStyle(PulseTheme.muted)
        }
    }

    private func morningCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "morning" : "mornings")"
    }

    private var weekRangeLabel: String {
        let firstDay = summary?.weekStart ?? model.weekStart
        let lastDay =
            summary?.weekEnd ?? DiaryPresentation.offsetDay(firstDay, by: 6, zone: model.timeZone)
        let first = DiaryPresentation.localDate(day: firstDay, time: "12:00", zone: model.timeZone)
        let last = DiaryPresentation.localDate(day: lastDay, time: "12:00", zone: model.timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: model.timeZone) ?? .gmt
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat =
            calendar.isDate(first, equalTo: last, toGranularity: .year) ? "MMMM d" : "MMMM d, yyyy"
        let start = formatter.string(from: first)
        formatter.dateFormat =
            calendar.isDate(first, equalTo: last, toGranularity: .month)
            ? "d, yyyy" : "MMMM d, yyyy"
        return start + "–" + formatter.string(from: last)
    }

    private func estimateTitle(_ value: DiaryEstimateCompleteness) -> String {
        switch value {
        case .paired: "Both estimates"
        case .bedtimeOnly: "Bedtime only"
        case .wakeOnly: "Wake only"
        case .neither: "Neither estimate"
        }
    }
}
