import SwiftUI
import UIKit

@MainActor
struct WorkoutImportView: View {
    @ObservedObject var model: WorkoutLogModel
    let onDone: () -> Void

    @State private var scenario: WorkoutImportScenario = .stairsAndWalking

    private let scenarios: [WorkoutImportScenario] = [
        .stairsAndWalking, .strength, .delayed, .empty, .unavailable, .partial,
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isImporting, action: onDone)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            PulseRule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        introduction.id("sample-import-top")
                        if model.isImporting {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Reading sample workouts…")
                                    .font(.body).foregroundStyle(PulseTheme.muted)
                            }
                            .frame(minHeight: 52)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("sample-import-loading")
                        } else if let report = model.importReport {
                            result(report)
                        }
                        if let lastRead = model.lastSuccessfulRead {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Last successful sample read")
                                    .font(.caption).foregroundStyle(PulseTheme.muted)
                                Text(lastRead.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline).monospacedDigit()
                                    .accessibilityIdentifier("sample-import-last-read")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        if !model.isImporting, model.importReport != nil {
                            Button(
                                (model.importReport?.added ?? 0) > 0
                                    ? "Review in Today" : "Back to Today", action: onDone
                            )
                            .buttonStyle(PulseSecondaryButtonStyle())
                            .accessibilityIdentifier("sample-import-today")
                        }
                        scenarioChoices
                    }
                    .frame(maxWidth: 660, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("sample-import-scroll")
                .onChange(of: model.isImporting) { _, importing in
                    if !importing {
                        proxy.scrollTo("sample-import-top", anchor: .top)
                    }
                }
            }
            importFooter
        }
        .background(PulseTheme.paper)
        .foregroundStyle(PulseTheme.ink)
        .onChange(of: model.isImporting) { _, importing in
            if !importing, let report = model.importReport {
                UIAccessibility.post(notification: .announcement, argument: resultTitle(report))
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sample data only")
                .font(.subheadline.weight(.semibold)).foregroundStyle(PulseTheme.muted)
                .accessibilityIdentifier("sample-import-context")
            Text("Import sample workouts")
                .font(PulseTheme.pageTitle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var scenarioChoices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose a sample")
                .font(PulseTheme.sectionTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 10)
            ForEach(scenarios, id: \.self) { choice in
                Button {
                    scenario = choice
                } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(choice.title).font(.body.weight(.semibold))
                            Text(description(choice))
                                .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: scenario == choice ? "checkmark.circle.fill" : "circle")
                            .font(.title3).accessibilityHidden(true)
                    }
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isImporting)
                .accessibilityIdentifier("sample-scenario-" + identifier(choice))
                .accessibilityLabel(choice.title)
                .accessibilityValue(scenario == choice ? "Selected" : "Not selected")
                .accessibilityHint(description(choice))
                .accessibilityAddTraits(scenario == choice ? .isSelected : [])
                PulseRule()
            }
        }
    }

    private func result(_ report: WorkoutImportReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Last import result")
                .font(.caption).foregroundStyle(PulseTheme.muted)
            Text(resultTitle(report))
                .font(PulseTheme.sectionTitle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("sample-import-result")
            Text(resultExplanation(report))
                .font(.body).foregroundStyle(PulseTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("sample-import-explanation")
            VStack(alignment: .leading, spacing: 6) {
                Text("\(report.added) added")
                    .accessibilityIdentifier("sample-import-added")
                Text("\(report.repeated) already imported")
                    .accessibilityIdentifier("sample-import-repeated")
                Text("\(report.rejected) could not be imported")
                    .accessibilityIdentifier("sample-import-rejected")
                Text("\(report.unprocessed) not processed")
                    .accessibilityIdentifier("sample-import-unprocessed")
            }
            .font(.body).monospacedDigit()
            if !report.issues.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                        Text(issue.message)
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("sample-import-issue-" + issue.code)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var importFooter: some View {
        VStack(spacing: 0) {
            PulseRule()
            Button {
                let selected = scenario
                Task { await model.importSample(selected) }
            } label: {
                HStack(spacing: 10) {
                    if model.isImporting { ProgressView().tint(PulseTheme.actionInk) }
                    Text(model.isImporting ? "Importing…" : "Import samples")
                }
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(model.isImporting)
            .accessibilityIdentifier("run-sample-import")
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(PulseTheme.paper)
    }

    private func resultTitle(_ report: WorkoutImportReport) -> String {
        if report.isCancelled { return "Import stopped" }
        switch report.outcome {
        case .completed: return "Import complete"
        case .noResults: return "No sample workouts returned"
        case .unavailable: return "Sample source unavailable"
        case .failed:
            return report.added > 0 && report.unprocessed == 0
                ? "Some samples need attention" : "Import could not finish"
        }
    }

    private func resultExplanation(_ report: WorkoutImportReport) -> String {
        if report.isCancelled {
            return "The import stopped. Check the counts below before trying again."
        }
        switch report.outcome {
        case .completed:
            if report.added > 0 { return "New workouts are ready to review in Today." }
            if report.repeated > 0 {
                return "Previously imported workouts are available in Today or History."
            }
            return "The sample read finished. Check the counts below for the result."
        case .noResults:
            return "Try another sample or return to Today to log a workout manually."
        case .unavailable:
            return
                "This sample source is unavailable. Try another sample or return to Today to log a workout manually."
        case .failed:
            if report.added > 0, report.unprocessed == 0 {
                return
                    "Some workouts were added for review. The notes below explain missing details and samples that could not be imported."
            }
            return
                "The sample import did not finish. Check the counts below, then try again or return to Today."
        }
    }

    private func identifier(_ value: WorkoutImportScenario) -> String {
        switch value {
        case .stairsAndWalking: "stairs-walking"
        case .strength: "strength"
        case .delayed: "delayed"
        case .empty: "empty"
        case .unavailable: "unavailable"
        case .partial: "partial"
        }
    }

    private func description(_ value: WorkoutImportScenario) -> String {
        switch value {
        case .stairsAndWalking: "A stair stepper workout and a walk."
        case .strength: "A strength workout with no exercise details supplied."
        case .delayed: "An earlier workout that arrives on a later read."
        case .empty: "A completed read with no workouts returned."
        case .unavailable: "A source that cannot return workouts."
        case .partial: "A returned batch with samples that cannot all be imported."
        }
    }
}
