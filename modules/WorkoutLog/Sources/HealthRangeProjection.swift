import Foundation

public enum HealthRangePeriod: String, Codable, CaseIterable, Sendable {
    case days7, days30, days90, days365
    public var days: Int {
        switch self {
        case .days7: 7
        case .days30: 30
        case .days90: 90
        case .days365: 365
        }
    }
}

public struct HealthRangeSelection: Codable, Equatable, Sendable {
    public let period: HealthRangePeriod
    public let endingBefore: String
    public let window: EvidenceWindow

    public init(period: HealthRangePeriod, endingBefore: String, timeZone: String) throws {
        guard let zone = TimeZone(identifier: timeZone), timeZone.utf8.count <= 96 else {
            throw WorkoutError("range-zone", "Choose a named time zone.")
        }
        let bytes = Array(endingBefore.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
            bytes.enumerated().allSatisfy({ index, byte in
                index == 4 || index == 7 || (48...57).contains(byte)
            }),
            let year = Int(endingBefore.prefix(4)), year > 0,
            let month = Int(endingBefore.dropFirst(5).prefix(2)),
            let day = Int(endingBefore.suffix(2))
        else {
            throw WorkoutError("range-day", "The exclusive ending day must be an ISO date.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard
            let requested = calendar.date(
                from: DateComponents(year: year, month: month, day: day, hour: 12)),
            calendar.component(.year, from: requested) == year,
            calendar.component(.month, from: requested) == month,
            calendar.component(.day, from: requested) == day,
            let earlier = calendar.date(byAdding: .day, value: -period.days, to: requested)
        else {
            throw WorkoutError("range-day", "The selected calendar date does not exist.")
        }
        // startOfDay uses the first valid instant of each named local date.
        let end = try EvidenceInstant(date: calendar.startOfDay(for: requested))
        let start = try EvidenceInstant(date: calendar.startOfDay(for: earlier))
        self.period = period
        self.endingBefore = endingBefore
        window = try EvidenceWindow(start: start.canonical, end: end.canonical, timeZone: timeZone)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        let supplied = try object.decode(EvidenceWindow.self, forKey: .window)
        try self.init(
            period: object.decode(HealthRangePeriod.self, forKey: .period),
            endingBefore: object.decode(String.self, forKey: .endingBefore),
            timeZone: supplied.timeZone)
        guard window == supplied else {
            throw WorkoutError(
                "range-window", "The encoded range disagrees with its calendar selection.")
        }
    }
}

public enum HealthRangeReadOutcome: String, Codable, Sendable {
    case completed, noNewData, unavailable, failed
}

/// A captured attempt stream, separate from committed evidence page sequences.
/// The caller supplies its captured prefix and explicit attemptSequenceCutoff.
public struct HealthRangeAttempt: Codable, Equatable, Sendable {
    public let sequence: Int
    public let family: EvidenceFamily
    public let outcome: HealthRangeReadOutcome
    public let attemptedAt: EvidenceInstant
    public let observedEvidenceSequence: Int

    public init(
        sequence: Int, family: EvidenceFamily, outcome: HealthRangeReadOutcome,
        attemptedAt: EvidenceInstant, observedEvidenceSequence: Int
    ) {
        self.sequence = sequence
        self.family = family
        self.outcome = outcome
        self.attemptedAt = attemptedAt
        self.observedEvidenceSequence = observedEvidenceSequence
    }
}

public enum HealthRangePresence: String, Codable, Sendable { case observed, noneInStoredRange }
public enum HealthRangeFreshness: String, Codable, Sendable {
    case unknown, current, stale, clockBeforeRead
}
public enum HealthRangeCaptureCompleteness: String, Codable, Sendable { case unknown }

public struct HealthRangeFamily: Codable, Equatable, Sendable {
    public let family: EvidenceFamily
    public let presence: HealthRangePresence
    public let records: [EvidenceRecord]
    public let observedDayCount: Int
    public let latestOccurrence: EvidenceInstant?
    public let lastAppliedRead: EvidenceInstant?
    public let lastAttempt: HealthRangeAttempt?
    public let freshness: HealthRangeFreshness
    public let knownDailyTotalCount: Int
    public let unknownDailyTotalCount: Int
    public let recordedZeroDailyTotalCount: Int
    public var count: Int { records.count }
}

public struct HealthRangeChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case added, replaced, removed }
    public let kind: Kind
    public let key: EvidenceObjectKey
    public let previousKey: EvidenceObjectKey?
    public let occurredAt: EvidenceInstant?
    public let previousOccurredAt: EvidenceInstant?
    public let acceptedAt: EvidenceInstant
    public let acceptedSequence: Int
    /// False means the available snapshot cannot place this tombstone in the range.
    public let isRangeAttributed: Bool
}

public struct HealthRangeProjection: Codable, Equatable, Sendable {
    public let ledgerID: String
    public let selection: HealthRangeSelection
    public let asOfSequence: Int
    public let attemptSequenceCutoff: Int
    /// A display/freshness clock, not a historical evidence availability cutoff.
    public let referenceTime: EvidenceInstant
    public let captureCompleteness: HealthRangeCaptureCompleteness
    public let isBaseline: Bool
    public let families: [HealthRangeFamily]
    public let changes: [HealthRangeChange]
    public let tombstones: [EvidenceTombstone]
}

public enum HealthRangeProjector {
    private static func invalid(_ message: String) -> WorkoutError {
        WorkoutError("range-input", message)
    }

    private static func localDay(_ instant: EvidenceInstant, zone: TimeZone) throws -> String {
        // Floor to a whole UTC second before Date conversion. Double rounding must
        // not turn an instant one attosecond before midnight into the following day.
        let whole = try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: whole.date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private static func isStale(_ last: EvidenceInstant, at now: EvidenceInstant) throws -> Bool {
        let lastWhole = try EvidenceInstant(String(last.canonical.prefix(19)) + "Z")
        let nowWhole = try EvidenceInstant(String(now.canonical.prefix(19)) + "Z")
        let seconds = nowWhole.date.timeIntervalSince(lastWhole.date)
        if seconds != 86_400 { return seconds > 86_400 }
        return now.sortKey.suffix(18) > last.sortKey.suffix(18)
    }

    public static func project(
        snapshot: EvidenceSnapshot, selection: HealthRangeSelection,
        ledgerID: String, previous: HealthRangeProjection? = nil,
        attempts: [HealthRangeAttempt] = [], attemptSequenceCutoff: Int = 0,
        asOf: EvidenceInstant
    ) throws -> HealthRangeProjection {
        guard !ledgerID.isEmpty, ledgerID.utf8.count <= 256,
            ledgerID == ledgerID.trimmingCharacters(in: .whitespacesAndNewlines),
            snapshot.asOfSequence >= 0,
            snapshot.window.timeZone == selection.window.timeZone,
            snapshot.window.start <= selection.window.start,
            snapshot.window.end >= selection.window.end,
            snapshot.observations.count <= 50_000, snapshot.tombstones.count <= 50_000,
            attempts.count <= 10_000, attemptSequenceCutoff >= 0
        else {
            throw invalid("A bounded snapshot must cover the requested range in the same zone.")
        }
        if let previous {
            guard previous.ledgerID.utf8.elementsEqual(ledgerID.utf8),
                previous.selection == selection,
                previous.asOfSequence <= snapshot.asOfSequence,
                previous.attemptSequenceCutoff <= attemptSequenceCutoff
            else {
                throw invalid(
                    "Compare the same ledger and range with nondecreasing evidence and attempt cutoffs."
                )
            }
        }
        var allRecords: [String: EvidenceRecord] = [:]
        for record in snapshot.observations {
            guard record.acceptedSequence > 0, record.acceptedSequence <= snapshot.asOfSequence,
                snapshot.window.contains(record.observation.occurredAt),
                allRecords.updateValue(record, forKey: record.observation.key.storageKey) == nil
            else {
                throw invalid(
                    "Stored observations contain duplicate, out-of-window, or future-sequence records."
                )
            }
        }
        var tombstones: [String: EvidenceTombstone] = [:]
        for tombstone in snapshot.tombstones {
            guard tombstone.acceptedSequence > 0,
                tombstone.acceptedSequence <= snapshot.asOfSequence,
                allRecords[tombstone.key.storageKey] == nil,
                tombstones.updateValue(tombstone, forKey: tombstone.key.storageKey) == nil
            else {
                throw invalid(
                    "Tombstones contain duplicate, active, or future-sequence identities.")
            }
        }
        var reads: [EvidenceFamily: EvidenceCoverage] = [:]
        for coverage in snapshot.coverage {
            guard coverage.observationCount >= 0,
                reads.updateValue(coverage, forKey: coverage.family) == nil
            else {
                throw invalid("Source coverage contains duplicate families or invalid counts.")
            }
        }
        var attemptStream: [Int: HealthRangeAttempt] = [:]
        for attempt in attempts {
            guard attempt.sequence > 0, attempt.observedEvidenceSequence >= 0 else {
                throw invalid("Attempt sequences must be explicit nonnegative bounds.")
            }
            if let prior = attemptStream[attempt.sequence], prior != attempt {
                throw invalid("One attempt identity has conflicting content.")
            }
            attemptStream[attempt.sequence] = attempt
        }
        guard attemptSequenceCutoff <= (attemptStream.keys.max() ?? 0) else {
            throw invalid("The attempt cutoff exceeds the supplied captured history.")
        }
        let selectedAttempts = attemptStream.values.filter {
            $0.sequence <= attemptSequenceCutoff
                && $0.observedEvidenceSequence <= snapshot.asOfSequence
        }
        let active = allRecords.values.filter {
            selection.window.contains($0.observation.occurredAt)
        }.sorted {
            if $0.observation.occurredAt != $1.observation.occurredAt {
                return $0.observation.occurredAt < $1.observation.occurredAt
            }
            return $0.observation.key.storageKey < $1.observation.key.storageKey
        }
        let zone = TimeZone(identifier: selection.window.timeZone)!
        let families = try EvidenceFamily.allCases.map { family -> HealthRangeFamily in
            let records = active.filter { $0.observation.key.family == family }
            let last = reads[family]?.lastAppliedRead
            let freshness: HealthRangeFreshness
            if let last {
                if asOf < last {
                    freshness = .clockBeforeRead
                } else if try isStale(last, at: asOf) {
                    freshness = .stale
                } else {
                    freshness = .current
                }
            } else {
                freshness = .unknown
            }
            let steps = records.compactMap { record -> EvidenceDailySteps? in
                if case .dailySteps(let value) = record.observation.payload { return value }
                return nil
            }
            return HealthRangeFamily(
                family: family, presence: records.isEmpty ? .noneInStoredRange : .observed,
                records: records,
                observedDayCount: Set(
                    try records.map { try localDay($0.observation.occurredAt, zone: zone) }
                ).count,
                latestOccurrence: records.last?.observation.occurredAt, lastAppliedRead: last,
                lastAttempt: selectedAttempts.filter { $0.family == family }.max {
                    $0.sequence < $1.sequence
                },
                freshness: freshness, knownDailyTotalCount: steps.filter { $0.total != nil }.count,
                unknownDailyTotalCount: steps.filter { $0.total == nil }.count,
                recordedZeroDailyTotalCount: steps.filter { $0.total?.canonical == "0" }.count)
        }
        var oldRecords: [String: EvidenceRecord] = [:]
        if let previous {
            guard previous.families.count == EvidenceFamily.allCases.count,
                Set(previous.families.map(\.family)).count == EvidenceFamily.allCases.count
            else {
                throw invalid("The prior projection repeats or omits evidence families.")
            }
            for family in previous.families {
                for record in family.records {
                    guard record.observation.key.family == family.family,
                        selection.window.contains(record.observation.occurredAt),
                        record.acceptedSequence <= previous.asOfSequence,
                        oldRecords.updateValue(record, forKey: record.observation.key.storageKey)
                            == nil
                    else {
                        throw invalid("The prior projection has duplicate or incompatible records.")
                    }
                }
            }
        }
        var changes: [HealthRangeChange] = []
        if let previous {
            var representedReplacements = Set<String>()
            for record in active {
                let key = record.observation.key.storageKey
                if let old = oldRecords[key] {
                    guard old.observation.canonicalData == record.observation.canonicalData,
                        old.acceptedSequence == record.acceptedSequence,
                        old.acceptedAt == record.acceptedAt
                    else {
                        throw invalid("An immutable source identity changed content or acceptance.")
                    }
                } else {
                    guard record.acceptedSequence > previous.asOfSequence else {
                        throw invalid("An old identity appeared without a new evidence acceptance.")
                    }
                    let oldKey = record.replacementFor
                    if let oldKey { representedReplacements.insert(oldKey.storageKey) }
                    changes.append(
                        HealthRangeChange(
                            kind: oldKey == nil ? .added : .replaced,
                            key: record.observation.key, previousKey: oldKey,
                            occurredAt: record.observation.occurredAt,
                            previousOccurredAt: oldKey.flatMap {
                                oldRecords[$0.storageKey]?.observation.occurredAt
                            },
                            acceptedAt: record.acceptedAt,
                            acceptedSequence: record.acceptedSequence, isRangeAttributed: true))
                }
            }
            for tombstone in tombstones.values
            where tombstone.acceptedSequence > previous.asOfSequence {
                if representedReplacements.contains(tombstone.key.storageKey) { continue }
                let oldTime = oldRecords[tombstone.key.storageKey]?.observation.occurredAt
                let newRecord = tombstone.replacementKey.flatMap { allRecords[$0.storageKey] }
                let newTime = newRecord?.observation.occurredAt
                changes.append(
                    HealthRangeChange(
                        kind: tombstone.replacementKey == nil ? .removed : .replaced,
                        key: tombstone.replacementKey ?? tombstone.key,
                        previousKey: tombstone.replacementKey == nil ? nil : tombstone.key,
                        occurredAt: tombstone.replacementKey == nil ? oldTime : newTime,
                        previousOccurredAt: tombstone.replacementKey == nil ? nil : oldTime,
                        acceptedAt: tombstone.acceptedAt,
                        acceptedSequence: tombstone.acceptedSequence,
                        isRangeAttributed: oldTime.map(selection.window.contains) == true
                            || newTime.map(selection.window.contains) == true))
            }
            if snapshot.asOfSequence == previous.asOfSequence {
                guard
                    active
                        == previous.families.flatMap(\.records).sorted(by: {
                            if $0.observation.occurredAt != $1.observation.occurredAt {
                                return $0.observation.occurredAt < $1.observation.occurredAt
                            }
                            return $0.observation.key.storageKey < $1.observation.key.storageKey
                        }),
                    Set(tombstones.keys) == Set(previous.tombstones.map { $0.key.storageKey })
                else {
                    throw invalid(
                        "The same evidence sequence cannot describe a different stored state.")
                }
            }
        }
        changes.sort {
            if $0.acceptedSequence != $1.acceptedSequence {
                return $0.acceptedSequence < $1.acceptedSequence
            }
            if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.key.storageKey < $1.key.storageKey
        }
        return HealthRangeProjection(
            ledgerID: ledgerID, selection: selection, asOfSequence: snapshot.asOfSequence,
            attemptSequenceCutoff: attemptSequenceCutoff, referenceTime: asOf,
            captureCompleteness: .unknown,
            isBaseline: previous == nil, families: families, changes: changes,
            tombstones: tombstones.values.sorted {
                if $0.acceptedSequence != $1.acceptedSequence {
                    return $0.acceptedSequence < $1.acceptedSequence
                }
                return $0.key.storageKey < $1.key.storageKey
            })
    }
}
