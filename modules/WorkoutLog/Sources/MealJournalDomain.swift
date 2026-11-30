import CryptoKit
import Foundation

public enum MealSlot: String, CaseIterable, Codable, Sendable {
    case breakfast, lunch, dinner, snack, other
}
public enum MealAction: String, Codable, Sendable {
    case record, correct, repeatEntry = "repeat", remove
}

func mealSame(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
func mealIdentity(_ value: String) throws {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 256,
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
        throw WorkoutError("meal-identity", "Use a bounded stable meal or action identity.")
    }
}
private struct MealKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func object(_ decoder: Decoder, _ keys: Set<String>) throws -> KeyedDecodingContainer<
    MealKey
> {
    let c = try decoder.container(keyedBy: MealKey.self)
    guard Set(c.allKeys.map(\.stringValue)) == keys else {
        throw WorkoutError("meal-format", "The meal object has unsupported or missing fields.")
    }
    return c
}

public struct MealEntry: Codable, Equatable, Sendable {
    public let text: String
    public let slot: MealSlot
    public let occurredAt: String
    public let timeZone: String

    public init(text: String, slot: MealSlot, occurredAt: String, timeZone: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= 4096, !text.contains("\0")
        else {
            throw WorkoutError("meal-text", "Enter a meal description of at most 4096 UTF-8 bytes.")
        }
        guard timeZone.utf8.count <= 96,
            Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"]).contains(timeZone),
            let zone = TimeZone(identifier: timeZone)
        else {
            throw WorkoutError("meal-zone", "Choose an explicit named timezone.")
        }
        let instant = try EvidenceInstant(occurredAt)
        let whole = try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z")
        if !occurredAt.hasSuffix("Z") {
            let tail = String(occurredAt.suffix(6))
            let hours = Int(tail.dropFirst().prefix(2))!, minutes = Int(tail.suffix(2))!
            let offset = (tail.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60)
            guard offset == zone.secondsFromGMT(for: whole.date) else {
                throw WorkoutError(
                    "meal-offset", "The entered offset does not match this named timezone.")
            }
        }
        self.text = text; self.slot = slot; self.occurredAt = occurredAt; self.timeZone = timeZone
    }
    public var occurredAtUTC: String { try! EvidenceInstant(occurredAt).canonical }
    public var localDay: String {
        let whole = try! EvidenceInstant(String(occurredAtUTC.prefix(19)) + "Z")
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: timeZone)!
        let c = calendar.dateComponents([.year, .month, .day], from: whole.date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public init(from decoder: Decoder) throws {
        let c = try object(decoder, ["text", "slot", "occurredAt", "timeZone"])
        try self.init(
            text: c.decode(String.self, forKey: MealKey("text")),
            slot: c.decode(MealSlot.self, forKey: MealKey("slot")),
            occurredAt: c.decode(String.self, forKey: MealKey("occurredAt")),
            timeZone: c.decode(String.self, forKey: MealKey("timeZone")))
    }
    public static func == (a: Self, b: Self) -> Bool {
        mealSame(a.text, b.text) && a.slot == b.slot && mealSame(a.occurredAt, b.occurredAt)
            && mealSame(a.timeZone, b.timeZone)
    }
}

public struct MealRepeatLineage: Codable, Equatable, Sendable {
    public let sourceEntryID: String
    public let sourceRevision: Int
    public init(sourceEntryID: String, sourceRevision: Int) throws {
        try mealIdentity(sourceEntryID)
        guard sourceRevision > 0 else {
            throw WorkoutError("meal-revision", "A repeated meal needs an exact source revision.")
        }
        self.sourceEntryID = sourceEntryID; self.sourceRevision = sourceRevision
    }
    public init(from decoder: Decoder) throws {
        let c = try object(decoder, ["sourceEntryID", "sourceRevision"])
        try self.init(
            sourceEntryID: c.decode(String.self, forKey: MealKey("sourceEntryID")),
            sourceRevision: c.decode(Int.self, forKey: MealKey("sourceRevision")))
    }
    public static func == (a: Self, b: Self) -> Bool {
        mealSame(a.sourceEntryID, b.sourceEntryID) && a.sourceRevision == b.sourceRevision
    }
}

public struct MealCommand: Codable, Sendable {
    public let actionID: String
    public let entryID: String
    public let kind: MealAction
    public let expectedRevision: Int?
    public let entry: MealEntry?
    public let source: MealRepeatLineage?
    public let repeatedSlot: MealSlot?
    public let repeatedAt: String?
    public let repeatedZone: String?

    private init(
        actionID: String, entryID: String, kind: MealAction, expectedRevision: Int? = nil,
        entry: MealEntry? = nil, source: MealRepeatLineage? = nil,
        slot: MealSlot? = nil, at: String? = nil, zone: String? = nil
    ) throws {
        try mealIdentity(actionID); try mealIdentity(entryID)
        if let expectedRevision, !(1..<9_007_199_254_740_991).contains(expectedRevision) {
            throw WorkoutError("meal-revision", "A mutation needs its current exact revision.")
        }
        self.actionID = actionID; self.entryID = entryID; self.kind = kind;
        self.expectedRevision = expectedRevision
        self.entry = entry; self.source = source; self.repeatedSlot = slot; self.repeatedAt = at;
        self.repeatedZone = zone
    }
    public static func record(actionID: String, entryID: String, entry: MealEntry) throws -> Self {
        try Self(actionID: actionID, entryID: entryID, kind: .record, entry: entry)
    }
    public static func correct(
        actionID: String, entryID: String, expectedRevision: Int, entry: MealEntry
    ) throws -> Self {
        try Self(
            actionID: actionID, entryID: entryID, kind: .correct,
            expectedRevision: expectedRevision, entry: entry)
    }
    public static func repeatEntry(
        actionID: String, entryID: String, sourceEntryID: String, sourceRevision: Int,
        slot: MealSlot, occurredAt: String, timeZone: String
    ) throws -> Self {
        guard !mealSame(entryID, sourceEntryID) else {
            throw WorkoutError("meal-repeat-self", "Reuse creates a new meal identity.")
        }
        _ = try MealEntry(
            text: "validation", slot: slot, occurredAt: occurredAt, timeZone: timeZone)
        return try Self(
            actionID: actionID, entryID: entryID, kind: .repeatEntry,
            source: MealRepeatLineage(sourceEntryID: sourceEntryID, sourceRevision: sourceRevision),
            slot: slot, at: occurredAt, zone: timeZone)
    }
    public static func remove(actionID: String, entryID: String, expectedRevision: Int) throws
        -> Self
    {
        try Self(
            actionID: actionID, entryID: entryID, kind: .remove, expectedRevision: expectedRevision)
    }
    public init(from decoder: Decoder) throws {
        let preliminary = try decoder.container(keyedBy: MealKey.self)
        let kind = try preliminary.decode(MealAction.self, forKey: MealKey("kind"))
        var keys: Set<String> = ["actionID", "entryID", "kind"]
        switch kind {
        case .record: keys.insert("entry")
        case .correct: keys.formUnion(["entry", "expectedRevision"])
        case .remove: keys.insert("expectedRevision")
        case .repeatEntry: keys.formUnion(["source", "repeatedSlot", "repeatedAt", "repeatedZone"])
        }
        let c = try object(decoder, keys)
        let action = try c.decode(String.self, forKey: MealKey("actionID"))
        let id = try c.decode(String.self, forKey: MealKey("entryID"))
        switch kind {
        case .record:
            self = try .record(
                actionID: action, entryID: id,
                entry: c.decode(MealEntry.self, forKey: MealKey("entry")))
        case .correct:
            self = try .correct(
                actionID: action, entryID: id,
                expectedRevision: c.decode(Int.self, forKey: MealKey("expectedRevision")),
                entry: c.decode(MealEntry.self, forKey: MealKey("entry")))
        case .remove:
            self = try .remove(
                actionID: action, entryID: id,
                expectedRevision: c.decode(Int.self, forKey: MealKey("expectedRevision")))
        case .repeatEntry:
            let source = try c.decode(MealRepeatLineage.self, forKey: MealKey("source"))
            self = try .repeatEntry(
                actionID: action, entryID: id, sourceEntryID: source.sourceEntryID,
                sourceRevision: source.sourceRevision,
                slot: c.decode(MealSlot.self, forKey: MealKey("repeatedSlot")),
                occurredAt: c.decode(String.self, forKey: MealKey("repeatedAt")),
                timeZone: c.decode(String.self, forKey: MealKey("repeatedZone")))
        }
    }
    var fingerprint: Data { Data(SHA256.hash(data: try! Self.encoder.encode(self))) }
    static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e
    }
}

public struct MealReceipt: Codable, Sendable, Equatable {
    public let entryID: String
    public let revision: Int
    public let sequence: Int
    public let recordedAt: EvidenceInstant
    public let replay: Bool
    public static func == (a: Self, b: Self) -> Bool {
        mealSame(a.entryID, b.entryID) && a.revision == b.revision && a.sequence == b.sequence
            && a.recordedAt == b.recordedAt && a.replay == b.replay
    }
}
public struct MealRevision: Sendable {
    public let id: String
    public let revision: Int
    public let sequence: Int
    public let kind: MealAction
    public let entry: MealEntry?
    public let lineage: MealRepeatLineage?
    public let recordedAt: EvidenceInstant
    public let actionID: String
    public var isRemoved: Bool { kind == .remove }
}
public struct MealFrequentEntry: Sendable {
    public let source: MealRevision
    public let useCount: Int
}
