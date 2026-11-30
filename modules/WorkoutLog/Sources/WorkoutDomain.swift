import Foundation

public struct WorkoutError: Error, Sendable {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

public enum CommandKind: String, Codable, Sendable {
    case saveManual = "save-manual"
    case receive, review, correct
}

public enum WorkoutPhase: String, Codable, Sendable { case review, saved }
public enum WorkoutAction: String, Codable, Sendable { case create, receive, review, correct }
public enum WorkoutActivity: String, Codable, Sendable {
    case strength, hybrid, walk, run, soccer, other
    case stairStepper = "stair-stepper"
}
public enum WorkoutFeeling: String, Codable, Sendable { case easy, steady, hard }

private let maximumExactInteger = 9_007_199_254_740_991

private struct JSONKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}

private typealias JSONObject = KeyedDecodingContainer<JSONKey>

private func strictObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> JSONObject
{
    let object: JSONObject
    do { object = try decoder.container(keyedBy: JSONKey.self) } catch {
        throw WorkoutError("invalid-input", "Expected a JSON object.")
    }
    let keys = Set(object.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError("invalid-input", "The object has missing or unsupported fields.")
    }
    return object
}

private func required<T: Decodable>(_ type: T.Type, _ name: String, in object: JSONObject) throws
    -> T
{
    do { return try object.decode(type, forKey: JSONKey(name)) } catch let error as WorkoutError {
        throw error
    } catch {
        throw WorkoutError("invalid-input", "The field \(name) has an invalid type or value.")
    }
}

private func nullable<T: Decodable>(_ type: T.Type, _ name: String, in object: JSONObject) throws
    -> T?
{
    do { return try object.decodeIfPresent(type, forKey: JSONKey(name)) } catch let error
        as WorkoutError
    { throw error } catch {
        throw WorkoutError("invalid-input", "The field \(name) has an invalid type or value.")
    }
}

private func encodeNullable<T: Encodable>(
    _ value: T?, _ name: String,
    into object: inout KeyedEncodingContainer<JSONKey>
) throws {
    if let value {
        try object.encode(value, forKey: JSONKey(name))
    } else {
        try object.encodeNil(forKey: JSONKey(name))
    }
}

private func validateID(_ value: String, _ label: String) throws {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw WorkoutError("invalid-input", "\(label) must not be blank.")
    }
}

private func validatePositive(_ value: Int?, _ label: String) throws {
    if let value, value <= 0 || value > maximumExactInteger {
        throw WorkoutError("invalid-input", "\(label) must be unknown or a positive whole number.")
    }
}

/// Exact canonical UTC identity, including fractional precision.
private struct WorkoutInstant: Equatable, Sendable {
    let normalized: String

    init(_ raw: String) throws {
        let pattern =
            #"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?(Z|[+-][0-9]{2}:[0-9]{2})$"#
        let regex = try NSRegularExpression(pattern: pattern)
        let text = raw as NSString
        guard
            let match = regex.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)),
            match.range.length == text.length
        else {
            throw WorkoutError(
                "invalid-input", "Start time must be an ISO timestamp with an explicit offset.")
        }
        func part(_ index: Int) -> String {
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : text.substring(with: range)
        }
        let year = Int(part(1))!, month = Int(part(2))!, day = Int(part(3))!
        let hour = Int(part(4))!, minute = Int(part(5))!, second = Int(part(6)) ?? 0
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        let offset = part(8)
        let offsetHour = offset == "Z" ? 0 : Int(offset.dropFirst().prefix(2))!
        let offsetMinute = offset == "Z" ? 0 : Int(offset.suffix(2))!
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1,
            day <= days[month - 1], hour < 24, minute < 60, second < 60,
            offsetHour < 24, offsetMinute < 60
        else {
            throw WorkoutError(
                "invalid-input", "Start time contains an invalid calendar date or offset.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.era = 1
        components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second
        guard let wall = calendar.date(from: components) else {
            throw WorkoutError("invalid-input", "Start time is outside the supported calendar.")
        }
        let offsetSign = offset.hasPrefix("-") ? -1 : 1
        let offsetSeconds = offsetSign * (offsetHour * 3600 + offsetMinute * 60)
        let whole = wall.addingTimeInterval(-Double(offsetSeconds))
        let utc = calendar.dateComponents(
            [.era, .year, .month, .day, .hour, .minute, .second], from: whole)
        guard utc.era == 1, let utcYear = utc.year, (1...9999).contains(utcYear) else {
            throw WorkoutError(
                "invalid-input", "Normalized start time is outside years 0001 through 9999.")
        }
        let trimmedFraction = part(7).replacingOccurrences(
            of: #"0+$"#, with: "", options: .regularExpression)
        let fraction = trimmedFraction.padding(
            toLength: max(3, trimmedFraction.count), withPad: "0", startingAt: 0)
        normalized = String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%@Z", utcYear, utc.month!, utc.day!,
            utc.hour!, utc.minute!, utc.second!, fraction)
    }
}

public struct WorkoutExercise: Codable, Equatable, Sendable {
    public let name: String
    public let loadKg: Double?
    public let reps: Int?
    /// An explicit picker choice. Never inferred from the entered or historical name.
    public let catalogID: String?
    /// Optional stable row identity, supplied explicitly and never derived from the name.
    public let exerciseID: String?
    /// Ordered owner-reported set rows. Nil is unknown; an empty array contains no set records.
    /// Neither representation establishes total performed set count or logging completeness.
    public let sets: [WorkoutSet]?

    public init(
        name: String, loadKg: Double?, reps: Int?, catalogID: String? = nil,
        exerciseID: String? = nil, sets: [WorkoutSet]? = nil
    ) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WorkoutError("invalid-input", "Exercise names must not be blank.")
        }
        if let loadKg, !loadKg.isFinite || loadKg < 0 {
            throw WorkoutError(
                "invalid-input", "Load must be unknown or a finite nonnegative number in kilograms."
            )
        }
        try validatePositive(reps, "Repetitions")
        if let catalogID {
            // This is an opaque local identifier, not a localized name, URL or catalog-membership assertion.
            let full = catalogID.startIndex..<catalogID.endIndex
            guard (1...96).contains(catalogID.utf8.count),
                catalogID.range(
                    of: #"^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$"#, options: .regularExpression) == full
            else {
                throw WorkoutError(
                    "invalid-input",
                    "Catalog ID must be a lowercase local slug of at most 96 ASCII characters.")
            }
        }
        if let exerciseID { try validateWorkoutDetailID(exerciseID) }
        if let sets {
            guard exerciseID != nil, sets.count <= 200 else {
                throw WorkoutError(
                    "invalid-set-details",
                    "Set records need an explicit exercise ID and at most 200 rows per exercise.")
            }
            try validateWorkoutDetailIDs(sets.map(\.id))
        }
        self.name = trimmed; self.loadKg = loadKg; self.reps = reps; self.catalogID = catalogID
        self.exerciseID = exerciseID; self.sets = sets
    }

    public init(from decoder: Decoder) throws {
        let object = try strictObject(
            decoder, required: ["name"],
            optional: ["loadKg", "reps", "catalogId", "exerciseId", "sets"])
        try self.init(
            name: required(String.self, "name", in: object),
            loadKg: nullable(Double.self, "loadKg", in: object),
            reps: nullable(Int.self, "reps", in: object),
            catalogID: nullable(String.self, "catalogId", in: object),
            exerciseID: nullable(String.self, "exerciseId", in: object),
            sets: nullable([WorkoutSet].self, "sets", in: object))
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(name, forKey: JSONKey("name"))
        try encodeNullable(loadKg, "loadKg", into: &object)
        try encodeNullable(reps, "reps", into: &object)
        // Nil must remain absent: emitting catalogId:null would change legacy command hashes.
        if let catalogID { try object.encode(catalogID, forKey: JSONKey("catalogId")) }
        // Absent additive fields must not change historical command fingerprints.
        if let exerciseID { try object.encode(exerciseID, forKey: JSONKey("exerciseId")) }
        if let sets { try object.encode(sets, forKey: JSONKey("sets")) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.loadKg == rhs.loadKg && lhs.reps == rhs.reps
            && lhs.catalogID == rhs.catalogID
            && lhs.exerciseID.map { Data($0.utf8) } == rhs.exerciseID.map { Data($0.utf8) }
            && lhs.sets == rhs.sets
    }
}

public struct WatchObservation: Codable, Equatable, Sendable {
    public let source: String
    public let externalId: String
    public let activity: WorkoutActivity
    /// The first validated raw representation, never replaced by review/correction.
    public let startedAt: String
    public let durationMinutes: Int?
    private let instant: WorkoutInstant

    public init(
        source: String = "apple-watch", externalId: String, activity: WorkoutActivity,
        startedAt: String, durationMinutes: Int? = nil
    ) throws {
        guard source == "apple-watch" else {
            throw WorkoutError("invalid-input", "Unsupported observation source.")
        }
        try validateID(externalId, "External ID")
        try validatePositive(durationMinutes, "Duration")
        instant = try WorkoutInstant(startedAt)
        self.source = source; self.externalId = externalId; self.activity = activity
        self.startedAt = startedAt; self.durationMinutes = durationMinutes
    }

    public func matches(_ other: WatchObservation) -> Bool {
        source == other.source && externalId == other.externalId && activity == other.activity
            && instant == other.instant && durationMinutes == other.durationMinutes
    }

    public init(from decoder: Decoder) throws {
        let object = try strictObject(
            decoder, required: ["source", "externalId", "activity", "startedAt"],
            optional: ["durationMinutes"])
        try self.init(
            source: required(String.self, "source", in: object),
            externalId: required(String.self, "externalId", in: object),
            activity: required(WorkoutActivity.self, "activity", in: object),
            startedAt: required(String.self, "startedAt", in: object),
            durationMinutes: nullable(Int.self, "durationMinutes", in: object))
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(source, forKey: JSONKey("source"))
        try object.encode(externalId, forKey: JSONKey("externalId"))
        try object.encode(activity, forKey: JSONKey("activity"))
        try object.encode(startedAt, forKey: JSONKey("startedAt"))
        try encodeNullable(durationMinutes, "durationMinutes", into: &object)
    }
}

private struct WorkoutDetails: Codable, Sendable {
    let exercises: [WorkoutExercise]
    let feeling: WorkoutFeeling?

    init(exercises: [WorkoutExercise], feeling: WorkoutFeeling?) throws {
        try validateWorkoutDetailIDs(exercises.compactMap(\.exerciseID))
        self.exercises = exercises; self.feeling = feeling
    }

    init(from decoder: Decoder) throws {
        let object = try strictObject(decoder, required: ["exercises"], optional: ["feeling"])
        try self.init(
            exercises: required([WorkoutExercise].self, "exercises", in: object),
            feeling: nullable(WorkoutFeeling.self, "feeling", in: object))
    }

    func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(exercises, forKey: JSONKey("exercises"))
        try encodeNullable(feeling, "feeling", into: &object)
    }
}

private struct ManualWorkout: Codable, Sendable {
    let activity: WorkoutActivity
    let startedAt: String
    let durationMinutes: Int?
    let details: WorkoutDetails

    init(
        activity: WorkoutActivity, startedAt: String, durationMinutes: Int?, details: WorkoutDetails
    ) throws {
        try validatePositive(durationMinutes, "Duration")
        self.activity = activity
        self.startedAt = try WorkoutInstant(startedAt).normalized
        self.durationMinutes = durationMinutes
        self.details = details
    }

    init(from decoder: Decoder) throws {
        let object = try strictObject(
            decoder, required: ["activity", "startedAt", "exercises"],
            optional: ["durationMinutes", "feeling"])
        try self.init(
            activity: required(WorkoutActivity.self, "activity", in: object),
            startedAt: required(String.self, "startedAt", in: object),
            durationMinutes: nullable(Int.self, "durationMinutes", in: object),
            details: WorkoutDetails(
                exercises: required([WorkoutExercise].self, "exercises", in: object),
                feeling: nullable(WorkoutFeeling.self, "feeling", in: object)))
    }

    func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(activity, forKey: JSONKey("activity"))
        try object.encode(startedAt, forKey: JSONKey("startedAt"))
        try encodeNullable(durationMinutes, "durationMinutes", into: &object)
        try object.encode(details.exercises, forKey: JSONKey("exercises"))
        try encodeNullable(details.feeling, "feeling", into: &object)
    }
}

public struct WorkoutRevision: Codable, Equatable, Sendable {
    public let version: Int
    public let phase: WorkoutPhase
    public let action: WorkoutAction
    public let activity: WorkoutActivity
    public let startedAt: String
    public let durationMinutes: Int?
    public let exercises: [WorkoutExercise]
    public let feeling: WorkoutFeeling?
    private let instant: WorkoutInstant

    public init(
        version: Int, phase: WorkoutPhase, action: WorkoutAction, activity: WorkoutActivity,
        startedAt: String, durationMinutes: Int?, exercises: [WorkoutExercise],
        feeling: WorkoutFeeling?
    ) throws {
        guard version > 0, version <= maximumExactInteger else {
            throw WorkoutError(
                "invalid-input", "Revision version must be a positive exact integer.")
        }
        switch action {
        case .create:
            guard version == 1, phase == .saved else {
                throw WorkoutError("invalid-state", "Invalid creation revision.")
            }
        case .receive:
            guard version == 1, phase == .review, exercises.isEmpty, feeling == nil else {
                throw WorkoutError(
                    "invalid-state",
                    "A received workout must await review without invented details.")
            }
        case .review:
            guard version == 2, phase == .saved else {
                throw WorkoutError("invalid-state", "Invalid review revision.")
            }
        case .correct:
            guard version > 1, phase == .saved else {
                throw WorkoutError("invalid-state", "Invalid correction revision.")
            }
        }
        try validatePositive(durationMinutes, "Duration")
        try validateWorkoutDetailIDs(exercises.compactMap(\.exerciseID))
        instant = try WorkoutInstant(startedAt)
        self.version = version; self.phase = phase; self.action = action; self.activity = activity
        self.startedAt = instant.normalized; self.durationMinutes = durationMinutes
        self.exercises = exercises; self.feeling = feeling
    }

    public init(from decoder: Decoder) throws {
        let object = try strictObject(
            decoder,
            required: ["version", "phase", "action", "activity", "startedAt", "exercises"],
            optional: ["durationMinutes", "feeling"])
        try self.init(
            version: required(Int.self, "version", in: object),
            phase: required(WorkoutPhase.self, "phase", in: object),
            action: required(WorkoutAction.self, "action", in: object),
            activity: required(WorkoutActivity.self, "activity", in: object),
            startedAt: required(String.self, "startedAt", in: object),
            durationMinutes: nullable(Int.self, "durationMinutes", in: object),
            exercises: required([WorkoutExercise].self, "exercises", in: object),
            feeling: nullable(WorkoutFeeling.self, "feeling", in: object))
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(version, forKey: JSONKey("version"))
        try object.encode(phase, forKey: JSONKey("phase"))
        try object.encode(action, forKey: JSONKey("action"))
        try object.encode(activity, forKey: JSONKey("activity"))
        try object.encode(startedAt, forKey: JSONKey("startedAt"))
        try encodeNullable(durationMinutes, "durationMinutes", into: &object)
        try object.encode(exercises, forKey: JSONKey("exercises"))
        try encodeNullable(feeling, "feeling", into: &object)
    }
}

private enum CommandPayload: Sendable {
    case manual(ManualWorkout)
    case details(WorkoutDetails)
}

public struct WorkoutCommand: Codable, Sendable {
    public let kind: CommandKind
    public let commandId: String
    public let sessionId: String
    public let observation: WatchObservation?
    public let expectedRevision: Int?
    private let payload: CommandPayload?

    private init(
        kind: CommandKind, commandId: String, sessionId: String,
        observation: WatchObservation? = nil, expectedRevision: Int? = nil,
        payload: CommandPayload? = nil
    ) throws {
        try validateID(commandId, "Command ID"); try validateID(sessionId, "Session ID")
        if let expectedRevision, expectedRevision < 0 || expectedRevision > maximumExactInteger {
            throw WorkoutError(
                "invalid-input", "Expected revision must be a nonnegative exact integer.")
        }
        switch kind {
        case .saveManual:
            guard observation == nil, expectedRevision == nil, case .manual = payload else {
                throw WorkoutError("invalid-input", "A manual save requires its full payload only.")
            }
        case .receive:
            guard observation != nil, expectedRevision == nil, payload == nil else {
                throw WorkoutError("invalid-input", "A receipt requires its observation only.")
            }
        case .review:
            guard observation == nil, expectedRevision != nil, case .details = payload else {
                throw WorkoutError(
                    "invalid-input", "A review requires a version and Watch details only.")
            }
        case .correct:
            guard observation == nil, expectedRevision != nil, payload != nil else {
                throw WorkoutError(
                    "invalid-input", "A correction requires a version and a payload.")
            }
        }
        self.kind = kind; self.commandId = commandId; self.sessionId = sessionId
        self.observation = observation; self.expectedRevision = expectedRevision;
        self.payload = payload
    }

    public static func saveManual(
        commandId: String, sessionId: String, activity: WorkoutActivity,
        startedAt: String, durationMinutes: Int? = nil,
        exercises: [WorkoutExercise] = [], feeling: WorkoutFeeling? = nil
    ) throws -> WorkoutCommand {
        try WorkoutCommand(
            kind: .saveManual, commandId: commandId, sessionId: sessionId,
            payload: .manual(
                ManualWorkout(
                    activity: activity, startedAt: startedAt, durationMinutes: durationMinutes,
                    details: WorkoutDetails(exercises: exercises, feeling: feeling))))
    }

    public static func receive(
        commandId: String, sessionId: String,
        observation: WatchObservation
    ) throws -> WorkoutCommand {
        try WorkoutCommand(
            kind: .receive, commandId: commandId, sessionId: sessionId, observation: observation)
    }

    public static func review(
        commandId: String, sessionId: String, expectedRevision: Int,
        exercises: [WorkoutExercise], feeling: WorkoutFeeling? = nil
    ) throws -> WorkoutCommand {
        try WorkoutCommand(
            kind: .review, commandId: commandId, sessionId: sessionId,
            expectedRevision: expectedRevision,
            payload: .details(WorkoutDetails(exercises: exercises, feeling: feeling)))
    }

    public static func correctManual(
        commandId: String, sessionId: String, expectedRevision: Int,
        activity: WorkoutActivity, startedAt: String, durationMinutes: Int? = nil,
        exercises: [WorkoutExercise], feeling: WorkoutFeeling? = nil
    ) throws -> WorkoutCommand {
        try WorkoutCommand(
            kind: .correct, commandId: commandId, sessionId: sessionId,
            expectedRevision: expectedRevision,
            payload: .manual(
                ManualWorkout(
                    activity: activity, startedAt: startedAt, durationMinutes: durationMinutes,
                    details: WorkoutDetails(exercises: exercises, feeling: feeling))))
    }

    public static func correctWatch(
        commandId: String, sessionId: String, expectedRevision: Int,
        exercises: [WorkoutExercise], feeling: WorkoutFeeling? = nil
    ) throws -> WorkoutCommand {
        try WorkoutCommand(
            kind: .correct, commandId: commandId, sessionId: sessionId,
            expectedRevision: expectedRevision,
            payload: .details(WorkoutDetails(exercises: exercises, feeling: feeling)))
    }

    public init(from decoder: Decoder) throws {
        let preliminary = try decoder.container(keyedBy: JSONKey.self)
        let kind = try required(CommandKind.self, "kind", in: preliminary)
        let object: JSONObject
        switch kind {
        case .saveManual:
            object = try strictObject(
                decoder, required: ["kind", "commandId", "sessionId", "payload"])
        case .receive:
            object = try strictObject(
                decoder, required: ["kind", "commandId", "sessionId", "observation"])
        case .review, .correct:
            object = try strictObject(
                decoder,
                required: ["kind", "commandId", "sessionId", "expectedRevision", "payload"])
        }
        let commandId = try required(String.self, "commandId", in: object)
        let sessionId = try required(String.self, "sessionId", in: object)
        let observation =
            kind == .receive ? try required(WatchObservation.self, "observation", in: object) : nil
        let expectedRevision: Int?
        if kind == .review || kind == .correct {
            expectedRevision = try required(Int.self, "expectedRevision", in: object)
        } else {
            expectedRevision = nil
        }
        let payload: CommandPayload?
        switch kind {
        case .receive: payload = nil
        case .saveManual: payload = .manual(try required(ManualWorkout.self, "payload", in: object))
        case .review: payload = .details(try required(WorkoutDetails.self, "payload", in: object))
        case .correct:
            let payloadDecoder = try object.superDecoder(forKey: JSONKey("payload"))
            let keys = try payloadDecoder.container(keyedBy: JSONKey.self).allKeys.map(
                \.stringValue)
            if Set(keys).isSubset(of: ["exercises", "feeling"]) {
                payload = .details(try WorkoutDetails(from: payloadDecoder))
            } else {
                payload = .manual(try ManualWorkout(from: payloadDecoder))
            }
        }
        try self.init(
            kind: kind, commandId: commandId, sessionId: sessionId,
            observation: observation, expectedRevision: expectedRevision, payload: payload)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: JSONKey.self)
        try object.encode(kind, forKey: JSONKey("kind"))
        try object.encode(commandId, forKey: JSONKey("commandId"))
        try object.encode(sessionId, forKey: JSONKey("sessionId"))
        if let observation { try object.encode(observation, forKey: JSONKey("observation")) }
        if let expectedRevision {
            try object.encode(expectedRevision, forKey: JSONKey("expectedRevision"))
        }
        switch payload {
        case .manual(let value): try object.encode(value, forKey: JSONKey("payload"))
        case .details(let value): try object.encode(value, forKey: JSONKey("payload"))
        case nil: break
        }
    }

    public func nextRevision(from current: WorkoutRevision?, original: WatchObservation?) throws
        -> WorkoutRevision
    {
        if kind == .receive {
            guard let observation else {
                throw WorkoutError("invalid-input", "A receipt needs an observation.")
            }
            if let original, !original.matches(observation) {
                throw WorkoutError(
                    "source-conflict", "This source identity has conflicting observation facts.")
            }
            if let current {
                guard let original else {
                    throw WorkoutError("session-conflict", "This session already exists.")
                }
                try preservesSummary(current, original)
                return current
            }
            return try WorkoutRevision(
                version: 1, phase: .review, action: .receive,
                activity: observation.activity, startedAt: observation.startedAt,
                durationMinutes: observation.durationMinutes, exercises: [], feeling: nil)
        }
        if kind == .saveManual {
            guard current == nil, original == nil else {
                throw WorkoutError("session-conflict", "This session already exists.")
            }
            guard case .manual(let value) = payload else {
                throw WorkoutError("invalid-input", "A manual save requires a full payload.")
            }
            return try makeRevision(value, version: 1, action: .create)
        }
        guard let current else { throw WorkoutError("not-found", "The session was not found.") }
        guard expectedRevision == current.version else {
            throw WorkoutError("stale-revision", "Review the current revision before saving.")
        }
        guard current.version < maximumExactInteger else {
            throw WorkoutError("invalid-state", "The revision history cannot be extended safely.")
        }
        if kind == .review {
            guard current.phase == .review, let original else {
                throw WorkoutError(
                    "invalid-phase",
                    "Only a received Watch workout awaiting review can be reviewed.")
            }
            try preservesSummary(current, original)
            guard case .details(let details) = payload else {
                throw WorkoutError("invalid-input", "Watch review accepts exercise details only.")
            }
            return try makeWatchRevision(
                original, details, version: current.version + 1, action: .review)
        }
        guard current.phase == .saved else {
            throw WorkoutError("invalid-phase", "Save a session before correcting it.")
        }
        if let original {
            try preservesSummary(current, original)
            guard case .details(let details) = payload else {
                throw WorkoutError(
                    "invalid-input", "Watch corrections cannot replace the received summary.")
            }
            return try makeWatchRevision(
                original, details, version: current.version + 1, action: .correct)
        }
        guard case .manual(let value) = payload else {
            throw WorkoutError("invalid-input", "A manual correction requires the full payload.")
        }
        return try makeRevision(value, version: current.version + 1, action: .correct)
    }
}

private func preservesSummary(_ revision: WorkoutRevision, _ original: WatchObservation) throws {
    guard revision.activity == original.activity,
        revision.durationMinutes == original.durationMinutes,
        revision.startedAt == (try WorkoutInstant(original.startedAt)).normalized
    else {
        throw WorkoutError(
            "invalid-state", "The revision does not preserve its original Watch summary.")
    }
}

private func makeRevision(_ value: ManualWorkout, version: Int, action: WorkoutAction) throws
    -> WorkoutRevision
{
    try WorkoutRevision(
        version: version, phase: .saved, action: action, activity: value.activity,
        startedAt: value.startedAt, durationMinutes: value.durationMinutes,
        exercises: value.details.exercises, feeling: value.details.feeling)
}

private func makeWatchRevision(
    _ observation: WatchObservation, _ details: WorkoutDetails,
    version: Int, action: WorkoutAction
) throws -> WorkoutRevision {
    try WorkoutRevision(
        version: version, phase: .saved, action: action, activity: observation.activity,
        startedAt: observation.startedAt, durationMinutes: observation.durationMinutes,
        exercises: details.exercises, feeling: details.feeling)
}
