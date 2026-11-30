import Foundation

public struct AssistantError: Error {
    public let code: String; init(_ code: String) { self.code = code }
}
public enum AssistantSource: String, Codable, CaseIterable, Sendable {
    case workouts, energy, weight
}
public enum AssistantClarification: String, Encodable, Sendable {
    case requestBound = "request_bound"
    case ambiguousNumericDate = "ambiguous_numeric_date"
    case multipleSources = "multiple_sources"
    case ambiguousSource = "ambiguous_source"
    case ambiguousLanguage = "ambiguous_language"
    case ambiguousNumber = "ambiguous_number"
    case explicitDateRequired = "explicit_date_required"
    case singleDayRequired = "single_day_required"
    case futureDraft = "future_draft"
    case weightUnitRequired = "weight_unit_required"
    case weightUnitNotSupported = "weight_unit_not_supported"
    case invalidWeightValue = "invalid_weight_value"
    case energyRatingRequired = "energy_rating_required"
    case draftDetailsRequired = "draft_details_required"
    case futureRange = "future_range"
    case explicitDateOrBoundedRangeRequired = "explicit_date_or_bounded_range_required"
}
struct AssistantWireKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
func assistantWire(_ decoder: Decoder, allowed: Set<String>, required: Set<String>) throws {
    let c = try decoder.container(keyedBy: AssistantWireKey.self)
    let keys = Set(c.allKeys.map(\.stringValue))
    guard keys.isSubset(of: allowed), required.isSubset(of: keys) else {
        throw AssistantError("unsupported_wire_fields")
    }
}

enum AssistantCalendar {
    static func zone(_ value: String) throws -> TimeZone {
        guard value.utf8.count <= 96,
            Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"]).contains(value),
            let zone = TimeZone(identifier: value)
        else { throw AssistantError("invalid_timezone") }
        return zone
    }
    static func formatter(_ format: String, zone: TimeZone = TimeZone(secondsFromGMT: 0)!)
        -> DateFormatter
    {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian); f.timeZone = zone; f.isLenient = false;
        f.dateFormat = format
        return f
    }
    static func day(_ value: String) throws -> Date {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
            Int(value.prefix(4))! > 0
        else { throw AssistantError("invalid_date") }
        let f = formatter("yyyy-MM-dd")
        guard let d = f.date(from: value), f.string(from: d) == value else {
            throw AssistantError("invalid_date")
        }
        return d
    }
    static func shifted(_ value: String, _ count: Int) throws -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let d = c.date(byAdding: .day, value: count, to: try day(value)) else {
            throw AssistantError("invalid_date")
        }
        let text = formatter("yyyy-MM-dd").string(from: d)
        _ = try day(text); return text
    }
    static func range(_ start: String, _ end: String, maximum: Int) throws {
        let a = try day(start), b = try day(end)
        guard a <= b, b.timeIntervalSince(a) / 86400 < Double(maximum) else {
            throw AssistantError("range_bound")
        }
    }
    static func monday(_ value: String) throws -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        let weekday = c.component(.weekday, from: try day(value))
        return try shifted(value, -((weekday + 5) % 7))
    }
}

struct AssistantInstant: Comparable {
    let text: String
    let whole: Date
    let key: String
    init(_ text: String) throws {
        guard
            text.range(
                of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,18})?Z$"#,
                options: .regularExpression) != nil,
            Int(text.prefix(4))! > 0
        else { throw AssistantError("invalid_timestamp") }
        let base = String(text.prefix(19)), f = AssistantCalendar.formatter("yyyy-MM-dd'T'HH:mm:ss")
        guard let date = f.date(from: base), f.string(from: date) == base else {
            throw AssistantError("invalid_timestamp")
        }
        let tail = String(text.dropFirst(19).dropLast())
        let fraction = tail.isEmpty ? "" : String(tail.dropFirst())
        self.text = text; self.whole = date;
        self.key = base + "." + fraction + String(repeating: "0", count: 18 - fraction.count)
    }
    func day(in zone: String) throws -> String {
        let z = try AssistantCalendar.zone(zone)
        let result = AssistantCalendar.formatter("yyyy-MM-dd", zone: z).string(from: whole)
        _ = try AssistantCalendar.day(result); return result
    }
    static func < (a: Self, b: Self) -> Bool { a.key < b.key }
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
}

func assistantDecimal(_ raw: String) throws {
    guard raw.utf8.count <= 28,
        raw.range(of: #"^[0-9]{1,18}(\.[0-9]{1,9})?$"#, options: .regularExpression) != nil,
        let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), value > 0
    else {
        throw AssistantError("invalid_exact_quantity")
    }
}
func assistantID(_ raw: String) throws {
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, raw.utf8.count <= 256,
        !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw AssistantError("invalid_source_id") }
}

public struct AssistantQuery: Codable, Sendable {
    public let source: AssistantSource
    public let startDay: String
    public let endDay: String
    public let timeZone: String
    public init(source: AssistantSource, startDay: String, endDay: String, timeZone: String) throws
    {
        try AssistantCalendar.range(startDay, endDay, maximum: 31);
        _ = try AssistantCalendar.zone(timeZone)
        self.source = source; self.startDay = startDay; self.endDay = endDay;
        self.timeZone = timeZone
    }
    public init(from decoder: Decoder) throws {
        try assistantWire(
            decoder, allowed: ["source", "startDay", "endDay", "timeZone"],
            required: ["source", "startDay", "endDay", "timeZone"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            source: c.decode(AssistantSource.self, forKey: .source),
            startDay: c.decode(String.self, forKey: .startDay),
            endDay: c.decode(String.self, forKey: .endDay),
            timeZone: c.decode(String.self, forKey: .timeZone))
    }
}
public struct AssistantDraftProposal: Encodable, Sendable {
    public let source: AssistantSource
    public let day: String
    public let timeZone: String
    public let value: String
    public let unit: String
    public let originalText: String
    public let requiresConfirmation = true
    public let confirmationNotice = "Proposed entry only. Confirm the original fact before saving."
    public let unresolvedFields: [String]
}
public enum AssistantIntent: Encodable, Sendable {
    case retrieve(AssistantQuery)
    case draft(AssistantDraftProposal)
    case clarify(AssistantClarification)
    case unsupported(String)
    private enum Keys: String, CodingKey { case kind, query, proposal, reason }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .retrieve(let query):
            try c.encode("retrieve", forKey: .kind); try c.encode(query, forKey: .query)
        case .draft(let proposal):
            try c.encode("draft", forKey: .kind); try c.encode(proposal, forKey: .proposal)
        case .clarify(let reason):
            try c.encode("clarify", forKey: .kind); try c.encode(reason, forKey: .reason)
        case .unsupported(let reason):
            try c.encode("unsupported", forKey: .kind); try c.encode(reason, forKey: .reason)
        }
    }
}

/// Typed factories validate data. Notes never become an intent or executable instruction.
public struct AssistantRecord: Codable, Sendable {
    public let source: AssistantSource
    public let sourceID: String
    public let revision: Int
    public let day: String
    public let timeZone: String
    public let availableAtUTC: String
    public let removed: Bool
    public let occurredAtUTC: String?
    public let activity: String?
    public let durationSeconds: String?
    public let energy: Int?
    public let weightKg: String?
    public let note: String?
    private init(
        source: AssistantSource, id: String, revision: Int, day: String, timeZone: String,
        availableAtUTC: String, removed: Bool = false, occurredAtUTC: String? = nil,
        activity: String? = nil, durationSeconds: String? = nil, energy: Int? = nil,
        weightKg: String? = nil, note: String? = nil
    ) throws {
        try assistantID(id); _ = try AssistantCalendar.day(day);
        _ = try AssistantCalendar.zone(timeZone)
        let availability = try AssistantInstant(availableAtUTC)
        guard (1...1_000_000_000).contains(revision), note?.utf8.count ?? 0 <= 2048 else {
            throw AssistantError("record_bound")
        }
        if let occurredAtUTC {
            let event = try AssistantInstant(occurredAtUTC)
            guard event <= availability, try event.day(in: timeZone) == day else {
                throw AssistantError("record_time_mismatch")
            }
        } else if !removed, source != .energy {
            throw AssistantError("record_time_required")
        }
        if source == .energy, day > (try availability.day(in: timeZone)) {
            throw AssistantError("future_diary")
        }
        if !removed {
            switch source {
            case .workouts:
                guard let activity, !activity.isEmpty, activity.utf8.count <= 128 else {
                    throw AssistantError("activity_required")
                }
                if let durationSeconds { try assistantDecimal(durationSeconds) }
            case .energy:
                guard let energy, (1...5).contains(energy) else {
                    throw AssistantError("invalid_energy")
                }
            case .weight:
                guard let weightKg else { throw AssistantError("weight_required") };
                try assistantDecimal(weightKg)
            }
        }
        self.source = source; self.sourceID = id; self.revision = revision; self.day = day;
        self.timeZone = timeZone
        self.availableAtUTC = availableAtUTC; self.removed = removed;
        self.occurredAtUTC = occurredAtUTC
        self.activity = activity; self.durationSeconds = durationSeconds; self.energy = energy;
        self.weightKg = weightKg; self.note = note
    }
    public static func workout(
        id: String, revision: Int, day: String, timeZone: String, availableAtUTC: String,
        occurredAtUTC: String, activity: String, durationSeconds: String?, note: String? = nil
    ) throws -> Self {
        try Self(
            source: .workouts, id: id, revision: revision, day: day, timeZone: timeZone,
            availableAtUTC: availableAtUTC,
            occurredAtUTC: occurredAtUTC, activity: activity, durationSeconds: durationSeconds,
            note: note)
    }
    public static func diary(
        id: String, revision: Int, day: String, timeZone: String, availableAtUTC: String,
        energy: Int, note: String? = nil
    ) throws -> Self {
        try Self(
            source: .energy, id: id, revision: revision, day: day, timeZone: timeZone,
            availableAtUTC: availableAtUTC, energy: energy, note: note)
    }
    public static func weight(
        id: String, revision: Int, day: String, timeZone: String, availableAtUTC: String,
        occurredAtUTC: String, weightKg: String, note: String? = nil
    ) throws -> Self {
        try Self(
            source: .weight, id: id, revision: revision, day: day, timeZone: timeZone,
            availableAtUTC: availableAtUTC,
            occurredAtUTC: occurredAtUTC, weightKg: weightKg, note: note)
    }
    public static func tombstone(
        source: AssistantSource, id: String, revision: Int, day: String, timeZone: String,
        availableAtUTC: String
    ) throws -> Self {
        try Self(
            source: source, id: id, revision: revision, day: day, timeZone: timeZone,
            availableAtUTC: availableAtUTC, removed: true)
    }
    public init(from decoder: Decoder) throws {
        try assistantWire(
            decoder,
            allowed: [
                "source", "sourceID", "revision", "day", "timeZone", "availableAtUTC", "removed",
                "occurredAtUTC", "activity", "durationSeconds", "energy", "weightKg", "note",
            ],
            required: ["source", "sourceID", "revision", "day", "timeZone", "availableAtUTC"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let source = try c.decode(AssistantSource.self, forKey: .source)
        let removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        let activity = try c.decodeIfPresent(String.self, forKey: .activity)
        let duration = try c.decodeIfPresent(String.self, forKey: .durationSeconds)
        let energy = try c.decodeIfPresent(Int.self, forKey: .energy)
        let weight = try c.decodeIfPresent(String.self, forKey: .weightKg)
        guard (source == .workouts || (activity == nil && duration == nil)),
            (source == .energy || energy == nil), (source == .weight || weight == nil),
            !removed || (activity == nil && duration == nil && energy == nil && weight == nil)
        else { throw AssistantError("incompatible_record_fields") }
        try self.init(
            source: source, id: c.decode(String.self, forKey: .sourceID),
            revision: c.decode(Int.self, forKey: .revision),
            day: c.decode(String.self, forKey: .day),
            timeZone: c.decode(String.self, forKey: .timeZone),
            availableAtUTC: c.decode(String.self, forKey: .availableAtUTC), removed: removed,
            occurredAtUTC: c.decodeIfPresent(String.self, forKey: .occurredAtUTC),
            activity: activity,
            durationSeconds: duration, energy: energy, weightKg: weight,
            note: c.decodeIfPresent(String.self, forKey: .note))
    }
}

public struct AssistantSnapshot: Codable, Sendable {
    public let startDay: String
    public let endDay: String
    public let timeZone: String
    public let capturedAtUTC: String
    public let workoutsAvailable: Bool
    public let energyAvailable: Bool
    public let weightAvailable: Bool
    public let records: [AssistantRecord]
    public init(
        startDay: String, endDay: String, timeZone: String, capturedAtUTC: String,
        workoutsAvailable: Bool, energyAvailable: Bool, weightAvailable: Bool,
        records: [AssistantRecord]
    ) throws {
        try AssistantCalendar.range(startDay, endDay, maximum: 366);
        _ = try AssistantCalendar.zone(timeZone)
        let capture = try AssistantInstant(capturedAtUTC)
        guard records.count <= 128 else { throw AssistantError("snapshot_bound") }
        for record in records {
            guard record.timeZone == timeZone, record.day >= startDay, record.day <= endDay,
                try AssistantInstant(record.availableAtUTC) <= capture
            else { throw AssistantError("snapshot_scope") }
        }
        self.startDay = startDay; self.endDay = endDay; self.timeZone = timeZone;
        self.capturedAtUTC = capturedAtUTC
        self.workoutsAvailable = workoutsAvailable; self.energyAvailable = energyAvailable;
        self.weightAvailable = weightAvailable; self.records = records
    }
    public init(from decoder: Decoder) throws {
        try assistantWire(
            decoder,
            allowed: [
                "startDay", "endDay", "timeZone", "capturedAtUTC", "workoutsAvailable",
                "energyAvailable", "weightAvailable", "records",
            ],
            required: [
                "startDay", "endDay", "timeZone", "capturedAtUTC", "workoutsAvailable",
                "energyAvailable", "weightAvailable", "records",
            ])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            startDay: c.decode(String.self, forKey: .startDay),
            endDay: c.decode(String.self, forKey: .endDay),
            timeZone: c.decode(String.self, forKey: .timeZone),
            capturedAtUTC: c.decode(String.self, forKey: .capturedAtUTC),
            workoutsAvailable: c.decode(Bool.self, forKey: .workoutsAvailable),
            energyAvailable: c.decode(Bool.self, forKey: .energyAvailable),
            weightAvailable: c.decode(Bool.self, forKey: .weightAvailable),
            records: c.decode([AssistantRecord].self, forKey: .records))
    }
    func available(_ source: AssistantSource) -> Bool {
        switch source {
        case .workouts: workoutsAvailable;
        case .energy: energyAvailable;
        case .weight: weightAvailable
        }
    }
}
public struct AssistantAnswer: Encodable, Sendable {
    public let status: String
    public let reason: String
    public let query: AssistantQuery
    public let records: [AssistantRecord]
    public let sourceNotesAreData = true
    public var recordCount: Int { records.count }
}
