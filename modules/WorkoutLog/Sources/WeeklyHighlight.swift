import Foundation

public struct WeeklyHighlightReference: Codable, Equatable, Sendable {
    public let id: String
    public let day: String
    public let revision: Int?

    public init(id: String, day: String, revision: Int? = nil) {
        self.id = id
        self.day = day
        self.revision = revision
    }
}

public struct WeeklyHighlight: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case pendingWorkouts
        case elapsedUnlinkedPlans
        case missingWorkoutDuration
        case missingDiaryMornings
    }

    public let kind: Kind
    public let evidence: [WeeklyHighlightReference]
    public var id: String { kind.rawValue }
    public var count: Int { evidence.count }

    public init(kind: Kind, evidence: [WeeklyHighlightReference]) {
        self.kind = kind
        self.evidence = evidence
    }
}

public enum WeeklyHighlightValidationError: String, Error, Sendable {
    case invalidIdentifier
    case invalidDay
    case invalidRevision
    case conflictingReference
}

/// Selects factual workflow reminders supplied by an independently scoped projection.
/// IDs alone cannot prove eligibility, source availability, or historical completeness.
public enum WeeklyHighlightPolicy {
    private enum Domain: String { case workout, plan, diary }

    private static func domain(_ kind: WeeklyHighlight.Kind) -> Domain {
        switch kind {
        case .pendingWorkouts, .missingWorkoutDuration: return .workout
        case .elapsedUnlinkedPlans: return .plan
        case .missingDiaryMornings: return .diary
        }
    }

    private static func priority(_ kind: WeeklyHighlight.Kind) -> Int {
        switch kind {
        case .pendingWorkouts: return 0
        case .elapsedUnlinkedPlans: return 1
        case .missingWorkoutDuration: return 2
        case .missingDiaryMornings: return 3
        }
    }

    private static func validDay(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
            bytes.enumerated().allSatisfy({ index, byte in
                index == 4 || index == 7 || (48...57).contains(byte)
            }), let year = Int(value.prefix(4)), year >= 1,
            let month = Int(value.dropFirst(5).prefix(2)), (1...12).contains(month),
            let day = Int(value.suffix(2))
        else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[month - 1]).contains(day)
    }

    private static func normalized(_ candidates: [WeeklyHighlight]) throws -> [WeeklyHighlight] {
        // Source identifiers are opaque bytes. Swift String equality treats canonically
        // equivalent Unicode spellings as equal, which must not make input order pick
        // a different provenance spelling or silently merge distinct source IDs.
        var groups: [WeeklyHighlight.Kind: [Data: WeeklyHighlightReference]] = [:]
        for candidate in candidates {
            for reference in candidate.evidence {
                guard !reference.id.isEmpty, reference.id.utf8.count <= 256,
                    reference.id == reference.id.trimmingCharacters(in: .whitespacesAndNewlines),
                    !reference.id.unicodeScalars.contains(where: {
                        CharacterSet.controlCharacters.contains($0)
                    })
                else { throw WeeklyHighlightValidationError.invalidIdentifier }
                guard validDay(reference.day) else {
                    throw WeeklyHighlightValidationError.invalidDay
                }
                if let revision = reference.revision, revision < 1 {
                    throw WeeklyHighlightValidationError.invalidRevision
                }
                let identity = Data(reference.id.utf8)
                if let prior = groups[candidate.kind]?[identity], prior != reference {
                    throw WeeklyHighlightValidationError.conflictingReference
                }
                groups[candidate.kind, default: [:]][identity] = reference
            }
        }
        return groups.map { kind, references in
            WeeklyHighlight(
                kind: kind,
                evidence: references.values.sorted {
                    if $0.day != $1.day { return $0.day < $1.day }
                    return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
                })
        }.sorted { priority($0.kind) < priority($1.kind) }
    }

    /// Shared truth gates and ordering make this a fair fixed-priority comparator.
    public static func fixedPriorityBaseline(_ candidates: [WeeklyHighlight]) throws
        -> [WeeklyHighlight]
    {
        Array(try normalized(candidates).prefix(2))
    }

    /// The first reminder preserves fixed priority. The second favors another source
    /// domain, then disjoint evidence in the same domain. No eligible input means [].
    /// Counts and energy ratings never form a cross-domain score.
    public static func select(_ candidates: [WeeklyHighlight]) throws -> [WeeklyHighlight] {
        let ordered = try normalized(candidates)
        guard let first = ordered.first else { return [] }
        let remaining = Array(ordered.dropFirst())
        if let second = remaining.first(where: { domain($0.kind) != domain(first.kind) }) {
            return [first, second]
        }
        let firstIDs = Set(first.evidence.map { Data($0.id.utf8) })
        if let second = remaining.first(where: {
            Set($0.evidence.map { Data($0.id.utf8) }).isDisjoint(with: firstIDs)
        }) {
            return [first, second]
        }
        return [first]
    }
}
