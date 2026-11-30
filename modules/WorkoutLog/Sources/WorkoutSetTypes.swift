import Foundation

func validateWorkoutDetailID(_ value: String) throws {
    guard !value.isEmpty, value.utf8.count <= 256,
        value == value.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw WorkoutError(
            "invalid-set-details",
            "Use an explicit, bounded stable ID without whitespace edges or control characters.")
    }
}
func validateWorkoutDetailIDs(_ values: [String]) throws {
    var keys = Set<Data>()
    for value in values {
        try validateWorkoutDetailID(value)
        guard keys.insert(Data(value.utf8)).inserted else {
            throw WorkoutError(
                "duplicate-detail-id",
                "Exercise and set IDs must be unique within their parent record.")
        }
    }
}
func validateWorkoutDetailCount(_ value: Int?) throws {
    if let value, value < 1 || value > 9_007_199_254_740_991 {
        throw WorkoutError(
            "invalid-set-details",
            "A recorded or intended count must be a positive exact integer or unknown.")
    }
}
func validateWorkoutDetailLoad(_ value: Double?) throws {
    if let value, !value.isFinite || value < 0 {
        throw WorkoutError(
            "invalid-set-details", "Load must be unknown or a finite nonnegative kilogram value.")
    }
}
func validateWorkoutTargetCatalogID(_ value: String) throws {
    guard (1...96).contains(value.utf8.count),
        value.range(of: #"^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$"#, options: .regularExpression) == value
            .startIndex..<value.endIndex
    else {
        throw WorkoutError(
            "invalid-workout-target", "A target needs an explicit local exercise catalog slug.")
    }
}

struct SetKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
func setObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = []) throws
    -> KeyedDecodingContainer<SetKey>
{
    let object = try decoder.container(keyedBy: SetKey.self)
    let keys = Set(object.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError(
            "invalid-set-details", "Set or target details have missing or unsupported fields.")
    }
    return object
}

/// Inclusive positive counts. Interpretation comes from the enclosing actual-report or target type.
public struct WorkoutRepRange: Codable, Equatable, Sendable {
    public let lower: Int
    public let upper: Int
    public init(lower: Int, upper: Int) throws {
        try validateWorkoutDetailCount(lower); try validateWorkoutDetailCount(upper)
        guard lower <= upper else {
            throw WorkoutError("invalid-set-details", "A repetition range cannot be reversed.")
        }
        self.lower = lower; self.upper = upper
    }
    public init(from decoder: Decoder) throws {
        let c = try setObject(decoder, required: ["lower", "upper"])
        try self.init(
            lower: c.decode(Int.self, forKey: SetKey("lower")),
            upper: c.decode(Int.self, forKey: SetKey("upper")))
    }
}

/// An owner-reported set row. Unknown values stay nil, and a reported range is never an exact count.
/// The array position records order; ID remains stable across explicit edits and reordering.
public struct WorkoutSet: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let reps: Int?
    public let loadKg: Double?
    public let reportedRepRange: WorkoutRepRange?

    public init(
        id: String, reps: Int? = nil, loadKg: Double? = nil,
        reportedRepRange: WorkoutRepRange? = nil
    ) throws {
        try validateWorkoutDetailID(id); try validateWorkoutDetailCount(reps);
        try validateWorkoutDetailLoad(loadKg)
        guard reps == nil || reportedRepRange == nil else {
            throw WorkoutError(
                "invalid-set-details",
                "Report either an exact repetition count or an actual repetition range, not both.")
        }
        self.id = id; self.reps = reps; self.loadKg = loadKg;
        self.reportedRepRange = reportedRepRange
    }
    public init(from decoder: Decoder) throws {
        let c = try setObject(
            decoder, required: ["id"], optional: ["reps", "loadKg", "reportedRepRange"])
        try self.init(
            id: c.decode(String.self, forKey: SetKey("id")),
            reps: c.decodeIfPresent(Int.self, forKey: SetKey("reps")),
            loadKg: c.decodeIfPresent(Double.self, forKey: SetKey("loadKg")),
            reportedRepRange: c.decodeIfPresent(
                WorkoutRepRange.self, forKey: SetKey("reportedRepRange")))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        Data(lhs.id.utf8) == Data(rhs.id.utf8) && lhs.reps == rhs.reps && lhs.loadKg == rhs.loadKg
            && lhs.reportedRepRange == rhs.reportedRepRange
    }
}
