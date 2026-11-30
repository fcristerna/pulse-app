import CryptoKit
import Foundation

private func evidenceError(_ message: String) -> WorkoutError {
    WorkoutError("invalid-evidence", message)
}
private func evidenceID(_ value: String, _ label: String) throws {
    guard !value.isEmpty, value.utf8.count <= 256,
        value == value.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw evidenceError("\(label) must be nonblank, bounded text without control characters.")
    }
}

private struct EvidenceCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private typealias EvidenceObject = KeyedDecodingContainer<EvidenceCodingKey>
private func evidenceObject(
    _ decoder: Decoder, _ required: Set<String>, _ optional: Set<String> = []
) throws -> EvidenceObject {
    let object = try decoder.container(keyedBy: EvidenceCodingKey.self)
    let keys = Set(object.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw evidenceError("Evidence has missing or unsupported fields.")
    }
    return object
}
private extension KeyedDecodingContainer where Key == EvidenceCodingKey {
    func value<T: Decodable>(_ name: String) throws -> T {
        try decode(T.self, forKey: EvidenceCodingKey(name))
    }
    func optional<T: Decodable>(_ name: String) throws -> T? {
        try decodeIfPresent(T.self, forKey: EvidenceCodingKey(name))
    }
}
private func evidenceBytes(_ object: Any) throws -> Data {
    try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
}
private func evidenceHash(_ object: Any) -> String {
    // All callers create finite, JSON-compatible canonical projections from validated fields.
    let data = try! evidenceBytes(object)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

public enum EvidenceFamily: String, CaseIterable, Codable, Sendable {
    case workout, vo2Max, heartRate, restingHeartRate, hrvSDNN, dailySteps
    public var title: String {
        switch self {
        case .workout: "Workout timing"
        case .vo2Max: "Cardio Fitness"
        case .heartRate: "Heart rate"
        case .restingHeartRate: "Resting heart rate"
        case .hrvSDNN: "HRV · SDNN"
        case .dailySteps: "Daily steps"
        }
    }
    public var canonicalUnit: String {
        switch self {
        case .workout: "s"
        case .vo2Max: "mL/kg/min"
        case .heartRate, .restingHeartRate: "count/min"
        case .hrvSDNN: "ms"
        case .dailySteps: "steps"
        }
    }
}

/// Decimal text is the wire value. Double is a display conversion, never the comparison identity.
public struct EvidenceDecimal: Codable, Equatable, Sendable {
    private static let format = try! NSRegularExpression(
        pattern: #"^[+-]?[0-9]+(?:\.[0-9]{1,9})?$"#)
    public let original: String
    public let canonical: String
    public var decimalValue: Decimal {
        Decimal(string: canonical, locale: Locale(identifier: "en_US_POSIX"))!
    }
    public var doubleValue: Double { NSDecimalNumber(decimal: decimalValue).doubleValue }
    public var isInteger: Bool { !canonical.contains(".") }

    public init(_ text: String) throws {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard text.utf8.count <= 128,
            Self.format.firstMatch(in: text, range: range)?.range == range
        else {
            throw evidenceError(
                "A quantity must be decimal text with at most nine fractional digits.")
        }
        let negative = text.hasPrefix("-")
        let unsigned = text.hasPrefix("-") || text.hasPrefix("+") ? String(text.dropFirst()) : text
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        let digits = parts.joined().drop(while: { $0 == "0" })
        guard digits.count <= 18 else {
            throw evidenceError("A quantity exceeds 18 significant digits.")
        }
        let integral = String(parts[0].drop(while: { $0 == "0" }))
        let fraction =
            parts.count == 2
            ? String(parts[1].reversed().drop(while: { $0 == "0" }).reversed()) : ""
        let magnitude =
            (integral.isEmpty ? "0" : integral) + (fraction.isEmpty ? "" : "." + fraction)
        let normalized = (negative && magnitude != "0" ? "-" : "") + magnitude
        guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")),
            !value.isNaN
        else { throw evidenceError("A quantity is outside the decimal range.") }
        self.original = text; self.canonical = normalized
    }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.canonical == rhs.canonical }
    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(original)
    }
}

/// Exact RFC 3339 representation, with bounded fractional text and no Double-based identity.
public struct EvidenceInstant: Codable, Equatable, Comparable, Sendable {
    private static let format = try! NSRegularExpression(
        pattern:
            #"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]{1,18}))?(Z|[+-][0-9]{2}:[0-9]{2})$"#
    )
    private static let utcCalendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.locale = Locale(identifier: "en_US_POSIX")
        return value
    }()
    public let original: String
    public let canonical: String
    /// Fixed fractional width makes lexicographic database ordering exact for accepted wire precision.
    public let sortKey: String
    private let displayDate: Date

    public init(_ text: String) throws {
        guard text.utf8.count <= 96 else {
            throw evidenceError("A timestamp exceeds the wire limit.")
        }
        let raw = text as NSString
        guard
            let match = Self.format.firstMatch(
                in: text, range: NSRange(location: 0, length: raw.length)),
            match.range.length == raw.length
        else { throw evidenceError("Use RFC 3339 with seconds and an explicit offset.") }
        func part(_ index: Int) -> String {
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : raw.substring(with: range)
        }
        let year = Int(part(1))!, month = Int(part(2))!, day = Int(part(3))!
        let hour = Int(part(4))!, minute = Int(part(5))!, second = Int(part(6))!
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        let offset = part(8)
        let offsetHour = offset == "Z" ? 0 : Int(offset.dropFirst().prefix(2))!
        let offsetMinute = offset == "Z" ? 0 : Int(offset.suffix(2))!
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1, day <= days[month - 1],
            hour < 24, minute < 60, second < 60, offsetHour < 24, offsetMinute < 60,
            offset != "-00:00"
        else { throw evidenceError("A timestamp has an invalid date or unknown offset.") }
        let calendar = Self.utcCalendar
        var components = DateComponents()
        components.era = 1; components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second
        guard let wall = calendar.date(from: components) else {
            throw evidenceError("The timestamp is outside the supported calendar.")
        }
        let sign = offset.hasPrefix("-") ? -1 : 1
        let whole = wall.addingTimeInterval(-Double(sign * (offsetHour * 3600 + offsetMinute * 60)))
        let utc = calendar.dateComponents(
            [.era, .year, .month, .day, .hour, .minute, .second], from: whole)
        guard utc.era == 1, let utcYear = utc.year, (1...9999).contains(utcYear) else {
            throw evidenceError("The normalized timestamp is outside years 0001 through 9999.")
        }
        let base = String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d", utcYear, utc.month!, utc.day!, utc.hour!,
            utc.minute!, utc.second!)
        let fraction = String(part(7).reversed().drop(while: { $0 == "0" }).reversed())
        self.original = text
        self.canonical =
            base + "."
            + fraction.padding(toLength: max(9, fraction.count), withPad: "0", startingAt: 0) + "Z"
        self.sortKey = base + "." + fraction.padding(toLength: 18, withPad: "0", startingAt: 0)
        self.displayDate = whole.addingTimeInterval(fraction.isEmpty ? 0 : Double("0." + fraction)!)
    }
    public init(date: Date) throws {
        let represented = date.timeIntervalSinceReferenceDate
        guard represented.isFinite else { throw evidenceError("A read timestamp must be finite.") }
        var whole = floor(represented)
        var fraction = Int(((represented - whole) * 1_000_000_000).rounded())
        if fraction == 1_000_000_000 { whole += 1; fraction = 0 }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        let base = formatter.string(from: Date(timeIntervalSinceReferenceDate: whole)).dropLast()
        try self.init("\(base).\(String(format: "%09d", fraction))Z")
    }
    public var date: Date { displayDate }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.sortKey == rhs.sortKey }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.sortKey < rhs.sortKey }
    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(original)
    }
}

public struct EvidenceWindow: Codable, Equatable, Sendable {
    public let start: EvidenceInstant
    public let end: EvidenceInstant
    public let timeZone: String
    public init(start: String, end: String, timeZone: String) throws {
        let low = try EvidenceInstant(start), high = try EvidenceInstant(end)
        guard high > low, TimeZone(identifier: timeZone) != nil, timeZone.utf8.count <= 96 else {
            throw evidenceError("A window requires ordered instants and a valid named timezone.")
        }
        self.start = low; self.end = high; self.timeZone = timeZone
    }
    public func contains(_ instant: EvidenceInstant) -> Bool { instant >= start && instant < end }
    fileprivate var canonicalObject: [String: Any] {
        ["start": start.canonical, "end": end.canonical, "timeZone": timeZone]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(decoder, ["start", "end", "timeZone"])
        let start: EvidenceInstant = try c.value("start"), end: EvidenceInstant = try c.value("end")
        try self.init(start: start.original, end: end.original, timeZone: c.value("timeZone"))
    }
}

public struct EvidenceObjectKey: Codable, Equatable, Sendable {
    public let namespace: String
    public let family: EvidenceFamily
    public let sourceID: String
    public init(namespace: String, family: EvidenceFamily, sourceID: String) throws {
        try evidenceID(namespace, "Namespace"); try evidenceID(sourceID, "Source object ID")
        self.namespace = namespace; self.family = family; self.sourceID = sourceID
    }
    public var storageKey: String { evidenceHash(canonicalObject) }
    fileprivate var canonicalObject: [String: Any] {
        ["namespace": namespace, "family": family.rawValue, "sourceID": sourceID]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(decoder, ["namespace", "family", "sourceID"])
        try self.init(
            namespace: c.value("namespace"), family: c.value("family"),
            sourceID: c.value("sourceID"))
    }
}

public struct EvidenceSource: Codable, Equatable, Sendable {
    public let sourceName: String
    public let deviceName: String?
    public init(sourceName: String, deviceName: String? = nil) throws {
        try evidenceID(sourceName, "Source name");
        if let deviceName { try evidenceID(deviceName, "Device name") }
        self.sourceName = sourceName; self.deviceName = deviceName
    }
    fileprivate var canonicalObject: [String: Any] {
        ["sourceName": sourceName, "deviceName": deviceName as Any? ?? NSNull()]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(decoder, ["sourceName"], ["deviceName"])
        try self.init(sourceName: c.value("sourceName"), deviceName: c.optional("deviceName"))
    }
}

public struct EvidenceQuantity: Codable, Equatable, Sendable {
    public let value: EvidenceDecimal
    public let unit: String
    public init(value: String, unit: String) throws {
        self.value = try EvidenceDecimal(value); try evidenceID(unit, "Unit"); self.unit = unit
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(decoder, ["value", "unit"])
        let value: EvidenceDecimal = try c.value("value")
        try self.init(value: value.original, unit: c.value("unit"))
    }
}

public struct EvidenceWorkout: Codable, Equatable, Sendable {
    public let sourceActivityCode: String
    public let mappedActivity: WorkoutActivity
    public let start: EvidenceInstant
    public let end: EvidenceInstant
    public let activeDurationSeconds: EvidenceDecimal?
    public init(
        sourceActivityCode: String, mappedActivity: WorkoutActivity, start: String, end: String,
        activeDurationSeconds: String?
    ) throws {
        try evidenceID(sourceActivityCode, "Source activity code")
        let low = try EvidenceInstant(start), high = try EvidenceInstant(end)
        let duration = try activeDurationSeconds.map(EvidenceDecimal.init)
        guard high >= low, duration == nil || duration!.decimalValue > 0 else {
            throw evidenceError(
                "Workout dates must be ordered and a supplied active duration must be positive.")
        }
        self.sourceActivityCode = sourceActivityCode; self.mappedActivity = mappedActivity
        self.start = low; self.end = high; self.activeDurationSeconds = duration
    }
    public var elapsedSeconds: String {
        // Calendar whole seconds are exact over this bounded year range; fractional subtraction is Decimal.
        let wholeLow = String(start.canonical.prefix(19)) + "Z",
            wholeHigh = String(end.canonical.prefix(19)) + "Z"
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime]
        let whole = Decimal(
            Int64(
                formatter.date(from: wholeHigh)!.timeIntervalSince(formatter.date(from: wholeLow)!))
        )
        let lowFraction = Decimal(string: "0." + start.canonical.dropFirst(20).dropLast())!
        let highFraction = Decimal(string: "0." + end.canonical.dropFirst(20).dropLast())!
        return NSDecimalNumber(decimal: whole + highFraction - lowFraction).stringValue
    }
    public var compatibilityDurationMinutes: Int? {
        guard let seconds = activeDurationSeconds else { return nil }
        let minutes = seconds.decimalValue / 60
        var original = minutes, integral = Decimal(); NSDecimalRound(&integral, &original, 0, .down)
        guard minutes == integral, minutes >= 1, minutes <= Decimal(9_007_199_254_740_991) else {
            return nil
        }
        return NSDecimalNumber(decimal: minutes).intValue
    }
    fileprivate var canonicalObject: [String: Any] {
        [
            "sourceActivityCode": sourceActivityCode, "mappedActivity": mappedActivity.rawValue,
            "start": start.canonical, "end": end.canonical,
            "activeDurationSeconds": activeDurationSeconds?.canonical as Any? ?? NSNull(),
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["sourceActivityCode", "mappedActivity", "start", "end"],
            ["activeDurationSeconds"])
        let start: EvidenceInstant = try c.value("start"), end: EvidenceInstant = try c.value("end")
        let duration: EvidenceDecimal? = try c.optional("activeDurationSeconds")
        try self.init(
            sourceActivityCode: c.value("sourceActivityCode"),
            mappedActivity: c.value("mappedActivity"),
            start: start.original, end: end.original, activeDurationSeconds: duration?.original)
    }
}

public struct EvidenceDailySteps: Codable, Equatable, Sendable {
    public let day: String
    public let interval: EvidenceWindow
    public let aggregationPolicy: String
    public let revision: Int
    public let total: EvidenceDecimal?
    public let sourceCounts: [String: String]
    public init(
        day: String, interval: EvidenceWindow, aggregationPolicy: String, revision: Int,
        total: String?, sourceCounts: [String: String]
    ) throws {
        try evidenceID(aggregationPolicy, "Aggregation policy")
        guard day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
            revision > 0, revision <= 9_007_199_254_740_991, sourceCounts.count <= 64
        else {
            throw evidenceError(
                "A daily snapshot needs a declared day, bounded revision and bounded provenance.")
        }
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: interval.timeZone)!
        let low = interval.start.date
        let dateParts = calendar.dateComponents([.year, .month, .day], from: low)
        let actualDay = String(
            format: "%04d-%02d-%02d", dateParts.year!, dateParts.month!, dateParts.day!)
        let midnight = calendar.startOfDay(for: low)
        let next = calendar.date(byAdding: .day, value: 1, to: midnight)!
        guard day == actualDay, interval.start == (try EvidenceInstant(date: midnight)),
            interval.end == (try EvidenceInstant(date: next))
        else {
            throw evidenceError(
                "A daily snapshot interval must cover exactly its declared local day.")
        }
        let amount = try total.map(EvidenceDecimal.init)
        guard amount == nil || amount!.isInteger && amount!.decimalValue >= 0 else {
            throw evidenceError("A reconciled step total must be unknown or a nonnegative integer.")
        }
        for (name, count) in sourceCounts {
            try evidenceID(name, "Step provenance source")
            let value = try EvidenceDecimal(count)
            guard value.isInteger, value.decimalValue >= 0 else {
                throw evidenceError("Source step counts must be nonnegative integers.")
            }
        }
        self.day = day; self.interval = interval; self.aggregationPolicy = aggregationPolicy
        self.revision = revision; self.total = amount; self.sourceCounts = sourceCounts
    }
    fileprivate func logicalKey(namespace: String) -> String {
        evidenceHash([
            "namespace": namespace, "day": day, "timeZone": interval.timeZone,
            "aggregationPolicy": aggregationPolicy,
        ])
    }
    fileprivate var canonicalObject: [String: Any] {
        [
            "day": day, "interval": interval.canonicalObject,
            "aggregationPolicy": aggregationPolicy,
            "revision": revision, "total": total?.canonical as Any? ?? NSNull(),
            "sourceCounts": sourceCounts.mapValues { try! EvidenceDecimal($0).canonical },
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["day", "interval", "aggregationPolicy", "revision", "sourceCounts"], ["total"]
        )
        let amount: EvidenceDecimal? = try c.optional("total")
        try self.init(
            day: c.value("day"), interval: c.value("interval"),
            aggregationPolicy: c.value("aggregationPolicy"),
            revision: c.value("revision"), total: amount?.original,
            sourceCounts: c.value("sourceCounts"))
    }
}

public enum EvidencePayload: Codable, Equatable, Sendable {
    case quantity(EvidenceQuantity)
    case workout(EvidenceWorkout)
    case dailySteps(EvidenceDailySteps)
    fileprivate var canonicalObject: [String: Any] {
        switch self {
        case .quantity(let value):
            ["kind": "quantity", "value": value.value.canonical, "unit": value.unit]
        case .workout(let value): ["kind": "workout", "value": value.canonicalObject]
        case .dailySteps(let value): ["kind": "dailySteps", "value": value.canonicalObject]
        }
    }
}

public struct EvidenceObservation: Codable, Equatable, Sendable {
    public let wireVersion: Int
    public let key: EvidenceObjectKey
    public let occurredAt: EvidenceInstant
    public let source: EvidenceSource
    public let payload: EvidencePayload
    public init(
        wireVersion: Int = 1, key: EvidenceObjectKey, occurredAt: EvidenceInstant,
        source: EvidenceSource, payload: EvidencePayload
    ) throws {
        guard wireVersion == 1 else { throw evidenceError("Unsupported evidence wire version.") }
        switch (key.family, payload) {
        case (.workout, .workout(let workout)):
            guard occurredAt == workout.start else {
                throw evidenceError("Workout occurrence must match its source start.")
            }
        case (.dailySteps, .dailySteps(let steps)):
            guard occurredAt == steps.interval.start else {
                throw evidenceError("Daily occurrence must match its declared day start.")
            }
        case (.vo2Max, .quantity(let quantity)), (.heartRate, .quantity(let quantity)),
            (.restingHeartRate, .quantity(let quantity)), (.hrvSDNN, .quantity(let quantity)):
            guard quantity.unit == key.family.canonicalUnit,
                key.family == .hrvSDNN
                    ? quantity.value.decimalValue >= 0 : quantity.value.decimalValue > 0
            else {
                throw evidenceError(
                    "A quantity has a wrong unit or an invalid value for its family.")
            }
        default: throw evidenceError("The payload does not match its evidence family.")
        }
        self.wireVersion = wireVersion; self.key = key; self.occurredAt = occurredAt
        self.source = source; self.payload = payload
    }
    public var canonicalFingerprint: String { evidenceHash(canonicalObject) }
    public var canonicalData: Data { try! evidenceBytes(canonicalObject) }
    public var snapshotKey: String? {
        if case .dailySteps(let steps) = payload {
            return steps.logicalKey(namespace: key.namespace)
        }
        return nil
    }
    public var snapshotRevision: Int? {
        if case .dailySteps(let steps) = payload { return steps.revision }; return nil
    }
    fileprivate var canonicalObject: [String: Any] {
        [
            "wireVersion": wireVersion, "key": key.canonicalObject,
            "occurredAt": occurredAt.canonical,
            "source": source.canonicalObject, "payload": payload.canonicalObject,
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["wireVersion", "key", "occurredAt", "source", "payload"])
        try self.init(
            wireVersion: c.value("wireVersion"), key: c.value("key"),
            occurredAt: c.value("occurredAt"),
            source: c.value("source"), payload: c.value("payload"))
    }
}

public enum EvidenceOperation: Codable, Equatable, Sendable {
    case upsert(EvidenceObservation)
    case replace(old: EvidenceObjectKey, new: EvidenceObservation)
    case remove(EvidenceObjectKey)
    fileprivate var canonicalObject: [String: Any] {
        switch self {
        case .upsert(let observation):
            ["kind": "upsert", "observation": observation.canonicalObject]
        case .replace(let old, let new):
            ["kind": "replace", "old": old.canonicalObject, "new": new.canonicalObject]
        case .remove(let key): ["kind": "remove", "key": key.canonicalObject]
        }
    }
}

public struct EvidenceFeed: Codable, Equatable, Sendable {
    public let id: String
    public let namespace: String
    public let family: EvidenceFamily
    public let window: EvidenceWindow
    public let configurationVersion: Int
    public init(
        id: String, namespace: String, family: EvidenceFamily, window: EvidenceWindow,
        configurationVersion: Int = 1
    ) throws {
        try evidenceID(id, "Feed ID"); try evidenceID(namespace, "Feed namespace")
        guard configurationVersion > 0, configurationVersion <= 9_007_199_254_740_991 else {
            throw evidenceError("The feed configuration version is invalid.")
        }
        self.id = id; self.namespace = namespace; self.family = family
        self.window = window; self.configurationVersion = configurationVersion
    }
    public var canonicalFingerprint: String { evidenceHash(canonicalObject) }
    fileprivate var canonicalObject: [String: Any] {
        [
            "id": id, "namespace": namespace, "family": family.rawValue,
            "window": window.canonicalObject, "configurationVersion": configurationVersion,
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["id", "namespace", "family", "window", "configurationVersion"])
        try self.init(
            id: c.value("id"), namespace: c.value("namespace"), family: c.value("family"),
            window: c.value("window"), configurationVersion: c.value("configurationVersion"))
    }
}

public struct EvidencePage: Codable, Equatable, Sendable {
    public let feed: EvidenceFeed
    public let pageID: String
    public let expectedCheckpoint: String?
    public let nextCheckpoint: String?
    public let operations: [EvidenceOperation]
    public init(
        feed: EvidenceFeed, pageID: String, expectedCheckpoint: String?, nextCheckpoint: String?,
        operations: [EvidenceOperation]
    ) throws {
        try evidenceID(pageID, "Page ID")
        if let expectedCheckpoint { try evidenceID(expectedCheckpoint, "Expected checkpoint") }
        if let nextCheckpoint { try evidenceID(nextCheckpoint, "Next checkpoint") }
        guard operations.count <= 512, operations.isEmpty || nextCheckpoint != nil,
            nextCheckpoint == nil || nextCheckpoint != expectedCheckpoint
        else {
            throw evidenceError("A bounded nonempty page needs a new checkpoint token.")
        }
        var touched = Set<String>()
        func validate(_ key: EvidenceObjectKey) throws {
            guard key.namespace == feed.namespace, key.family == feed.family,
                touched.insert(key.storageKey).inserted
            else {
                throw evidenceError(
                    "Page identities must match its feed and occur once per operation.")
            }
        }
        for operation in operations {
            switch operation {
            case .upsert(let observation):
                try validate(observation.key)
                guard feed.window.contains(observation.occurredAt) else {
                    throw evidenceError("An observation is outside its feed window.")
                }
            case .replace(let old, let new):
                try validate(old); try validate(new.key)
                guard feed.window.contains(new.occurredAt) else {
                    throw evidenceError("A replacement is outside its feed window.")
                }
            case .remove(let key): try validate(key)
            }
        }
        self.feed = feed; self.pageID = pageID; self.expectedCheckpoint = expectedCheckpoint
        self.nextCheckpoint = nextCheckpoint; self.operations = operations
        guard try JSONEncoder().encode(self).count <= 1_048_576 else {
            throw evidenceError("The encoded page exceeds 1 MiB.")
        }
    }
    public var canonicalFingerprint: String {
        evidenceHash([
            "feed": feed.canonicalObject, "pageID": pageID,
            "expectedCheckpoint": expectedCheckpoint as Any? ?? NSNull(),
            "nextCheckpoint": nextCheckpoint as Any? ?? NSNull(),
            "operations": operations.map(\.canonicalObject),
        ])
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["feed", "pageID", "operations"], ["expectedCheckpoint", "nextCheckpoint"])
        try self.init(
            feed: c.value("feed"), pageID: c.value("pageID"),
            expectedCheckpoint: c.optional("expectedCheckpoint"),
            nextCheckpoint: c.optional("nextCheckpoint"), operations: c.value("operations"))
    }
}

public struct EvidencePageReceipt: Codable, Equatable, Sendable {
    public let feedID: String
    public let pageID: String
    public let checkpoint: String?
    public let acceptedAt: EvidenceInstant
    public let acceptedSequence: Int
    public let added: Int
    public let existing: Int
    public let replaced: Int
    public let removed: Int
    public let replay: Bool
    public init(
        feedID: String, pageID: String, checkpoint: String?, acceptedAt: EvidenceInstant,
        acceptedSequence: Int,
        added: Int, existing: Int, replaced: Int, removed: Int, replay: Bool
    ) {
        self.feedID = feedID; self.pageID = pageID; self.checkpoint = checkpoint;
        self.acceptedAt = acceptedAt
        self.acceptedSequence = acceptedSequence; self.added = added; self.existing = existing
        self.replaced = replaced; self.removed = removed; self.replay = replay
    }
}

public struct EvidenceRecord: Codable, Equatable, Sendable {
    public let observation: EvidenceObservation
    public let acceptedAt: EvidenceInstant
    public let acceptedSequence: Int
    public let replacementFor: EvidenceObjectKey?
    public init(
        observation: EvidenceObservation, acceptedAt: EvidenceInstant, acceptedSequence: Int,
        replacementFor: EvidenceObjectKey? = nil
    ) {
        self.observation = observation; self.acceptedAt = acceptedAt;
        self.acceptedSequence = acceptedSequence
        self.replacementFor = replacementFor
    }
}
public struct EvidenceTombstone: Codable, Equatable, Sendable {
    public let key: EvidenceObjectKey
    public let acceptedAt: EvidenceInstant
    public let acceptedSequence: Int
    public let replacementKey: EvidenceObjectKey?
    public init(
        key: EvidenceObjectKey, acceptedAt: EvidenceInstant, acceptedSequence: Int,
        replacementKey: EvidenceObjectKey? = nil
    ) {
        self.key = key; self.acceptedAt = acceptedAt; self.acceptedSequence = acceptedSequence;
        self.replacementKey = replacementKey
    }
}
public struct EvidenceCoverage: Codable, Equatable, Sendable {
    public let family: EvidenceFamily
    public let observationCount: Int
    public let latestOccurrence: EvidenceInstant?
    public let lastAppliedRead: EvidenceInstant?
    public init(
        family: EvidenceFamily, observationCount: Int, latestOccurrence: EvidenceInstant?,
        lastAppliedRead: EvidenceInstant?
    ) {
        self.family = family; self.observationCount = observationCount
        self.latestOccurrence = latestOccurrence; self.lastAppliedRead = lastAppliedRead
    }
    public func isStale(at now: Date, threshold: TimeInterval = 24 * 60 * 60) -> Bool {
        guard let lastAppliedRead else { return false }
        return now.timeIntervalSince(lastAppliedRead.date) > threshold
    }
}
public struct EvidenceSnapshot: Codable, Equatable, Sendable {
    public let window: EvidenceWindow
    public let asOfSequence: Int
    public let observations: [EvidenceRecord]
    public let tombstones: [EvidenceTombstone]
    public let coverage: [EvidenceCoverage]
    public init(
        window: EvidenceWindow, asOfSequence: Int, observations: [EvidenceRecord],
        tombstones: [EvidenceTombstone], coverage: [EvidenceCoverage]
    ) {
        self.window = window; self.asOfSequence = asOfSequence; self.observations = observations
        self.tombstones = tombstones; self.coverage = coverage
    }
}

public struct WorkoutEvidenceTiming: Codable, Equatable, Sendable {
    public let key: EvidenceObjectKey
    public let sourceStartedAt: String
    public let sourceEndedAt: String
    public let durationSeconds: String?
    public init(
        key: EvidenceObjectKey, sourceStartedAt: String, sourceEndedAt: String,
        durationSeconds: String?
    ) throws {
        guard key.family == .workout else {
            throw evidenceError("A timing link requires a workout key.")
        }
        let timing = try EvidenceWorkout(
            sourceActivityCode: "linked-source", mappedActivity: .other,
            start: sourceStartedAt, end: sourceEndedAt, activeDurationSeconds: durationSeconds)
        self.key = key; self.sourceStartedAt = timing.start.canonical;
        self.sourceEndedAt = timing.end.canonical
        self.durationSeconds = timing.activeDurationSeconds?.canonical
    }
    public var elapsedSeconds: String { timing.elapsedSeconds }
    public var compatibilityDurationMinutes: Int? { timing.compatibilityDurationMinutes }
    private var timing: EvidenceWorkout {
        try! EvidenceWorkout(
            sourceActivityCode: "linked-source", mappedActivity: .other,
            start: sourceStartedAt, end: sourceEndedAt, activeDurationSeconds: durationSeconds)
    }
    public init(from decoder: Decoder) throws {
        let c = try evidenceObject(
            decoder, ["key", "sourceStartedAt", "sourceEndedAt"], ["durationSeconds"])
        try self.init(
            key: c.value("key"), sourceStartedAt: c.value("sourceStartedAt"),
            sourceEndedAt: c.value("sourceEndedAt"), durationSeconds: c.optional("durationSeconds"))
    }
}
