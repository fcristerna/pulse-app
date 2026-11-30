import Foundation

public enum WorkoutTargetOrigin: String, Codable, Sendable { case owner, template }

/// A pinned template reference. Updating a template cannot silently rewrite an accepted target.
public struct WorkoutTargetReference: Codable, Equatable, Sendable {
    public let id: String
    public let version: Int
    public init(id: String, version: Int) throws {
        try validateWorkoutDetailID(id); try validateWorkoutDetailCount(version)
        self.id = id; self.version = version
    }
    public init(from decoder: Decoder) throws {
        let c = try setObject(decoder, required: ["id", "version"])
        try self.init(
            id: c.decode(String.self, forKey: SetKey("id")),
            version: c.decode(Int.self, forKey: SetKey("version")))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        Data(lhs.id.utf8) == Data(rhs.id.utf8) && lhs.version == rhs.version
    }
}

/// Intended values only. This type supplies no conversion into owner-reported WorkoutSet evidence.
public struct WorkoutExerciseTarget: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let catalogID: String
    public let setCount: Int?
    public let reps: WorkoutRepRange?
    public let loadKg: Double?
    public init(
        id: String, catalogID: String, setCount: Int? = nil, reps: WorkoutRepRange? = nil,
        loadKg: Double? = nil
    ) throws {
        try validateWorkoutDetailID(id); try validateWorkoutTargetCatalogID(catalogID)
        try validateWorkoutDetailCount(setCount); try validateWorkoutDetailLoad(loadKg)
        self.id = id; self.catalogID = catalogID; self.setCount = setCount; self.reps = reps;
        self.loadKg = loadKg
    }
    private enum CodingKeys: String, CodingKey {
        case id, catalogID = "catalogId", setCount, reps, loadKg
    }
    public init(from decoder: Decoder) throws {
        let c = try setObject(
            decoder, required: ["id", "catalogId"], optional: ["setCount", "reps", "loadKg"])
        try self.init(
            id: c.decode(String.self, forKey: SetKey("id")),
            catalogID: c.decode(String.self, forKey: SetKey("catalogId")),
            setCount: c.decodeIfPresent(Int.self, forKey: SetKey("setCount")),
            reps: c.decodeIfPresent(WorkoutRepRange.self, forKey: SetKey("reps")),
            loadKg: c.decodeIfPresent(Double.self, forKey: SetKey("loadKg")))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        Data(lhs.id.utf8) == Data(rhs.id.utf8) && lhs.catalogID == rhs.catalogID
            && lhs.setCount == rhs.setCount && lhs.reps == rhs.reps && lhs.loadKg == rhs.loadKg
    }
}

/// A distinct versioned intended-session value. It is not a WorkoutCommand or an actual revision.
public struct WorkoutSessionTarget: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let revision: Int
    public let origin: WorkoutTargetOrigin
    public let sourceReference: WorkoutTargetReference?
    public let exercises: [WorkoutExerciseTarget]

    public init(
        id: String, revision: Int = 1, origin: WorkoutTargetOrigin,
        sourceReference: WorkoutTargetReference? = nil, exercises: [WorkoutExerciseTarget]
    ) throws {
        try validateWorkoutDetailID(id); try validateWorkoutDetailCount(revision)
        guard exercises.count <= 200, (origin == .template) == (sourceReference != nil) else {
            throw WorkoutError(
                "invalid-workout-target",
                "A target needs bounded exercise rows and a pinned reference exactly when it comes from a template."
            )
        }
        try validateWorkoutDetailIDs(exercises.map(\.id))
        self.id = id; self.revision = revision; self.origin = origin
        self.sourceReference = sourceReference; self.exercises = exercises
    }
    public init(from decoder: Decoder) throws {
        let c = try setObject(
            decoder, required: ["id", "revision", "origin", "exercises"],
            optional: ["sourceReference"])
        try self.init(
            id: c.decode(String.self, forKey: SetKey("id")),
            revision: c.decode(Int.self, forKey: SetKey("revision")),
            origin: c.decode(WorkoutTargetOrigin.self, forKey: SetKey("origin")),
            sourceReference: c.decodeIfPresent(
                WorkoutTargetReference.self, forKey: SetKey("sourceReference")),
            exercises: c.decode([WorkoutExerciseTarget].self, forKey: SetKey("exercises")))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        Data(lhs.id.utf8) == Data(rhs.id.utf8) && lhs.revision == rhs.revision
            && lhs.origin == rhs.origin && lhs.sourceReference == rhs.sourceReference
            && lhs.exercises == rhs.exercises
    }
}
