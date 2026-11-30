import SwiftUI
import UIKit

@MainActor
struct WorkoutExerciseSetsEditor: View {
    @Binding var exercise: ExerciseDraft
    let exerciseIndex: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Actual sets (optional)").font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if (exercise.sets ?? []).isEmpty {
                Text(exercise.sets == nil ? "Set details not recorded." : "No set records.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("exercise-sets-status-\(exerciseIndex)")
            } else {
                Text("Only the sets you record are saved. Leave any unknown value blank.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array((exercise.sets ?? []).indices), id: \.self) { index in
                setRow(at: index)
            }
            Button {
                endEditing()
                exercise.addSet()
            } label: {
                Label("Add a set", systemImage: "plus")
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .disabled((exercise.sets?.count ?? 0) >= 200)
            .accessibilityLabel("Add a set to exercise \(exerciseIndex + 1)")
            .accessibilityIdentifier("add-set-\(exerciseIndex)")
        }
    }

    private func binding(at index: Int) -> Binding<WorkoutSetDraft> {
        Binding(
            get: {
                guard let sets = exercise.sets, sets.indices.contains(index) else {
                    return WorkoutSetDraft(id: "removed-row")
                }
                return sets[index]
            },
            set: { value in
                guard exercise.sets?.indices.contains(index) == true else { return }
                exercise.sets![index] = value
            })
    }

    private func setRow(at index: Int) -> some View {
        let row = binding(at: index)
        let prefix = "\(exerciseIndex)-\(index)"
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Set \(index + 1)").font(.body.weight(.semibold))
                Spacer()
                Button("Remove") {
                    endEditing(); exercise.removeSet(at: index)
                }
                .font(.subheadline).frame(minWidth: 44, minHeight: 44)
                .buttonStyle(.plain).foregroundStyle(PulseTheme.muted)
                .accessibilityLabel("Remove set \(index + 1) from exercise \(exerciseIndex + 1)")
                .accessibilityIdentifier("remove-set-" + prefix)
            }
            Picker("Reps", selection: row.repMode) {
                ForEach(WorkoutSetRepMode.allCases, id: \.rawValue) { mode in
                    Text(mode.title).tag(mode)
                        .accessibilityIdentifier("set-mode-\(mode.rawValue)-" + prefix)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityLabel("Reps for set \(index + 1)")
            .accessibilityValue(row.wrappedValue.repMode.title)
            .accessibilityIdentifier("set-rep-mode-" + prefix)
            if row.wrappedValue.repMode == .exact {
                field("Reps (optional)", value: row.reps, id: "set-reps-" + prefix, decimal: false)
            } else if row.wrappedValue.repMode == .range {
                Text("The range you reported, not an intended target.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                field(
                    "Lower reported reps", value: row.rangeLower, id: "set-range-lower-" + prefix,
                    decimal: false)
                field(
                    "Upper reported reps", value: row.rangeUpper, id: "set-range-upper-" + prefix,
                    decimal: false)
            }
            field(
                "Load in kg (optional)", value: row.loadKg, id: "set-load-" + prefix, decimal: true)
            HStack(spacing: 12) {
                Button {
                    endEditing(); exercise.moveSet(at: index, by: -1)
                } label: {
                    Label("Move up", systemImage: "arrow.up").frame(minHeight: 44).contentShape(
                        Rectangle())
                }
                .disabled(index == 0)
                .accessibilityLabel("Move set \(index + 1) up")
                .accessibilityIdentifier("move-set-up-" + prefix)
                Spacer(minLength: 0)
                Button {
                    endEditing(); exercise.moveSet(at: index, by: 1)
                } label: {
                    Label("Move down", systemImage: "arrow.down").frame(minHeight: 44).contentShape(
                        Rectangle())
                }
                .disabled(index == (exercise.sets?.count ?? 0) - 1)
                .accessibilityLabel("Move set \(index + 1) down")
                .accessibilityIdentifier("move-set-down-" + prefix)
            }
            .font(.subheadline).buttonStyle(.plain)
            .frame(minHeight: 44)
        }
        .padding(14)
        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("actual-set-" + prefix)
    }
    private func field(_ title: String, value: Binding<String>, id: String, decimal: Bool)
        -> some View
    {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline)
            TextField(
                "Not recorded", text: value,
                prompt: Text("Not recorded").foregroundColor(PulseTheme.muted)
            )
            .font(.body).foregroundStyle(PulseTheme.ink)
            .keyboardType(decimal ? .decimalPad : .numberPad)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(minHeight: 46)
            .background(PulseTheme.paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PulseTheme.rule, lineWidth: 1))
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
        }
    }
    private func endEditing() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

@MainActor
struct WorkoutSetHistory: View {
    let exercise: WorkoutExercise
    let exerciseIndex: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sets = exercise.sets, !sets.isEmpty {
                Text("Actual sets").font(.subheadline.weight(.semibold))
                ForEach(Array(sets.enumerated()), id: \.offset) { index, set in
                    Text(
                        "Set \(index + 1): " + reportedReps(set) + " · "
                            + PulseFormat.load(set.loadKg)
                    )
                    .font(.subheadline).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session-set-\(exerciseIndex)-\(index)")
                }
                Text("Only the sets you recorded are shown.")
                    .font(.caption).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(exercise.sets == nil ? "Set details not recorded" : "No set records")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("session-exercise-sets-status-\(exerciseIndex)")
            }
        }
    }
    private func reportedReps(_ set: WorkoutSet) -> String {
        if let reps = set.reps { return "\(reps) reps" }
        if let range = set.reportedRepRange { return "\(range.lower)–\(range.upper) reps reported" }
        return "Reps not recorded"
    }
}
