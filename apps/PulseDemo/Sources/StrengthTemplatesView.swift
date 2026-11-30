import SwiftUI

struct StrengthTemplatesView: View {
    let onBack: () -> Void
    let onStartDraft: ([CatalogExercise]) -> Void

    @State private var focus: StrengthFocus = .push
    @State private var replacements: [String: String] = [:]
    @Environment(\.dynamicTypeSize) private var textSize

    private var preview: StrengthTemplatePreview? {
        try? StrengthTemplates.preview(
            focus: focus, replacements: replacements, exercise: ExerciseCatalog.exercise(id:))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(action: onBack)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            let current = preview
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text("Strength templates").font(PulseTheme.pageTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(
                        "Choose an example and swap exercises by movement. The targets are shown in the template."
                    )
                    .foregroundStyle(PulseTheme.muted)
                    focusPicker
                    if let current {
                        ForEach(current.options, id: \.slot.id) { option in
                            PulseRule()
                            exercise(option)
                        }
                    } else {
                        Text(
                            "The required exercises could not be opened. Back returns to the manual workout log."
                        )
                        .foregroundStyle(PulseTheme.danger)
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("strength-templates-scroll")
            if let current {
                PulseRule()
                Button("Open workout draft") { onStartDraft(current.exerciseList) }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .accessibilityIdentifier("strength-template-open-draft")
                    .accessibilityHint(
                        "Copy the exercise names. Record sets and loads after training.")
            }
        }
        .background(PulseTheme.paper)
        .foregroundStyle(PulseTheme.ink)
        .onChange(of: focus) { _, _ in replacements = [:] }
    }

    @ViewBuilder private var focusPicker: some View {
        let picker = Picker("Training focus", selection: $focus) {
            ForEach(StrengthFocus.allCases) { choice in Text(choice.title).tag(choice) }
        }
        if textSize.isAccessibilitySize {
            picker.pickerStyle(.menu).accessibilityIdentifier("strength-template-focus")
        } else {
            picker.pickerStyle(.segmented).accessibilityIdentifier("strength-template-focus")
        }
    }

    private func exercise(_ option: StrengthTemplateOption) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(option.slot.movement).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(option.selected.name).font(PulseTheme.sectionTitle)
                .accessibilityIdentifier("strength-template-exercise-" + option.slot.id)
            Text(option.selected.equipment).font(.subheadline)
            Text(
                "Target · \(option.slot.setCount) sets · \(option.slot.repRange.lowerBound)–\(option.slot.repRange.upperBound) reps"
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted)
            .accessibilityIdentifier("strength-template-target-" + option.slot.id)
            if option.choices.count > 1 {
                Menu {
                    ForEach(option.choices) { choice in
                        Button(choice.name) { replacements[option.slot.id] = choice.id }
                            .accessibilityIdentifier("strength-template-option-" + choice.id)
                    }
                } label: {
                    Label("Choose another exercise", systemImage: "arrow.triangle.swap")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("strength-template-swaps-" + option.slot.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
