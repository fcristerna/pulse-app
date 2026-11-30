import CryptoKit
import Foundation

private func photoError(_ code: String, _ message: String) -> WorkoutError {
    WorkoutError(code, message)
}
private func photoEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}

public enum SamplePhotoPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case meal, progress
    public var id: String { rawValue }
    public var title: String { self == .meal ? "Meal" : "Progress" }
    public var attachmentPurpose: SealedAttachmentPurpose {
        self == .meal ? .mealPhotoThumbnail : .progressPhotoThumbnail
    }
    /// Two generated 64 × 64 abstract PNG fixtures. These are not owner photographs.
    public var generatedPNG: Data {
        let text =
            self == .meal
            ? "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAc0lEQVR42u3aMQ0AIAwAwWrCFXIqlIRgAAR0YmLghjdw88dcY/9cAAAAAAAAAAAAAAAAAAAAAACua9mfBgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwSAAAAAAAAAAAAAAAAAAAAAAASgebRVcr5Tf+OgAAAABJRU5ErkJggg=="
            : "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAA40lEQVR42u3ayw2DMBAA0SkxRaS1lBcpSgNEHJByBfzZXc/BBcwTAmwvn+97W3khgAACCCCAAAIIIMCk9Xi+1gXY44+1HMB//EwEosTPQiBS/AwEosWPRiBi/EgEosaPQiBy/AgEosf3RiBDfE8EssT3QiBTfA8EssW3RiBjfEsEssa3QiBzfAsEssffRaBC/B0EqsRfRaBS/BUEqsWfRaBi/BkEnwDfAX4F/A/wT9C9gLtBzwM8EfJM0FNh7wW8GfJu0Nth5wOcEHFGyCkx5wSdFHVW2GlxAQQQQAABBBBggfUDU4obTP08CDoAAAAASUVORK5CYII="
        return Data(base64Encoded: text)!
    }
}

/// An exact reference only. It does not create or verify a meal/body-weight entity.
public struct SamplePhotoParentReference: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case meal, bodyWeight }
    public let kind: Kind
    public let id: String
    public let revision: Int
    public init(kind: Kind, id: String, revision: Int) throws {
        guard !id.isEmpty, id.utf8.count <= 256,
            !id.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
            (1...1_000_000).contains(revision)
        else {
            throw photoError(
                "photo-parent", "Use an exact saved parent ID and positive bounded revision.")
        }
        self.kind = kind
        self.id = id
        self.revision = revision
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.refersToSameEntry(as: rhs)
    }
    func refersToSameEntry(as reference: Self) -> Bool {
        kind == reference.kind && id.utf8.elementsEqual(reference.id.utf8)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            kind: c.decode(Kind.self, forKey: .kind), id: c.decode(String.self, forKey: .id),
            revision: c.decode(Int.self, forKey: .revision))
    }
}

/// Canonical typed content lives entirely inside one encrypted coordinator payload.
/// The local day is user-selected; no capture/physiological observation time is invented.
public struct SamplePhotoEnvelope: Codable, Equatable, Sendable {
    public let version: Int
    public let objectID: UUID
    public let purpose: SamplePhotoPurpose
    public let localDay: String
    public let timeZone: String
    public let parent: SamplePhotoParentReference?
    public let png: Data

    public init(
        objectID: UUID, purpose: SamplePhotoPurpose, localDay: String, timeZone: String,
        parent: SamplePhotoParentReference? = nil
    ) throws {
        _ = try Self.localNoon(day: localDay, zone: timeZone)
        if let parent {
            let expected: SamplePhotoParentReference.Kind = purpose == .meal ? .meal : .bodyWeight
            guard parent.kind == expected else {
                throw photoError(
                    "photo-parent-purpose", "The parent type must match this photo purpose.")
            }
        }
        version = 1
        self.objectID = objectID
        self.purpose = purpose
        self.localDay = localDay
        self.timeZone = timeZone
        self.parent = parent
        png = purpose.generatedPNG
    }

    public var canonicalData: Data { get throws { try photoEncoder().encode(self) } }
    public static func decode(_ data: Data, objectID: UUID, purpose: SealedAttachmentPurpose) throws
        -> Self
    {
        guard data.count <= 4096 else {
            throw photoError("photo-envelope-bound", "The generated envelope is too large.")
        }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.objectID == objectID, value.purpose.attachmentPurpose == purpose,
            try value.canonicalData == data
        else {
            throw photoError(
                "photo-envelope-identity",
                "The photo content does not match this canonical journal object.")
        }
        return value
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) == 1 else {
            throw photoError("photo-version", "Unsupported sample photo version.")
        }
        try self.init(
            objectID: c.decode(UUID.self, forKey: .objectID),
            purpose: c.decode(SamplePhotoPurpose.self, forKey: .purpose),
            localDay: c.decode(String.self, forKey: .localDay),
            timeZone: c.decode(String.self, forKey: .timeZone),
            parent: c.decodeIfPresent(SamplePhotoParentReference.self, forKey: .parent))
        guard try c.decode(Data.self, forKey: .png) == png else {
            throw photoError(
                "photo-not-generated", "This overlay accepts only the generated PNG fixture.")
        }
    }
    public static func localNoon(day: String, zone: String) throws -> Date {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2,
            parts[2].count == 2,
            day.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
            let year = Int(parts[0]), let month = Int(parts[1]), let date = Int(parts[2]),
            (2000...2099).contains(year),
            TimeZone.knownTimeZoneIdentifiers.contains(zone),
            let timeZone = TimeZone(identifier: zone)
        else {
            throw photoError(
                "photo-day", "Choose a valid 2000–2099 calendar day and named time zone.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard
            let value = calendar.date(
                from: DateComponents(year: year, month: month, day: date, hour: 12)),
            calendar.dateComponents([.year, .month, .day, .hour], from: value)
                == DateComponents(year: year, month: month, day: date, hour: 12)
        else {
            throw photoError(
                "photo-day", "This local day is invalid or does not exist in the selected zone.")
        }
        return value
    }
    public static func localDay(for date: Date, zone: String) throws -> String {
        guard let timeZone = TimeZone(identifier: zone),
            TimeZone.knownTimeZoneIdentifiers.contains(zone)
        else {
            throw photoError("photo-zone", "Use a named time zone.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

/// Deliberately public, embedded demonstration keys. They provide NO owner key secrecy.
public enum SamplePhotoDemoKeyProvider {
    public static let label = "Demo keys embedded in this app — generated images only."
    public static let namespace = "pulse-generated-photo-journal-demo-v1"
    public static func journalKey() -> SymmetricKey {
        SymmetricKey(data: Data(repeating: 0x39, count: 32))
    }
    public static func objectKey() -> SymmetricKey {
        SymmetricKey(data: Data(repeating: 0x84, count: 32))
    }
    public static func directory(under sampleRoot: URL) throws -> URL {
        guard sampleRoot.isFileURL, sampleRoot.path.hasPrefix("/"),
            !sampleRoot.pathComponents.contains("..")
        else {
            throw photoError("photo-directory", "Inject a local dedicated sample root.")
        }
        return sampleRoot.appendingPathComponent("PulseGeneratedPhotoJournal-v1", isDirectory: true)
    }
}
