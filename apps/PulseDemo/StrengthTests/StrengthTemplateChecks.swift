import Foundation

@main
struct StrengthTemplateChecks {
    static func main() throws {
        let catalog = try ExerciseCatalogIndex(
            data: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        for focus in StrengthFocus.allCases {
            let result = try StrengthTemplates.preview(
                focus: focus, replacements: [:], exercise: catalog.exercise(id:))
            guard result.options.count == 3, result.intended.origin == .template,
                result.intended.sourceReference?.version == 1,
                result.intended.exercises.allSatisfy({
                    $0.setCount == 2 && $0.reps?.lower == 8 && $0.reps?.upper == 12
                        && $0.loadKg == nil
                }),
                Set(result.exerciseList.map(\.id)).count == 3
            else { throw WorkoutError("test-template", "Invalid template structure.") }
            for option in result.options {
                guard option.choices.count == option.slot.catalogIDs.count else {
                    throw WorkoutError(
                        "test-template-catalog", "An expected catalog exercise is missing.")
                }
                for alternative in option.choices {
                    let swap = try StrengthTemplates.preview(
                        focus: focus, replacements: [option.slot.id: alternative.id],
                        exercise: catalog.exercise(id:))
                    guard
                        swap.intended.exercises.first(where: { $0.id == option.slot.id })?.catalogID
                            == alternative.id,
                        swap.exerciseList.contains(alternative)
                    else { throw WorkoutError("test-template-swap", "Swap identity changed.") }
                }
            }
            for exercise in result.exerciseList {
                let draft = try ExerciseDraft(name: exercise.name, catalogID: exercise.id).parsed()
                guard draft?.catalogID == exercise.id, draft?.sets == nil, draft?.reps == nil,
                    draft?.loadKg == nil
                else {
                    throw WorkoutError(
                        "test-template-materialized", "Intended values became observed evidence.")
                }
            }
        }
        do {
            _ = try StrengthTemplates.preview(
                focus: .push, replacements: ["press": "lat-pulldown"],
                exercise: catalog.exercise(id:))
            throw WorkoutError("test-template-unsafe-swap", "An unrelated movement was accepted.")
        } catch StrengthTemplateError.unsupportedSwap {}
        do {
            _ = try StrengthTemplates.preview(
                focus: .legs, replacements: [:], exercise: { _ in nil })
            throw WorkoutError(
                "test-template-missing-catalog", "A missing catalog produced a draft.")
        } catch StrengthTemplateError.incompleteCatalog {}
        print(
            "PASS: catalog-backed PPL templates, scoped swaps, stable targets and no recorded sets on transfer"
        )
    }
}
