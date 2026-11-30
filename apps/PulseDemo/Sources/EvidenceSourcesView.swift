import SwiftUI
import UIKit

@MainActor
struct EvidenceSourcesView: View {
    @ObservedObject var model: WorkoutLogModel
    let onBack: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scenario: SampleEvidenceScenario = .initial
    @State private var selectedFamily: EvidenceFamilySelection?

    private let families: [EvidenceFamily] = [
        .workout, .vo2Max, .heartRate, .restingHeartRate, .hrvSDNN, .dailySteps,
    ]
    private let scenarios: [SampleEvidenceScenario] = [
        .initial, .replay, .lateAndReplacement, .deleteLatest, .empty, .unavailable, .partial,
        .staleClock,
    ]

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
                            PulseTheme.muted
                        )
                        .accessibilityIdentifier("evidence-sources-context")
                        Text("Sources & Coverage").font(PulseTheme.pageTitle)
                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(
                                .isHeader)
                        Text("February 1–28, 2035 · America/Mazatlan")
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(
                            "Observed samples describe this period. They do not measure how long the Watch was worn."
                        )
                        .font(.body).foregroundStyle(PulseTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(families, id: \.rawValue) { family in
                            familyRow(family)
                            PulseRule()
                        }
                    }
                    if model.isRefreshingEvidence {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Reading sample evidence…").foregroundStyle(PulseTheme.muted)
                        }
                        .frame(minHeight: 52)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("evidence-loading")
                    } else if let report = model.evidenceReport {
                        refreshResult(report)
                    }
                    if let error = model.lastEvidenceError {
                        Text(error).font(.body).foregroundStyle(PulseTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("evidence-refresh-error")
                    }
                    sampleControls
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("evidence-sources-scroll")
            VStack(spacing: 0) {
                PulseRule()
                Button {
                    let selected = scenario
                    Task { await model.refreshEvidence(selected) }
                } label: {
                    HStack(spacing: 10) {
                        if model.isRefreshingEvidence { ProgressView().tint(PulseTheme.actionInk) }
                        Text(model.isRefreshingEvidence ? "Reading…" : "Read sample evidence")
                    }
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(model.isRefreshingEvidence)
                .accessibilityIdentifier("read-sample-evidence")
                .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .background(PulseTheme.paper)
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .sheet(item: $selectedFamily) { selected in
            EvidenceFamilyDetail(model: model, family: selected.family)
                .dynamicTypeSize(dynamicTypeSize)
        }
        .onChange(of: model.isRefreshingEvidence) { _, reading in
            if !reading, let report = model.evidenceReport {
                UIAccessibility.post(
                    notification: .announcement, argument: EvidenceRefreshPresentation.title(report)
                )
            }
        }
    }

    private func familyRow(_ family: EvidenceFamily) -> some View {
        let coverage = model.evidenceSnapshot?.coverage.first { $0.family == family }
        let records = EvidencePresentation.records(model.evidenceSnapshot, family: family)
        let attempt = model.evidenceReport?.outcomes.last {
            $0.feedID == EvidenceRefreshPresentation.feedID(family)
        }
        return Button {
            selectedFamily = EvidenceFamilySelection(family: family)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(EvidencePresentation.familyTitle(family)).font(.body.weight(.semibold))
                    Text(EvidenceRefreshPresentation.count(records, family: family))
                        .font(.body).monospacedDigit()
                        .accessibilityIdentifier("evidence-count-" + family.rawValue)
                    Text(
                        coverage?.latestOccurrence.map {
                            "Latest sample: " + EvidencePresentation.date($0.date)
                        }
                            ?? "No observed samples in this period"
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text(EvidencePresentation.freshness(coverage, now: model.evidenceNow))
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    if let attempt, let status = EvidenceRefreshPresentation.attention(attempt) {
                        Text(status).font(.subheadline.weight(.medium))
                    }
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 17).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("evidence-family-" + family.rawValue)
    }

    private var sampleControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sample scenario").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            Menu {
                ForEach(Array(scenarios.enumerated()), id: \.offset) { _, option in
                    Button(option.title) { scenario = option }
                        .accessibilityIdentifier(
                            "evidence-scenario-" + EvidenceRefreshPresentation.scenarioID(option))
                }
            } label: {
                Label(scenario.title, systemImage: "chevron.up.chevron.down")
                    .font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .disabled(model.isRefreshingEvidence)
            .accessibilityIdentifier("evidence-scenario-menu")
            .accessibilityValue(scenario.title)
            Text(
                "These scenarios use generated records. Apple Health is not connected by this sample read."
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func refreshResult(_ report: EvidenceRefreshReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last sample attempt").font(.caption).foregroundStyle(PulseTheme.muted)
            Text(report.scenario.title).font(.subheadline).foregroundStyle(PulseTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("evidence-result-scenario")
            Text(EvidenceRefreshPresentation.title(report)).font(PulseTheme.sectionTitle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("evidence-refresh-result")
            Text(EvidenceRefreshPresentation.summary(report)).font(.body).foregroundStyle(
                PulseTheme.muted
            )
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("evidence-refresh-summary")
            Text(EvidencePresentation.date(report.attemptedAt)).font(.subheadline).foregroundStyle(
                PulseTheme.muted
            )
            .accessibilityIdentifier("evidence-attempt-time")
            ForEach(Array(report.outcomes.enumerated()), id: \.offset) { _, outcome in
                if let attention = EvidenceRefreshPresentation.attention(outcome) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(
                            EvidenceRefreshPresentation.familyTitle(feedID: outcome.feedID) + ": "
                                + attention
                        )
                        .font(.body.weight(.medium))
                        if let message = outcome.message {
                            Text(message).font(.subheadline).foregroundStyle(PulseTheme.muted)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("evidence-outcome-" + outcome.feedID)
                }
            }
        }
    }
}

struct EvidenceFamilySelection: Identifiable {
    let family: EvidenceFamily
    var id: String { family.rawValue }
}

@MainActor
struct EvidenceFamilyDetail: View {
    @ObservedObject var model: WorkoutLogModel
    let family: EvidenceFamily
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selection: EvidenceSampleSelection?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text(EvidencePresentation.familyTitle(family)).font(PulseTheme.pageTitle)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(
                            .isHeader)
                    let coverage = model.evidenceSnapshot?.coverage.first { $0.family == family }
                    Text(EvidencePresentation.freshness(coverage, now: model.evidenceNow))
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    let records = EvidencePresentation.records(
                        model.evidenceSnapshot, family: family)
                    if records.isEmpty {
                        Text("No samples in this period.").foregroundStyle(PulseTheme.muted)
                    }
                    ForEach(records, id: \.observation.key.storageKey) { record in
                        EvidenceSampleRow(record: record) {
                            selection = EvidenceSampleSelection(record)
                        }
                        PulseRule()
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("evidence-family-scroll")
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle("Observed samples").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("evidence-family-done")
                }
            }
        }
        .tint(PulseTheme.ink)
        .sheet(item: $selection) { selected in
            EvidenceSampleDetail(model: model, selected: selected)
                .dynamicTypeSize(dynamicTypeSize)
        }
    }
}

enum EvidenceRefreshPresentation {
    static func scenarioID(_ scenario: SampleEvidenceScenario) -> String {
        switch scenario {
        case .initial: "initial"
        case .replay: "replay"
        case .lateAndReplacement: "late-replacement"
        case .deleteLatest: "delete-latest"
        case .empty: "empty"
        case .unavailable: "unavailable"
        case .partial: "partial"
        case .staleClock: "stale-clock"
        }
    }

    static func feedID(_ family: EvidenceFamily) -> String {
        switch family {
        case .workout: "workouts-1"
        case .vo2Max: "vo2-1"
        case .heartRate: "heart-1"
        case .restingHeartRate: "resting-1"
        case .hrvSDNN: "sdnn-1"
        case .dailySteps: "steps-1"
        }
    }

    static func familyTitle(feedID: String) -> String {
        let families: [EvidenceFamily] = [
            .workout, .vo2Max, .heartRate, .restingHeartRate, .hrvSDNN, .dailySteps,
        ]
        return families.first { self.feedID($0) == feedID }.map(EvidencePresentation.familyTitle)
            ?? "Sample source"
    }

    static func title(_ report: EvidenceRefreshReport) -> String {
        if case .staleClock = report.scenario { return "Sample clock advanced" }
        if !report.outcomes.isEmpty,
            report.outcomes.allSatisfy({
                if case .replayed = $0.status { return true }; return false
            })
        {
            return "Page already processed"
        }
        let problems = report.outcomes.filter { attention($0) != nil }
        if !problems.isEmpty {
            if problems.count < report.outcomes.count { return "Some sources need attention" }
            if problems.allSatisfy({
                if case .unavailable = $0.status { return true }; return false
            }) {
                return "Sample source unavailable"
            }
            return "Couldn’t finish this read"
        }
        if case .empty = report.scenario { return "No new samples" }
        return "Sample refresh complete"
    }

    static func summary(_ report: EvidenceRefreshReport) -> String {
        if case .staleClock = report.scenario {
            return
                "No read was performed. Sample dates and the last successful refresh remain unchanged."
        }
        let committed = report.outcomes.filter {
            if case .committed = $0.status { return true }; return false
        }.count
        let replayed = report.outcomes.filter {
            if case .replayed = $0.status { return true }; return false
        }.count
        let failed = report.outcomes.filter { attention($0) != nil }.count
        if committed == 0, replayed > 0, failed == 0 {
            return "Previously accepted pages were replayed. No duplicate observations were added."
        }
        if case .empty = report.scenario, failed == 0 {
            return
                "The sample read returned no new observations. Existing samples remain visible. This does not confirm Health access."
        }
        return
            "\(committed) source reads applied · \(replayed) replayed · \(failed) unavailable or failed."
    }

    static func attention(_ outcome: EvidenceRefreshOutcome) -> String? {
        switch outcome.status {
        case .committed, .replayed: nil
        case .unavailable: "Sample source unavailable"
        case .failed: "Couldn’t finish this read"
        }
    }

    static func count(_ records: [EvidenceRecord], family: EvidenceFamily) -> String {
        let number = records.count
        let noun: String
        switch family {
        case .workout: noun = number == 1 ? "workout" : "workouts"
        case .vo2Max, .restingHeartRate: noun = number == 1 ? "estimate" : "estimates"
        case .heartRate, .hrvSDNN: noun = number == 1 ? "sample" : "samples"
        case .dailySteps:
            let known = records.filter {
                if case .dailySteps(let steps) = $0.observation.payload {
                    return steps.total != nil
                }; return false
            }.count
            if known == 0, number > 0 { return "Daily total unavailable" }
            return "\(known) \(known == 1 ? "daily total" : "daily totals")"
                + (known < number ? " · \(number - known) unknown" : "")
        }
        return "\(number) \(noun)"
    }
}
