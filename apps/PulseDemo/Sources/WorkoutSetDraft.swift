import Foundation

enum WorkoutSetRepMode: String, Codable, CaseIterable, Sendable {
    case unknown, exact, range
    var title: String {
        switch self {
        case .unknown: "Not recorded";
        case .exact: "Exact reps";
        case .range: "Reported range"
        }
    }
}

/// Editable text remains in the form on validation failure. An inactive rep mode is never saved as evidence.
struct WorkoutSetDraft: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var repMode: WorkoutSetRepMode
    var reps: String
    var rangeLower: String
    var rangeUpper: String
    var loadKg: String

    init(
        id: String = "set-" + UUID().uuidString.lowercased(), repMode: WorkoutSetRepMode = .unknown,
        reps: String = "", rangeLower: String = "", rangeUpper: String = "", loadKg: String = ""
    ) {
        self.id = id; self.repMode = repMode; self.reps = reps
        self.rangeLower = rangeLower; self.rangeUpper = rangeUpper; self.loadKg = loadKg
    }
    init(saved: WorkoutSet) {
        id = saved.id
        repMode = saved.reps != nil ? .exact : saved.reportedRepRange != nil ? .range : .unknown
        reps = saved.reps.map(String.init) ?? ""
        rangeLower = saved.reportedRepRange.map { String($0.lower) } ?? ""
        rangeUpper = saved.reportedRepRange.map { String($0.upper) } ?? ""
        loadKg = saved.loadKg.map { String($0) } ?? ""
    }
    func parsed() throws -> WorkoutSet {
        let exact: Int?, range: WorkoutRepRange?
        switch repMode {
        case .unknown: exact = nil; range = nil
        case .exact:
            exact = try WorkoutDraftValues.count(reps, label: "Set reps")
            range = nil
        case .range:
            guard
                let lower = try WorkoutDraftValues.count(rangeLower, label: "Lower reported reps"),
                let upper = try WorkoutDraftValues.count(rangeUpper, label: "Upper reported reps")
            else {
                throw WorkoutError(
                    "invalid-set-details",
                    "Enter both ends of the reported rep range, or choose Not recorded.")
            }
            exact = nil; range = try WorkoutRepRange(lower: lower, upper: upper)
        }
        return try WorkoutSet(
            id: id, reps: exact, loadKg: WorkoutDraftValues.load(loadKg), reportedRepRange: range)
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        Data(lhs.id.utf8) == Data(rhs.id.utf8) && lhs.repMode == rhs.repMode && lhs.reps == rhs.reps
            && lhs.rangeLower == rhs.rangeLower && lhs.rangeUpper == rhs.rangeUpper
            && lhs.loadKg == rhs.loadKg
    }
}

struct ExerciseDraft: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let catalogID: String?
    var name: String
    var loadKg: String
    var reps: String
    var exerciseID: String?
    var sets: [WorkoutSetDraft]?

    init(
        id: UUID = UUID(), name: String = "", loadKg: String = "", reps: String = "",
        catalogID: String? = nil,
        exerciseID: String? = nil, sets: [WorkoutSetDraft]? = nil
    ) {
        self.id = id; self.name = name; self.loadKg = loadKg; self.reps = reps;
        self.catalogID = catalogID
        self.exerciseID = exerciseID; self.sets = sets
    }
    init(saved: WorkoutExercise) {
        self.init(
            name: saved.name, loadKg: saved.loadKg.map { String($0) } ?? "",
            reps: saved.reps.map(String.init) ?? "",
            catalogID: saved.catalogID, exerciseID: saved.exerciseID,
            sets: saved.sets?.map(WorkoutSetDraft.init(saved:)))
    }
    var needsName: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!loadKg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !reps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(sets ?? []).isEmpty)
    }
    mutating func addSet() {
        guard (sets?.count ?? 0) < 200 else { return }
        if exerciseID == nil { exerciseID = "exercise-" + UUID().uuidString.lowercased() }
        if sets == nil { sets = [] }
        sets!.append(WorkoutSetDraft())
    }
    mutating func moveSet(at index: Int, by delta: Int) {
        guard sets != nil, sets!.indices.contains(index), sets!.indices.contains(index + delta)
        else { return }
        sets!.swapAt(index, index + delta)
    }
    mutating func removeSet(at index: Int) {
        guard sets != nil, sets!.indices.contains(index) else { return }
        sets!.remove(at: index)
    }
    func parsed() throws -> WorkoutExercise? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !needsName { return nil }
        guard !trimmed.isEmpty else {
            throw WorkoutError(
                "invalid-input", "Name the exercise with recorded details, or remove that exercise."
            )
        }
        return try WorkoutExercise(
            name: trimmed, loadKg: WorkoutDraftValues.load(loadKg),
            reps: WorkoutDraftValues.count(reps, label: "Exercise-level reps"),
            catalogID: catalogID,
            exerciseID: exerciseID, sets: sets?.map { try $0.parsed() })
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.catalogID == rhs.catalogID && lhs.name == rhs.name
            && lhs.loadKg == rhs.loadKg && lhs.reps == rhs.reps
            && lhs.exerciseID.map { Data($0.utf8) } == rhs.exerciseID.map { Data($0.utf8) }
            && lhs.sets == rhs.sets
    }
}

enum WorkoutDraftValues {
    static func count(_ raw: String, label: String) throws -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        guard let value = Int(text), value > 0, value <= 9_007_199_254_740_991 else {
            throw WorkoutError(
                "invalid-input", "\(label) must be blank or a positive whole number.")
        }
        return value
    }
    static func load(_ raw: String) throws -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        guard let value = Double(text), value.isFinite, value >= 0 else {
            throw WorkoutError(
                "invalid-input", "Load must be blank or a finite nonnegative number in kilograms.")
        }
        return value
    }
}
