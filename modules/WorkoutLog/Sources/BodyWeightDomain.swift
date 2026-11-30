import CryptoKit
import Foundation

private struct WeightKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func weightObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> KeyedDecodingContainer<WeightKey>
{
    let c = try decoder.container(keyedBy: WeightKey.self)
    let keys = Set(c.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError(
            "invalid-body-weight", "The weight object has missing or unsupported fields.")
    }
    return c
}
func weightID(_ value: String) throws {
    guard !value.isEmpty, value.utf8.count <= 256,
        value == value.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw WorkoutError(
            "invalid-body-weight-id", "Use a nonblank, bounded ID without control characters.")
    }
}
func weightSameID(_ lhs: String, _ rhs: String) -> Bool { Data(lhs.utf8) == Data(rhs.utf8) }

/// Date labels refer to each measurement's explicitly named timezone, never the machine's zone.
enum BodyWeightCalendar {
    private static let zones = Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"])
    static func validate(day: String) throws {
        guard day.utf8.count == 10,
            day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
        else {
            throw WorkoutError("invalid-body-weight-day", "Use an ISO local measurement date.")
        }
        _ = try EvidenceInstant(day + "T00:00:00Z")
    }
    static func zone(_ name: String) throws -> TimeZone {
        guard name.utf8.count <= 96, zones.contains(name), let zone = TimeZone(identifier: name)
        else {
            throw WorkoutError(
                "invalid-body-weight-zone", "Choose an explicit named measurement timezone.")
        }
        return zone
    }
    static func day(of instant: EvidenceInstant, timeZone: String) throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try zone(timeZone)
        // Fractions cannot change the local calendar second. Avoid Double rounding at midnight.
        let whole = try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z")
        let parts = calendar.dateComponents([.year, .month, .day], from: whole.date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

public enum BodyWeightUnit: String, Codable, Sendable { case kg, lb }

/// A manually reported scale reading, not an inferred body-composition or health assessment.
public struct BodyWeightEntry: Codable, Equatable, Sendable {
    public let measurementID: String
    public let measuredAt: String
    public let measuredDay: String
    public let timeZone: String
    /// Original decimal spelling and unit are retained in every revision.
    public let value: String
    public let unit: BodyWeightUnit
    /// Optional scale resolution, in the original unit; it is not an accuracy guarantee.
    public let resolution: String?
    public let device: String?
    public let context: String?

    public init(
        measurementID: String, measuredAt: String, measuredDay: String, timeZone: String,
        value: String, unit: BodyWeightUnit, resolution: String? = nil,
        device: String? = nil, context: String? = nil
    ) throws {
        try weightID(measurementID)
        try BodyWeightCalendar.validate(day: measuredDay)
        let instant = try EvidenceInstant(measuredAt)
        guard try BodyWeightCalendar.day(of: instant, timeZone: timeZone) == measuredDay else {
            throw WorkoutError(
                "body-weight-day-mismatch",
                "The measurement instant must belong to its stated local date and timezone.")
        }
        let amount = try EvidenceDecimal(value)
        guard amount.decimalValue > 0 else {
            throw WorkoutError("invalid-body-weight-value", "Enter a positive decimal weight.")
        }
        if let resolution {
            guard try EvidenceDecimal(resolution).decimalValue > 0 else {
                throw WorkoutError(
                    "invalid-body-weight-resolution",
                    "Scale resolution must be a positive decimal in the recorded unit.")
            }
        }
        for text in [device, context].compactMap({ $0 }) {
            guard !text.isEmpty, text.utf8.count <= 512,
                text == text.trimmingCharacters(in: .whitespacesAndNewlines),
                !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }
                )
            else {
                throw WorkoutError(
                    "invalid-body-weight-metadata",
                    "Optional measurement notes must be bounded, nonblank text without control characters."
                )
            }
        }
        _ = try Self.convert(amount, unit: unit)
        self.measurementID = measurementID; self.measuredAt = measuredAt;
        self.measuredDay = measuredDay
        self.timeZone = timeZone; self.value = value; self.unit = unit
        self.resolution = resolution; self.device = device; self.context = context
    }

    /// Exact decimal conversion, with no display rounding or binary floating-point identity.
    public var kilograms: String { try! Self.convert(EvidenceDecimal(value), unit: unit) }
    private static func convert(_ amount: EvidenceDecimal, unit: BodyWeightUnit) throws -> String {
        if unit == .kg { return amount.canonical }
        var lhs = amount.decimalValue
        var rhs = Decimal(string: "0.45359237", locale: Locale(identifier: "en_US_POSIX"))!
        var result = Decimal()
        guard NSDecimalMultiply(&result, &lhs, &rhs, .plain) == .noError else {
            throw WorkoutError(
                "invalid-body-weight-value",
                "The weight cannot be converted without loss of precision.")
        }
        return NSDecimalNumber(decimal: result).stringValue
    }
    var canonicalObject: [String: Any] {
        [
            "measurementID": measurementID,
            "measuredAt": try! EvidenceInstant(measuredAt).canonical,
            "measuredDay": measuredDay, "timeZone": timeZone,
            "value": try! EvidenceDecimal(value).canonical, "unit": unit.rawValue,
            "resolution": resolution.map { try! EvidenceDecimal($0).canonical } as Any? ?? NSNull(),
            "device": device as Any? ?? NSNull(), "context": context as Any? ?? NSNull(),
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try weightObject(
            decoder,
            required: ["measurementID", "measuredAt", "measuredDay", "timeZone", "value", "unit"],
            optional: ["resolution", "device", "context"])
        try self.init(
            measurementID: c.decode(String.self, forKey: WeightKey("measurementID")),
            measuredAt: c.decode(String.self, forKey: WeightKey("measuredAt")),
            measuredDay: c.decode(String.self, forKey: WeightKey("measuredDay")),
            timeZone: c.decode(String.self, forKey: WeightKey("timeZone")),
            value: c.decode(String.self, forKey: WeightKey("value")),
            unit: c.decode(BodyWeightUnit.self, forKey: WeightKey("unit")),
            resolution: c.decodeIfPresent(String.self, forKey: WeightKey("resolution")),
            device: c.decodeIfPresent(String.self, forKey: WeightKey("device")),
            context: c.decodeIfPresent(String.self, forKey: WeightKey("context")))
    }
}

public enum BodyWeightAction: String, Codable, Sendable { case record, correct, void }
public struct BodyWeightCommand: Codable, Sendable {
    public let actionID: String
    public let kind: BodyWeightAction
    public let measurementID: String
    public let expectedRevision: Int?
    public let entry: BodyWeightEntry?

    private init(
        actionID: String, kind: BodyWeightAction, measurementID: String,
        expectedRevision: Int?, entry: BodyWeightEntry?
    ) throws {
        try weightID(actionID); try weightID(measurementID)
        if kind == .record {
            guard expectedRevision == nil else {
                throw WorkoutError(
                    "invalid-body-weight-command", "A first reading cannot name a prior revision.")
            }
        } else {
            guard let expectedRevision, expectedRevision > 0,
                expectedRevision < 9_007_199_254_740_991
            else {
                throw WorkoutError(
                    "invalid-body-weight-command",
                    "A correction or void needs the current revision number.")
            }
        }
        if kind == .void {
            guard entry == nil else {
                throw WorkoutError(
                    "invalid-body-weight-command", "A void cannot replace measurement details.")
            }
        } else {
            guard let entry, weightSameID(measurementID, entry.measurementID) else {
                throw WorkoutError(
                    "body-weight-identity-conflict",
                    "A reading needs details with the same immutable measurement ID.")
            }
        }
        self.actionID = actionID; self.kind = kind; self.measurementID = measurementID
        self.expectedRevision = expectedRevision; self.entry = entry
    }
    public static func record(actionID: String, entry: BodyWeightEntry) throws -> Self {
        try Self(
            actionID: actionID, kind: .record, measurementID: entry.measurementID,
            expectedRevision: nil, entry: entry)
    }
    public static func correct(
        actionID: String, measurementID: String, expectedRevision: Int, entry: BodyWeightEntry
    ) throws -> Self {
        try Self(
            actionID: actionID, kind: .correct, measurementID: measurementID,
            expectedRevision: expectedRevision, entry: entry)
    }
    public static func void(actionID: String, measurementID: String, expectedRevision: Int) throws
        -> Self
    {
        try Self(
            actionID: actionID, kind: .void, measurementID: measurementID,
            expectedRevision: expectedRevision, entry: nil)
    }
    var fingerprint: Data {
        let object: [String: Any] = [
            "actionID": actionID, "kind": kind.rawValue, "measurementID": measurementID,
            "expectedRevision": expectedRevision as Any? ?? NSNull(),
            "entry": entry?.canonicalObject as Any? ?? NSNull(),
        ]
        return Data(
            SHA256.hash(
                data: try! JSONSerialization.data(
                    withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])))
    }
    public init(from decoder: Decoder) throws {
        let c = try weightObject(
            decoder, required: ["actionID", "kind", "measurementID"],
            optional: ["expectedRevision", "entry"])
        try self.init(
            actionID: c.decode(String.self, forKey: WeightKey("actionID")),
            kind: c.decode(BodyWeightAction.self, forKey: WeightKey("kind")),
            measurementID: c.decode(String.self, forKey: WeightKey("measurementID")),
            expectedRevision: c.decodeIfPresent(Int.self, forKey: WeightKey("expectedRevision")),
            entry: c.decodeIfPresent(BodyWeightEntry.self, forKey: WeightKey("entry")))
    }
}

public struct BodyWeightRevision: Codable, Equatable, Sendable {
    public let entry: BodyWeightEntry
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let actionID: String
    public let kind: BodyWeightAction
    public var isVoided: Bool { kind == .void }
}
public struct BodyWeightReceipt: Codable, Equatable, Sendable {
    public let measurementID: String
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let replay: Bool
}
public struct BodyWeightSnapshot: Codable, Equatable, Sendable {
    public let fromDay: String
    public let throughDay: String
    /// Current nonvoid readings by measured instant, then exact UTF-8 measurement ID.
    public let records: [BodyWeightRevision]
    /// Latest measured reading in this date range, not the latest arrival or correction.
    public var latest: BodyWeightRevision? { records.last }
    public let asOf: EvidenceInstant?
    public let asOfSequence: Int
}
