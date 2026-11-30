import SwiftUI
import UIKit

@MainActor
struct WorkoutEditorView: View {
    @ObservedObject var model: WorkoutLogModel
    let initialDraft: WorkoutDraft
    let onBack: () -> Void
    let onSaved: (WorkoutReceipt) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft: WorkoutDraft
    @State private var optionalDetails: Set<UUID>
    @State private var workoutDetailsExpanded = false
    @State private var pickingExercises = false
    @State private var localError: String?
    @State private var attemptedSave = false
    @State private var confirmDiscard = false
    @FocusState private var focus: Field?
    @AccessibilityFocusState private var headingFocused: Bool

    private enum Field: Hashable { case name(UUID), load(UUID), reps(UUID), duration }

    init(
        model: WorkoutLogModel, initialDraft: WorkoutDraft, onBack: @escaping () -> Void,
        onSaved: @escaping (WorkoutReceipt) -> Void
    ) {
        self.model = model; self.initialDraft = initialDraft
        self.onBack = onBack; self.onSaved = onSaved
        _draft = State(initialValue: initialDraft)
        _optionalDetails = State(
            initialValue: Set(
                initialDraft.exercises.filter {
                    !$0.loadKg.isEmpty || !$0.reps.isEmpty
                }.map(\.id)))
    }

    private var title: String {
        switch draft.mode {
        case .manual: "Log workout"
        case .planned: "Log planned workout"
        case .review: "Review workout"
        case .correct: "Correct workout"
        }
    }

    private var watchEntry: WorkoutHistoryEntry? {
        switch draft.mode {
        case .manual, .planned: nil
        case .review(let entry), .correct(let entry): entry.origin == "apple-watch" ? entry : nil
        }
    }

    private var saveTitle: String {
        switch draft.mode {
        case .manual, .planned, .review: "Save workout"
        case .correct: "Save changes"
        }
    }

    private var hasChanges: Bool {
        if draft.activity != initialDraft.activity || draft.startedAt != initialDraft.startedAt
            || draft.durationMinutes != initialDraft.durationMinutes
            || draft.feeling != initialDraft.feeling
            || draft.exercises.count != initialDraft.exercises.count
        {
            return true
        }
        return draft.exercises != initialDraft.exercises
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isSaving) {
                    focus = nil
                    if hasChanges { confirmDiscard = true } else { onBack() }
                }
                Spacer()
                PulseBrand()
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            PulseRule()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        Text(title).font(PulseTheme.pageTitle)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($headingFocused)
                        if case .planned(let item) = draft.mode {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(
                                    item.session.strengthFocus.map { $0.capitalized + " plan" }
                                        ?? "From your training plan"
                                )
                                .font(.subheadline.weight(.semibold))
                                Text(
                                    "Confirm what you did. You can change the time, activity and effort."
                                )
                                .font(.subheadline).foregroundStyle(PulseTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityIdentifier("planned-workout-context")
                        }
                        if let entry = watchEntry {
                            WatchFacts(entry: entry, testIDs: true)
                                .padding(20)
                                .background(
                                    PulseTheme.watch, in: RoundedRectangle(cornerRadius: 14))
                        } else {
                            sessionFields
                        }
                        if let error = localError ?? model.saveError {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(error).foregroundStyle(PulseTheme.danger).font(
                                    .body.weight(.medium))
                                if model.saveError != nil {
                                    Text("Your entries are still here. Try saving again.")
                                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("save-error")
                            .id("workout-save-error")
                        }
                        exercises
                        effort
                    }
                    .frame(maxWidth: 660, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .disabled(model.isSaving)
                }
                .accessibilityIdentifier("workout-editor-scroll")
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: localError ?? model.saveError) { _, message in
                    if message != nil {
                        scroll.scrollTo("workout-save-error", anchor: .center)
                    }
                }
            }
            saveFooter
        }
        .background(PulseTheme.paper)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focus = nil
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }.accessibilityIdentifier("keyboard-done")
            }
        }
        .sheet(isPresented: $pickingExercises) {
            ExercisePickerView(
                recents: model.recentExercises,
                favoriteIDs: $model.favoriteExerciseIDs,
                existingIDs: Set(draft.exercises.compactMap(\.catalogID)),
                onAdd: { selected in
                    appendCatalogExercises(selected)
                    pickingExercises = false
                },
                onCustom: { name, selected in
                    appendCatalogExercises(selected)
                    draft.exercises.append(ExerciseDraft(name: name))
                    pickingExercises = false
                },
                onCancel: { pickingExercises = false }
            )
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            "Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive) { onBack() }
            Button("Keep editing", role: .cancel) {}
        }
        .onAppear { headingFocused = true }
        .onChange(of: localError) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
        .onChange(of: model.saveError) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private func appendCatalogExercises(_ selection: [CatalogExercise]) {
        draft.exercises.append(
            contentsOf: selection.map { ExerciseDraft(name: $0.name, catalogID: $0.id) })
    }

    private var saveFooter: some View {
        VStack(spacing: 0) {
            PulseRule()
            Button(action: save) {
                HStack(spacing: 10) {
                    if model.isSaving { ProgressView().tint(PulseTheme.actionInk) }
                    Text(model.isSaving ? "Saving…" : saveTitle)
                }
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(model.isSaving)
            .accessibilityIdentifier("save-workout")
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(PulseTheme.paper)
    }

    private var sessionFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Activity").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Manual").font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                Picker("Activity", selection: $draft.activity) {
                    ForEach(PulseFormat.activities, id: \.rawValue) { activity in
                        Text(PulseFormat.activity(activity)).tag(activity)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 10)
                .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("workout-activity")
            }
            Button {
                workoutDetailsExpanded.toggle()
            } label: {
                HStack {
                    Text("Workout details").font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: workoutDetailsExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workout-details")
            .accessibilityValue(workoutDetailsExpanded ? "Expanded" : "Collapsed")
            if workoutDetailsExpanded {
                DatePicker(
                    "Started", selection: $draft.startedAt,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .datePickerStyle(.compact)
                .frame(minHeight: 44)
                .accessibilityIdentifier("workout-start")
                VStack(alignment: .leading, spacing: 7) {
                    Text("Duration in minutes (optional)").font(.subheadline.weight(.semibold))
                    TextField(
                        "Not recorded", text: $draft.durationMinutes,
                        prompt: Text("Not recorded").foregroundColor(PulseTheme.muted)
                    )
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .duration)
                    .accessibilityLabel("Duration in minutes, optional")
                    .accessibilityIdentifier("workout-duration")
                    .modifier(PulseInput())
                }
            }
        }
    }

    private var exercises: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exercises").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            ForEach($draft.exercises) { $exercise in
                let index = draft.exercises.firstIndex(where: { $0.id == exercise.id }) ?? 0
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Exercise \(index + 1)").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button {
                            focus = nil
                            draft.exercises.removeAll(where: { $0.id == exercise.id })
                        } label: {
                            Text("Remove").font(.subheadline)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain).foregroundStyle(PulseTheme.muted)
                        .accessibilityLabel("Remove exercise \(index + 1)")
                    }
                    if let id = exercise.catalogID {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(exercise.name)
                                .font(.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("exercise-catalog-name-\(index)")
                            if let match = ExerciseCatalog.exercise(id: id) {
                                Text(match.equipment)
                                    .font(.subheadline)
                                    .foregroundStyle(PulseTheme.muted)
                            }
                        }
                    } else {
                        TextField(
                            "Exercise name", text: $exercise.name,
                            prompt: Text("Exercise name").foregroundColor(PulseTheme.muted)
                        )
                        .textInputAutocapitalization(.sentences)
                        .submitLabel(.done)
                        .focused($focus, equals: .name(exercise.id))
                        .onSubmit { focus = nil }
                        .accessibilityLabel("Exercise name")
                        .accessibilityIdentifier("exercise-name-\(index)")
                        .modifier(PulseInput())
                    }
                    if attemptedSave && needsName(exercise) {
                        Text("Name the exercise with recorded details.")
                            .font(.subheadline).foregroundStyle(PulseTheme.danger)
                            .accessibilityIdentifier("exercise-error-\(index)")
                    }
                    WorkoutExerciseSetsEditor(exercise: $exercise, exerciseIndex: index)
                    Button {
                        if optionalDetails.contains(exercise.id) {
                            optionalDetails.remove(exercise.id)
                        } else {
                            optionalDetails.insert(exercise.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text("Exercise-level load and reps").font(.subheadline.weight(.medium))
                            Spacer()
                            Image(
                                systemName: optionalDetails.contains(exercise.id)
                                    ? "chevron.down" : "chevron.right"
                            )
                            .font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("exercise-details-\(index)")
                    .accessibilityValue(
                        optionalDetails.contains(exercise.id) ? "Expanded" : "Collapsed")
                    if optionalDetails.contains(exercise.id) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(
                                "These exercise-level values have no recorded set count. They stay separate from actual sets."
                            )
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Load in kg").font(.subheadline)
                                TextField(
                                    "Not recorded", text: $exercise.loadKg,
                                    prompt: Text("Not recorded").foregroundColor(PulseTheme.muted)
                                )
                                .keyboardType(.decimalPad)
                                .focused($focus, equals: .load(exercise.id))
                                .accessibilityLabel("Load in kilograms, optional")
                                .accessibilityIdentifier("exercise-load-\(index)")
                                .modifier(PulseInput())
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Reps").font(.subheadline)
                                TextField(
                                    "Not recorded", text: $exercise.reps,
                                    prompt: Text("Not recorded").foregroundColor(PulseTheme.muted)
                                )
                                .keyboardType(.numberPad)
                                .focused($focus, equals: .reps(exercise.id))
                                .accessibilityLabel("Repetitions, optional")
                                .accessibilityIdentifier("exercise-reps-\(index)")
                                .modifier(PulseInput())
                            }
                        }
                    }
                    PulseRule()
                }
            }
            Button {
                focus = nil
                pickingExercises = true
            } label: {
                Label("Add exercises", systemImage: "plus")
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("add-exercises")
        }
    }

    private var effort: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How did it feel?").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { feelingButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { feelingButtons }
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder private var feelingButtons: some View {
        ForEach(PulseFormat.feelings, id: \.rawValue) { feeling in
            let selected = draft.feeling == feeling
            Button {
                draft.feeling = selected ? nil : feeling
            } label: {
                HStack(spacing: 7) {
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(PulseFormat.feeling(feeling))
                }
                .font(.body.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(minWidth: 44, minHeight: 44)
                .background(
                    selected ? PulseTheme.ink : PulseTheme.surface,
                    in: RoundedRectangle(cornerRadius: 9)
                )
                .foregroundStyle(selected ? PulseTheme.paper : PulseTheme.ink)
                .overlay(
                    RoundedRectangle(cornerRadius: 9).strokeBorder(
                        selected ? PulseTheme.ink : PulseTheme.rule, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feeling-" + feeling.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(selected ? "Selected" : "Not selected")
        }
    }

    private func needsName(_ exercise: ExerciseDraft) -> Bool { exercise.needsName }

    private func save() {
        guard !model.isSaving else { return }
        attemptedSave = true
        localError = nil
        model.clearSaveError()
        if let invalid = draft.exercises.first(where: needsName) {
            localError = "Name the exercise with recorded details, or remove that exercise."
            focus = .name(invalid.id)
            return
        }
        focus = nil
        Task { @MainActor in
            if let receipt = await model.save(draft) { onSaved(receipt) }
        }
    }
}

private struct PulseInput: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.body)
            .foregroundStyle(PulseTheme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(minHeight: 46)
            .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PulseTheme.rule, lineWidth: 1))
    }
}
