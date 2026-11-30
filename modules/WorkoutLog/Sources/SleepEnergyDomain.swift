import CryptoKit
import Foundation

private struct DiaryKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func diaryObject(_ decoder: Decoder, required: Set<String>, optional: Set<String> = [])
    throws -> KeyedDecodingContainer<DiaryKey>
{
    let c = try decoder.container(keyedBy: DiaryKey.self)
    let keys = Set(c.allKeys.map(\.stringValue))
    guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw WorkoutError("invalid-diary", "The diary object has missing or unsupported fields.")
    }
    return c
}

/// Calendar operations concern local dates only. EvidenceInstant retains physical endpoint precision.
enum SleepEnergyCalendar {
    private static let knownZones = Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"])
    static func zone(_ name: String) throws -> TimeZone {
        guard name.utf8.count <= 96, knownZones.contains(name),
            let zone = TimeZone(identifier: name)
        else {
            throw WorkoutError(
                "invalid-diary-zone", "Choose an explicit named timezone for the morning report.")
        }
        return zone
    }
    static func day(_ text: String) throws -> Date {
        guard text.utf8.count == 10,
            text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
        else {
            throw WorkoutError("invalid-diary-day", "The morning day must be an ISO calendar date.")
        }
        return try EvidenceInstant(text + "T00:00:00Z").date
    }
    static func dayString(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    static func nextDay(_ day: String, adding days: Int = 1) throws -> String {
        let date = try self.day(day)
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let next = calendar.date(byAdding: .day, value: days, to: date) else {
            throw WorkoutError(
                "invalid-diary-day", "The morning day is outside the supported calendar.")
        }
        let result = dayString(next, zone: calendar.timeZone)
        _ = try self.day(result)
        return result
    }
    static func start(of day: String, timeZone: String) throws -> EvidenceInstant {
        _ = try self.day(day)
        let zone = try self.zone(timeZone)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let parts = day.split(separator: "-").map { Int($0)! }
        let requested = DateComponents(
            calendar: calendar, timeZone: zone, year: parts[0], month: parts[1], day: parts[2],
            hour: 0)
        guard let value = calendar.date(from: requested), dayString(value, zone: zone) == day else {
            throw WorkoutError(
                "invalid-diary-day",
                "This local calendar day does not exist in the selected timezone.")
        }
        return try EvidenceInstant(date: calendar.startOfDay(for: value))
    }
    static func previousLocalDay(_ day: String, timeZone: String) throws -> String {
        let first = try start(of: day, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try zone(timeZone)
        guard let previous = calendar.date(byAdding: .day, value: -1, to: first.date) else {
            throw WorkoutError(
                "invalid-diary-day", "The preceding day is outside the supported calendar.")
        }
        let components = calendar.dateComponents([.era, .year], from: previous)
        guard components.era == 1, (components.year ?? 0) >= 1 else {
            throw WorkoutError(
                "invalid-diary-day", "The preceding day is outside the supported calendar.")
        }
        return dayString(previous, zone: calendar.timeZone)
    }
    static func endpoint(_ text: String, timeZone: String) throws -> EvidenceInstant {
        let instant = try EvidenceInstant(text)
        let zone = try self.zone(timeZone)
        // Zone transitions occur at whole seconds. Looking up the represented whole
        // second prevents Double rounding a subsecond endpoint across a DST boundary.
        let whole = try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z")
        let offset: Int
        if text.hasSuffix("Z") {
            offset = 0
        } else {
            let suffix = String(text.suffix(6))
            let hours = Int(suffix.dropFirst().prefix(2))!, minutes = Int(suffix.suffix(2))!
            offset = (suffix.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60)
        }
        guard zone.secondsFromGMT(for: whole.date) == offset,
            dayString(whole.date, zone: zone) == String(text.prefix(10))
        else {
            throw WorkoutError(
                "invalid-diary-offset",
                "The entered offset or local date does not match the named timezone at that instant."
            )
        }
        return instant
    }
    static func exactWindowSeconds(start: EvidenceInstant, end: EvidenceInstant) -> String {
        let startWhole = try! EvidenceInstant(String(start.canonical.prefix(19)) + "Z")
        let endWhole = try! EvidenceInstant(String(end.canonical.prefix(19)) + "Z")
        let whole = Decimal(Int64(endWhole.date.timeIntervalSince(startWhole.date)))
        func fraction(_ instant: EvidenceInstant) -> Decimal {
            let tail = instant.canonical.dropFirst(20).dropLast()
            return Decimal(string: "0." + tail, locale: Locale(identifier: "en_US_POSIX"))!
        }
        let value = whole + fraction(end) - fraction(start)
        return NSDecimalNumber(decimal: value).stringValue
    }
}

public struct SleepEnergyEntry: Codable, Equatable, Sendable {
    public let morningDay: String
    public let timeZone: String
    public let energy: Int
    /// Owner estimates, not observed sleep. Either endpoint can remain missing.
    public let estimatedBedtime: String?
    public let estimatedWakeTime: String?

    public init(
        morningDay: String, timeZone: String, energy: Int,
        estimatedBedtime: String? = nil, estimatedWakeTime: String? = nil
    ) throws {
        _ = try SleepEnergyCalendar.start(of: morningDay, timeZone: timeZone)
        guard (1...5).contains(energy) else {
            throw WorkoutError(
                "invalid-diary-energy", "Choose a morning energy rating from 1 through 5.")
        }
        let bed = try estimatedBedtime.map {
            try SleepEnergyCalendar.endpoint($0, timeZone: timeZone)
        }
        let wake = try estimatedWakeTime.map {
            try SleepEnergyCalendar.endpoint($0, timeZone: timeZone)
        }
        if let estimatedBedtime {
            let day = String(estimatedBedtime.prefix(10))
            if day != morningDay {
                let previous = try SleepEnergyCalendar.previousLocalDay(
                    morningDay, timeZone: timeZone)
                guard day == previous else {
                    throw WorkoutError(
                        "invalid-diary-bedtime",
                        "Estimated bedtime must belong to the morning date or its preceding local day."
                    )
                }
            }
        }
        if let estimatedWakeTime, String(estimatedWakeTime.prefix(10)) != morningDay {
            throw WorkoutError(
                "invalid-diary-wake",
                "Estimated wake time must belong to this report's local morning date.")
        }
        if let bed, let wake, bed >= wake {
            throw WorkoutError(
                "invalid-diary-order",
                "Estimated bedtime must physically precede estimated wake time.")
        }
        self.morningDay = morningDay; self.timeZone = timeZone; self.energy = energy
        self.estimatedBedtime = estimatedBedtime; self.estimatedWakeTime = estimatedWakeTime
    }

    /// An estimated bed-to-wake interval only; never an assertion of time asleep.
    public var estimatedWindowSeconds: String? {
        guard let estimatedBedtime, let estimatedWakeTime else { return nil }
        return SleepEnergyCalendar.exactWindowSeconds(
            start: try! EvidenceInstant(estimatedBedtime),
            end: try! EvidenceInstant(estimatedWakeTime))
    }
    var canonicalObject: [String: Any] {
        [
            "morningDay": morningDay, "timeZone": timeZone, "energy": energy,
            "estimatedBedtime": estimatedBedtime.map { try! EvidenceInstant($0).canonical } as Any?
                ?? NSNull(),
            "estimatedWakeTime": estimatedWakeTime.map { try! EvidenceInstant($0).canonical }
                as Any? ?? NSNull(),
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try diaryObject(
            decoder, required: ["morningDay", "timeZone", "energy"],
            optional: ["estimatedBedtime", "estimatedWakeTime"])
        try self.init(
            morningDay: c.decode(String.self, forKey: DiaryKey("morningDay")),
            timeZone: c.decode(String.self, forKey: DiaryKey("timeZone")),
            energy: c.decode(Int.self, forKey: DiaryKey("energy")),
            estimatedBedtime: c.decodeIfPresent(String.self, forKey: DiaryKey("estimatedBedtime")),
            estimatedWakeTime: c.decodeIfPresent(String.self, forKey: DiaryKey("estimatedWakeTime"))
        )
    }
}

public enum SleepEnergyAction: String, Codable, Sendable { case record, correct }
public struct SleepEnergyCommand: Codable, Sendable {
    public let actionID: String
    public let kind: SleepEnergyAction
    public let morningDay: String
    public let expectedRevision: Int?
    public let entry: SleepEnergyEntry
    private init(
        actionID: String, kind: SleepEnergyAction, morningDay: String, expectedRevision: Int?,
        entry: SleepEnergyEntry
    ) throws {
        guard !actionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            actionID.utf8.count <= 512, !actionID.contains("\0"), morningDay == entry.morningDay
        else {
            throw WorkoutError(
                "invalid-diary-command",
                "The diary action needs a stable identity and the original morning date.")
        }
        if kind == .correct {
            guard let expectedRevision, expectedRevision > 0,
                expectedRevision < 9_007_199_254_740_991
            else {
                throw WorkoutError(
                    "invalid-diary-command", "A correction needs the current exact revision number."
                )
            }
        } else if expectedRevision != nil {
            throw WorkoutError(
                "invalid-diary-command", "A first report cannot name a prior revision.")
        }
        self.actionID = actionID; self.kind = kind; self.morningDay = morningDay
        self.expectedRevision = expectedRevision; self.entry = entry
    }
    public static func record(actionID: String, entry: SleepEnergyEntry) throws -> Self {
        try Self(
            actionID: actionID, kind: .record, morningDay: entry.morningDay, expectedRevision: nil,
            entry: entry)
    }
    public static func correct(
        actionID: String, morningDay: String, expectedRevision: Int, entry: SleepEnergyEntry
    ) throws -> Self {
        try Self(
            actionID: actionID, kind: .correct, morningDay: morningDay,
            expectedRevision: expectedRevision, entry: entry)
    }
    var fingerprint: Data {
        let object: [String: Any] = [
            "actionID": actionID, "kind": kind.rawValue, "morningDay": morningDay,
            "expectedRevision": expectedRevision as Any? ?? NSNull(),
            "entry": entry.canonicalObject,
        ]
        return Data(
            SHA256.hash(
                data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])))
    }
    public init(from decoder: Decoder) throws {
        let c = try diaryObject(
            decoder, required: ["actionID", "kind", "morningDay", "entry"],
            optional: ["expectedRevision"])
        try self.init(
            actionID: c.decode(String.self, forKey: DiaryKey("actionID")),
            kind: c.decode(SleepEnergyAction.self, forKey: DiaryKey("kind")),
            morningDay: c.decode(String.self, forKey: DiaryKey("morningDay")),
            expectedRevision: c.decodeIfPresent(Int.self, forKey: DiaryKey("expectedRevision")),
            entry: c.decode(SleepEnergyEntry.self, forKey: DiaryKey("entry")))
    }
}

public struct SleepEnergyRevision: Codable, Equatable, Sendable {
    public let entry: SleepEnergyEntry
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let actionID: String
    public let kind: SleepEnergyAction
}
public struct SleepEnergyReceipt: Codable, Equatable, Sendable {
    public let morningDay: String
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let replay: Bool
}
public struct SleepEnergyDay: Codable, Equatable, Sendable {
    public let morningDay: String
    public let record: SleepEnergyRevision?
}
public struct SleepEnergyWeek: Codable, Equatable, Sendable {
    public let startDay: String
    public let rows: [SleepEnergyDay]
    public let asOf: EvidenceInstant?
    public let asOfSequence: Int
}
