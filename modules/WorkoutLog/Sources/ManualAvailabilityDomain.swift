import CryptoKit
import Foundation

func availabilityError(_ message: String) -> WorkoutError {
    WorkoutError("invalid-availability", message)
}
func availabilityError(_ code: String, _ message: String) -> WorkoutError {
    WorkoutError(code, message)
}
func availabilityID(_ text: String) throws {
    guard !text.isEmpty, text.utf8.count <= 256,
        text == text.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw availabilityError(
            "Use a bounded stable ID without whitespace edges or control characters.")
    }
}
func availabilitySame(_ a: String, _ b: String) -> Bool { Data(a.utf8) == Data(b.utf8) }
func availabilityVersion(_ version: Int) throws {
    guard version > 0, version < 9_007_199_254_740_991 else {
        throw availabilityError("Use a positive exact revision that can be extended.")
    }
}
func availabilityBytes(_ object: Any) -> Data {
    try! JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
}
func availabilityDigest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

struct AvailabilityKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
func availabilityObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> KeyedDecodingContainer<AvailabilityKey>
{
    let c = try decoder.container(keyedBy: AvailabilityKey.self),
        keys = Set(c.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw availabilityError("The availability object has missing or unsupported fields.")
    }
    return c
}

enum ManualAvailabilityCalendar {
    static func validate(_ day: String) throws {
        guard day.utf8.count == 10,
            day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
        else {
            throw availabilityError("Use an explicit ISO local date.")
        }
        _ = try EvidenceInstant(day + "T00:00:00Z")
    }
    static func bounds(_ day: String, zone name: String) throws -> EvidenceWindow {
        try validate(day)
        guard name.utf8.count <= 96,
            TimeZone.knownTimeZoneIdentifiers.contains(name) || name == "UTC",
            let zone = TimeZone(identifier: name)
        else {
            throw availabilityError("Choose an explicit named timezone.")
        }
        var calendar = Calendar(identifier: .gregorian);
        calendar.locale = Locale(identifier: "en_US_POSIX"); calendar.timeZone = zone
        let parts = day.split(separator: "-").map { Int($0)! }
        guard
            let noon = calendar.date(
                from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        else { throw availabilityError("This local date is unsupported.") }
        let p = calendar.dateComponents([.year, .month, .day], from: noon)
        guard p.year == parts[0], p.month == parts[1], p.day == parts[2],
            let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: noon))
        else { throw availabilityError("The local date is skipped or unsupported.") }
        return try EvidenceWindow(
            start: EvidenceInstant(date: calendar.startOfDay(for: noon)).canonical,
            end: EvidenceInstant(date: next).canonical, timeZone: name)
    }
}

public struct ManualAvailabilityWindow: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let start: String
    public let end: String
    public let kinds: [TrainingKind]
    public init(id: String, start: String, end: String, kinds: [TrainingKind]) throws {
        try availabilityID(id)
        guard try EvidenceInstant(start) < EvidenceInstant(end), !kinds.isEmpty,
            Set(kinds).count == kinds.count
        else {
            throw availabilityError(
                "Confirm an ordered exact interval and distinct supported training kinds.")
        }
        self.id = id; self.start = start; self.end = end
        self.kinds = TrainingKind.allCases.filter { kinds.contains($0) }
    }
    public static func local(
        id: String, start: String, end: String, timeZone: String, kinds: [TrainingKind]
    ) throws -> Self {
        let low = try TrainingPlanner.resolveLocal(start, timeZone: timeZone),
            high = try TrainingPlanner.resolveLocal(end, timeZone: timeZone)
        return try Self(
            id: id, start: TrainingPlanner.utcTimestamp(low),
            end: TrainingPlanner.utcTimestamp(high), kinds: kinds)
    }
    var canonicalObject: [String: Any] {
        [
            "id": id, "start": try! EvidenceInstant(start).canonical,
            "end": try! EvidenceInstant(end).canonical, "kinds": kinds.map(\.rawValue),
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try availabilityObject(decoder, required: ["id", "start", "end", "kinds"])
        try self.init(
            id: c.decode(String.self, forKey: AvailabilityKey("id")),
            start: c.decode(String.self, forKey: AvailabilityKey("start")),
            end: c.decode(String.self, forKey: AvailabilityKey("end")),
            kinds: c.decode([TrainingKind].self, forKey: AvailabilityKey("kinds")))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        availabilitySame(lhs.id, rhs.id) && lhs.start == rhs.start && lhs.end == rhs.end
            && lhs.kinds == rhs.kinds
    }
}

public struct ManualAvailabilityDay: Codable, Equatable, Sendable {
    public let day: String
    public let timeZone: String
    /// An explicit empty array confirms no windows for this date; it is never inferred from deletion.
    public let windows: [ManualAvailabilityWindow]
    public init(day: String, timeZone: String, windows: [ManualAvailabilityWindow]) throws {
        let scope = try ManualAvailabilityCalendar.bounds(day, zone: timeZone)
        guard windows.count <= 18, Set(windows.map { Data($0.id.utf8) }).count == windows.count
        else {
            throw availabilityError("Use at most 18 windows with distinct stable IDs for a date.")
        }
        for window in windows {
            guard try EvidenceInstant(window.start) >= scope.start,
                try EvidenceInstant(window.end) <= scope.end
            else {
                throw availabilityError(
                    "availability-crosses-date",
                    "Split an overnight window at local midnight and confirm each date explicitly. No time was shifted or clipped."
                )
            }
        }
        self.day = day; self.timeZone = timeZone; self.windows = windows
    }
    var canonicalObject: [String: Any] {
        [
            "day": day, "timeZone": timeZone,
            "windows": windows.sorted { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }.map(
                \.canonicalObject),
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try availabilityObject(decoder, required: ["day", "timeZone", "windows"])
        try self.init(
            day: c.decode(String.self, forKey: AvailabilityKey("day")),
            timeZone: c.decode(String.self, forKey: AvailabilityKey("timeZone")),
            windows: c.decode([ManualAvailabilityWindow].self, forKey: AvailabilityKey("windows")))
    }
}

public enum ManualAvailabilityAction: String, Codable, Sendable { case confirm, correct, remove }
public struct ManualAvailabilityCommand: Codable, Sendable {
    public let actionID: String
    public let kind: ManualAvailabilityAction
    public let day: String
    public let expectedRevision: Int?
    public let report: ManualAvailabilityDay?
    private init(
        actionID: String, kind: ManualAvailabilityAction, day: String, expectedRevision: Int?,
        report: ManualAvailabilityDay?
    ) throws {
        try availabilityID(actionID); try ManualAvailabilityCalendar.validate(day)
        if let expectedRevision { try availabilityVersion(expectedRevision) }
        guard (kind == .confirm || expectedRevision != nil), (kind == .remove) == (report == nil),
            report == nil || report!.day == day
        else {
            throw availabilityError(
                "A correction/removal needs its current revision; confirmation details must match the immutable local date."
            )
        }
        self.actionID = actionID; self.kind = kind; self.day = day;
        self.expectedRevision = expectedRevision; self.report = report
    }
    public static func confirm(
        actionID: String, report: ManualAvailabilityDay, expectedRevision: Int? = nil
    ) throws -> Self {
        try Self(
            actionID: actionID, kind: .confirm, day: report.day, expectedRevision: expectedRevision,
            report: report)
    }
    public static func correct(
        actionID: String, report: ManualAvailabilityDay, expectedRevision: Int
    ) throws -> Self {
        try Self(
            actionID: actionID, kind: .correct, day: report.day, expectedRevision: expectedRevision,
            report: report)
    }
    public static func remove(actionID: String, day: String, expectedRevision: Int) throws -> Self {
        try Self(
            actionID: actionID, kind: .remove, day: day, expectedRevision: expectedRevision,
            report: nil)
    }
    var fingerprint: Data {
        availabilityDigest(
            availabilityBytes([
                "version": 1, "actionID": actionID, "kind": kind.rawValue, "day": day,
                "expectedRevision": expectedRevision as Any? ?? NSNull(),
                "report": report?.canonicalObject as Any? ?? NSNull(),
            ]))
    }
    public init(from decoder: Decoder) throws {
        let pre = try decoder.container(keyedBy: AvailabilityKey.self)
        let kind = try pre.decode(ManualAvailabilityAction.self, forKey: AvailabilityKey("kind"))
        let c = try availabilityObject(
            decoder,
            required: kind == .remove
                ? ["actionID", "kind", "day", "expectedRevision"]
                : kind == .correct
                    ? ["actionID", "kind", "report", "expectedRevision"]
                    : ["actionID", "kind", "report"],
            optional: kind == .confirm ? ["expectedRevision"] : [])
        let report =
            kind == .remove
            ? nil : try c.decode(ManualAvailabilityDay.self, forKey: AvailabilityKey("report"))
        try self.init(
            actionID: c.decode(String.self, forKey: AvailabilityKey("actionID")), kind: kind,
            day: kind == .remove
                ? c.decode(String.self, forKey: AvailabilityKey("day")) : report!.day,
            expectedRevision: c.decodeIfPresent(
                Int.self, forKey: AvailabilityKey("expectedRevision")), report: report)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AvailabilityKey.self)
        try c.encode(actionID, forKey: AvailabilityKey("actionID"));
        try c.encode(kind, forKey: AvailabilityKey("kind"))
        if kind == .remove {
            try c.encode(day, forKey: AvailabilityKey("day"))
        } else {
            try c.encode(report!, forKey: AvailabilityKey("report"))
        }
        if let expectedRevision {
            try c.encode(expectedRevision, forKey: AvailabilityKey("expectedRevision"))
        }
    }
}

public struct ManualAvailabilityRevision: Codable, Equatable, Sendable {
    public let report: ManualAvailabilityDay
    public let revision: Int
    public let sequence: Int
    public let actionID: String
    public let kind: ManualAvailabilityAction
    public let recordedAt: EvidenceInstant
    public var isRemoved: Bool { kind == .remove }
}
public struct ManualAvailabilityReceipt: Codable, Equatable, Sendable {
    public let day: String
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let replay: Bool
}
public struct ManualAvailabilityDayState: Codable, Equatable, Sendable {
    public let day: String
    public let timeZone: String
    public let latestRevision: ManualAvailabilityRevision?
    public var report: ManualAvailabilityDay? {
        latestRevision?.isRemoved == false ? latestRevision?.report : nil
    }
    public var isConfirmed: Bool { report != nil }
    public var isExplicitlyEmpty: Bool { report?.windows.isEmpty == true }
}
public struct ManualAvailabilityWeek: Codable, Equatable, Sendable {
    public let week: RollingTrainingWeek
    public let days: [ManualAvailabilityDayState]
    public let confirmations: [ConfirmedTrainingWindow]
    public let asOf: EvidenceInstant?
    public let asOfSequence: Int
}
