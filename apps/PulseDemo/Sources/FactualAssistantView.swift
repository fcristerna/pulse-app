import SwiftUI
import UIKit

@MainActor
struct FactualAssistantView: View {
    @ObservedObject var model: FactualAssistantModel
    let onBack: () -> Void
    let onOpenSource: (AssistantSource) -> Void
    @FocusState private var inputFocused: Bool
    @State private var selected: AssistantSavedRecord?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: false) {
                    model.clear(); onBack()
                }
                Spacer(); PulseBrand()
            }.padding(.horizontal, 20).padding(.vertical, 8)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Ask Pulse").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                    Text("Sample history · through " + model.referenceDay)
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        .accessibilityIdentifier("assistant-sample-context")
                    if let selected {
                        sourceDetail(selected)
                    } else {
                        if let question = model.question {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Your question").font(.caption.weight(.semibold))
                                    .foregroundStyle(PulseTheme.muted)
                                Text(verbatim: question).font(.body).fixedSize(
                                    horizontal: false, vertical: true)
                            }.accessibilityIdentifier("assistant-question")
                        }
                        if model.isLoading {
                            ProgressView("Reading saved records…").accessibilityIdentifier(
                                "assistant-loading")
                        } else if let response = model.response {
                            result(response)
                        } else {
                            examples
                        }
                    }
                    Text(verbatim: model.timeZone).font(.caption).foregroundStyle(PulseTheme.muted)
                }.frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .id(selected?.sourceID)
            .accessibilityIdentifier("assistant-scroll")
            .scrollDismissesKeyboard(.interactively)
            if case nil = selected { composer }
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer();
                Button("Done") { inputFocused = false }.accessibilityIdentifier(
                    "assistant-keyboard-done")
            }
        }
        .onDisappear { model.clear() }
    }
    private var examples: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find a dated record").font(PulseTheme.sectionTitle)
            Text("Ask in English or Spanish about saved workouts, morning energy or weight.")
                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            example("Workouts this week", text: "show workouts this week", id: "workouts")
            example("Morning energy today", text: "show energy today", id: "energy")
            example("Weight in the last 7 days", text: "show weight last 7 days", id: "weight")
        }
    }
    private func example(_ title: String, text: String, id: String) -> some View {
        Button {
            inputFocused = false; Task { await model.submit(text) }
        } label: {
            HStack {
                Text(title); Spacer(); Image(systemName: "arrow.up.left")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
            "assistant-example-" + id)
    }
    private var composer: some View {
        VStack(spacing: 10) {
            PulseRule()
            TextField("Ask about a date or week", text: $model.input, axis: .vertical)
                .font(.body).lineLimit(1...3).textInputAutocapitalization(.sentences)
                .autocorrectionDisabled()
                .focused($inputFocused).submitLabel(.search)
                .onSubmit { ask() }
                .padding(12).background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PulseTheme.rule))
                .accessibilityLabel("Question in English or Spanish").accessibilityIdentifier(
                    "assistant-input")
            HStack(spacing: 12) {
                Button("Clear") {
                    selected = nil; model.clear()
                }
                .buttonStyle(PulseSecondaryButtonStyle()).accessibilityLabel("Clear question")
                .accessibilityIdentifier("assistant-clear")
                Button("Ask") { ask() }.buttonStyle(PulsePrimaryButtonStyle())
                    .disabled(
                        model.isLoading
                            || model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("assistant-submit")
            }
        }.padding(.horizontal, 20).padding(.bottom, 10)
    }
    private func ask() { inputFocused = false; Task { await model.submit() } }
    @ViewBuilder private func result(_ response: AssistantPresentation) -> some View {
        switch response {
        case .answer(let source): answer(source)
        case .draft(let proposal): draft(proposal)
        case .clarification(let reason):
            message(
                "A little more detail", FactualAssistantModel.clarification(reason),
                id: "assistant-clarification")
        case .unsupported:
            message(
                "This request is outside the saved-history tools",
                "Ask for dated workouts, morning energy or weight. Changes and advice are handled outside this screen.",
                id: "assistant-unsupported")
        case .invalidRequest:
            message(
                "The question could not be read",
                "Use a specific date and one source, then try again.", id: "assistant-invalid")
        }
    }
    private func message(_ title: String, _ body: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(PulseTheme.sectionTitle).accessibilityIdentifier(id)
            Text(body).font(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("assistant-message")
        }
    }
    @ViewBuilder private func answer(_ source: AssistantSourceRead) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(
                source.query.startDay == source.query.endDay
                    ? source.query.startDay : source.query.startDay + " – " + source.query.endDay
            )
            .font(.subheadline.weight(.semibold)).accessibilityIdentifier("assistant-result-range")
            switch source.state {
            case .unavailable:
                message(
                    "Source unavailable",
                    source.explanation ?? "This source could not be read completely.",
                    id: "assistant-unavailable")
                openSource(source.query.source)
            case .empty:
                message(
                    "No records in this range",
                    "The saved source returned no matching records for these dates.",
                    id: "assistant-empty")
            case .available:
                Text(
                    "\(source.records.count) saved \(source.records.count == 1 ? "record" : "records")"
                )
                .font(PulseTheme.sectionTitle).accessibilityIdentifier("assistant-results")
                ForEach(Array(source.records.enumerated()), id: \.offset) { index, record in
                    Button {
                        selected = record
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(record.title).font(.body.weight(.semibold))
                            Text(record.day).font(.subheadline).foregroundStyle(PulseTheme.muted)
                            Text("Revision \(record.revision)").font(.caption).foregroundStyle(
                                PulseTheme.muted)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(14)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).background(
                        PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10).stroke(PulseTheme.rule).allowsHitTesting(
                            false)
                    )
                    .accessibilityIdentifier("assistant-record-\(index)")
                }
            }
            if let observed = source.observedAtUTC {
                Text("Source read: " + observed).font(.caption).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func sourceDetail(_ record: AssistantSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                selected = nil
            } label: {
                Label("Back to results", systemImage: "chevron.left")
            }
            .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                "assistant-back-results")
            Text(record.title).font(PulseTheme.sectionTitle)
            field("Local date", record.day, id: "assistant-source-day")
            ForEach(Array(record.fields.enumerated()), id: \.offset) { index, value in
                field(value.label, value.value, id: "assistant-source-field-\(index)")
            }
            field("Saved record ID", record.sourceID, id: "assistant-source-id")
            field("Revision", String(record.revision), id: "assistant-source-revision")
            if let update = record.recordedUpdateUTC {
                field("Recorded update (stored UTC)", update, id: "assistant-source-update")
            }
            ForEach(Array(record.notes.enumerated()), id: \.offset) { _, note in
                VStack(alignment: .leading, spacing: 5) {
                    Text("Entered source text").font(.caption.weight(.semibold)).foregroundStyle(
                        PulseTheme.muted)
                    Text(verbatim: note).font(.body).fixedSize(horizontal: false, vertical: true)
                }
            }
            openSource(record.source)
        }
    }
    private func field(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(PulseTheme.muted)
            Text(verbatim: value).font(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }
    private func draft(_ proposal: AssistantDraftProposal) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Draft — not saved").font(PulseTheme.sectionTitle).accessibilityIdentifier(
                "assistant-draft")
            field("Proposed date", proposal.day, id: "assistant-draft-day")
            field(
                "Proposed value",
                proposal.value + " " + (proposal.unit == "rating_1_to_5" ? "/ 5" : proposal.unit),
                id: "assistant-draft-value")
            Text(proposal.confirmationNotice).font(.body).fixedSize(
                horizontal: false, vertical: true
            )
            .accessibilityIdentifier("assistant-draft-confirmation")
            if proposal.unresolvedFields.contains("measurement_time") {
                Text("Measurement time still needs to be supplied.").font(.subheadline)
                    .foregroundStyle(PulseTheme.muted)
            }
            Text(
                "Use the source form to enter and confirm the original fact. Nothing is saved here."
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
            openSource(proposal.source)
        }
    }
    private func openSource(_ source: AssistantSource) -> some View {
        let name =
            source == .weight ? "Body Progress" : source == .energy ? "Sleep & Energy" : "History"
        return Button("Open " + name) {
            inputFocused = false; model.clear(); onOpenSource(source)
        }
        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("assistant-open-source")
    }
}
