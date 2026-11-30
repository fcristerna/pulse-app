import Foundation

enum StrengthFocus: String, CaseIterable, Identifiable {
    case push, pull, legs
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

struct StrengthTemplateSlot: Identifiable {
    let id: String
    let movement: String
    let catalogIDs: [String]
    let setCount: Int
    let repRange: ClosedRange<Int>
}

struct StrengthTemplateOption {
    let slot: StrengthTemplateSlot
    let choices: [CatalogExercise]
    let selected: CatalogExercise
}

struct StrengthTemplatePreview {
    let intended: WorkoutSessionTarget
    let options: [StrengthTemplateOption]

    var exerciseList: [CatalogExercise] { options.map(\.selected) }
}

enum StrengthTemplateError: Error { case incompleteCatalog, unsupportedSwap }

enum StrengthTemplates {
    static let revision = 1

    static func slots(_ focus: StrengthFocus) -> [StrengthTemplateSlot] {
        switch focus {
        case .push:
            [
                slot(
                    "press", "Horizontal press",
                    [
                        "barbell-bench-press", "dumbbell-bench-press", "machine-chest-press",
                        "push-up",
                    ]),
                slot(
                    "overhead", "Overhead press",
                    ["dumbbell-overhead-press", "barbell-overhead-press", "machine-shoulder-press"]),
                slot(
                    "extend", "Triceps extension",
                    [
                        "cable-triceps-pushdown", "overhead-cable-triceps-extension",
                        "dumbbell-overhead-triceps-extension",
                    ]),
            ]
        case .pull:
            [
                slot(
                    "row", "Horizontal pull",
                    ["seated-cable-row", "seated-lever-row", "chest-supported-dumbbell-row"]),
                slot("pulldown", "Vertical pull", ["lat-pulldown", "assisted-pull-up", "pull-up"]),
                slot(
                    "curl", "Biceps curl",
                    ["dumbbell-biceps-curl", "barbell-biceps-curl", "cable-biceps-curl"]),
            ]
        case .legs:
            [
                slot(
                    "squat", "Squat pattern",
                    [
                        "goblet-squat", "barbell-back-squat", "barbell-front-squat",
                        "bodyweight-squat",
                    ]),
                slot(
                    "hinge", "Hip hinge",
                    [
                        "dumbbell-romanian-deadlift", "barbell-romanian-deadlift",
                        "kettlebell-deadlift",
                    ]),
                slot("calf", "Calf raise", ["standing-calf-raise", "seated-calf-raise"]),
            ]
        }
    }

    static func preview(
        focus: StrengthFocus, replacements: [String: String],
        exercise: (String) -> CatalogExercise?
    ) throws -> StrengthTemplatePreview {
        let slots = slots(focus)
        guard Set(replacements.keys).isSubset(of: Set(slots.map(\.id))) else {
            throw StrengthTemplateError.unsupportedSwap
        }
        let options = try slots.map { slot in
            guard let first = slot.catalogIDs.first, exercise(first) != nil else {
                throw StrengthTemplateError.incompleteCatalog
            }
            let choices = slot.catalogIDs.compactMap(exercise)
            let selected = replacements[slot.id] ?? first
            guard let entry = choices.first(where: { $0.id == selected }) else {
                throw StrengthTemplateError.unsupportedSwap
            }
            return StrengthTemplateOption(slot: slot, choices: choices, selected: entry)
        }
        let reference = try WorkoutTargetReference(
            id: "strength-" + focus.rawValue, version: revision)
        let targets = try options.map { option in
            try WorkoutExerciseTarget(
                id: option.slot.id, catalogID: option.selected.id, setCount: option.slot.setCount,
                reps: WorkoutRepRange(
                    lower: option.slot.repRange.lowerBound,
                    upper: option.slot.repRange.upperBound))
        }
        let intended = try WorkoutSessionTarget(
            id: reference.id, origin: .template, sourceReference: reference, exercises: targets)
        return StrengthTemplatePreview(intended: intended, options: options)
    }

    private static func slot(_ id: String, _ movement: String, _ choices: [String])
        -> StrengthTemplateSlot
    {
        StrengthTemplateSlot(
            id: id, movement: movement, catalogIDs: choices, setCount: 2, repRange: 8...12)
    }
}
