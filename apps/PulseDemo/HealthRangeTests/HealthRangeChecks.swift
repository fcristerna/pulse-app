import Foundation

private struct CheckFailure: Error { let message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw CheckFailure(message: message) }
}
private func reject(_ body: () throws -> Void) throws {
    do { try body() } catch is WorkoutError { return }
    throw CheckFailure(message: "Expected a domain rejection")
}
private func instant(_ value: String) throws -> EvidenceInstant { try EvidenceInstant(value) }
private func family(_ projection: HealthRangeProjection, _ family: EvidenceFamily)
    -> HealthRangeFamily
{
    projection.families.first { $0.family == family }!
}
private func stamp(_ hour: Int) throws -> EvidenceInstant {
    try instant(String(format: "2035-03-01T%02d:00:00Z", hour))
}

@main struct HealthRangeChecks {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let selection = try HealthRangeSelection(
            period: .days30, endingBefore: "2035-03-01", timeZone: "America/Mazatlan")
        let store = try WorkoutStore(file: root.appendingPathComponent("fixtures.sqlite"))
        var groups: [String] = []
        for page in try SampleHealthEvidence.initialPages() {
            _ = try store.applyEvidencePage(page, acceptedAt: stamp(12).date)
        }
        let initialSnapshot = try store.evidenceSnapshot(in: selection.window)
        let initial = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: stamp(12))
        try check(
            initial.families.count == 6 && initial.families.reduce(0) { $0 + $1.count } == 13,
            "Initial staged six-family sample counts changed")
        try check(
            initial.isBaseline && initial.changes.isEmpty
                && initial.captureCompleteness == .unknown,
            "A first projection cannot infer change history or complete source coverage")
        try check(
            family(initial, .vo2Max).count == 3 && family(initial, .heartRate).count == 3,
            "Discrete estimates and heart samples were conflated")
        try check(
            family(initial, .dailySteps).knownDailyTotalCount == 2
                && family(initial, .dailySteps).unknownDailyTotalCount == 1
                && family(initial, .dailySteps).recordedZeroDailyTotalCount == 1,
            "Recorded zero and unknown daily total were conflated")
        groups.append("six-families-baseline-zero-versus-unknown")

        var periodCounts: [String: Int] = [:]
        for period in HealthRangePeriod.allCases {
            let range = try HealthRangeSelection(
                period: period, endingBefore: "2035-03-01", timeZone: "America/Mazatlan")
            let projection = try HealthRangeProjector.project(
                snapshot: store.evidenceSnapshot(in: range.window),
                selection: range, ledgerID: "synthetic-main", asOf: stamp(12))
            periodCounts[period.rawValue] = projection.families.reduce(0) { $0 + $1.count }
            try check(
                projection.captureCompleteness == .unknown,
                "A recent read proved an unrecorded yearly capture scope")
        }
        try check(
            periodCounts["days7"] == 0 && periodCounts["days365"] == 13,
            "Calendar periods were not applied")
        groups.append("selectable-calendar-periods-capture-scope-unknown")

        let emptyStore = try WorkoutStore(file: root.appendingPathComponent("empty.sqlite"))
        let emptySnapshot = try emptyStore.evidenceSnapshot(in: selection.window)
        let empty = try HealthRangeProjector.project(
            snapshot: emptySnapshot, selection: selection,
            ledgerID: "synthetic-empty", asOf: stamp(12))
        let unavailableAttempt = HealthRangeAttempt(
            sequence: 1, family: .heartRate, outcome: .unavailable,
            attemptedAt: try stamp(12), observedEvidenceSequence: 0)
        let unavailableEmpty = try HealthRangeProjector.project(
            snapshot: emptySnapshot, selection: selection,
            ledgerID: "synthetic-empty", previous: empty, attempts: [unavailableAttempt],
            attemptSequenceCutoff: 1,
            asOf: stamp(12))
        try check(
            empty.families.allSatisfy {
                $0.presence == .noneInStoredRange && $0.lastAttempt == nil
                    && $0.freshness == .unknown
            }
                && family(unavailableEmpty, .heartRate).count == 0
                && family(unavailableEmpty, .heartRate).lastAttempt?.outcome == .unavailable,
            "An empty stored projection inferred source access, an observed zero, or a successful read"
        )
        groups.append("no-records-distinct-from-source-unavailable-and-recorded-zero")

        let attempts = [
            HealthRangeAttempt(
                sequence: 1, family: .vo2Max, outcome: .completed, attemptedAt: try stamp(12),
                observedEvidenceSequence: initial.asOfSequence),
            HealthRangeAttempt(
                sequence: 2, family: .vo2Max, outcome: .failed, attemptedAt: try stamp(13),
                observedEvidenceSequence: initial.asOfSequence),
            HealthRangeAttempt(
                sequence: 3, family: .heartRate, outcome: .unavailable, attemptedAt: try stamp(13),
                observedEvidenceSequence: initial.asOfSequence),
            HealthRangeAttempt(
                sequence: 4, family: .vo2Max, outcome: .noNewData, attemptedAt: try stamp(14),
                observedEvidenceSequence: initial.asOfSequence),
        ]
        let beforeFailure = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", attempts: attempts, attemptSequenceCutoff: 1,
            asOf: stamp(12))
        let afterFailure = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", previous: beforeFailure, attempts: attempts,
            attemptSequenceCutoff: 3, asOf: stamp(13))
        try check(
            family(beforeFailure, .vo2Max).lastAttempt?.outcome == .completed
                && family(afterFailure, .vo2Max).lastAttempt?.outcome == .failed
                && family(afterFailure, .vo2Max).presence == .observed
                && family(afterFailure, .vo2Max).count == 3
                && family(afterFailure, .heartRate).lastAttempt?.outcome == .unavailable,
            "Failed/unavailable reads erased sparse observations or leaked into an earlier attempt cutoff"
        )
        let noNewData = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", previous: afterFailure, attempts: attempts,
            attemptSequenceCutoff: 4, asOf: stamp(14))
        try check(
            family(noNewData, .vo2Max).count == 3
                && family(noNewData, .vo2Max).lastAttempt?.outcome == .noNewData
                && noNewData.changes.isEmpty,
            "An empty read was confused with an empty stored range")
        groups.append("separate-attempt-cursor-sparse-failed-unavailable-empty-read")

        for page in try SampleHealthEvidence.lateAndReplacementPages() {
            _ = try store.applyEvidencePage(page, acceptedAt: stamp(14).date)
        }
        let changed = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: initial, asOf: stamp(14))
        try check(
            changed.changes.filter { $0.kind == .added }.count == 1
                && changed.changes.filter { $0.kind == .replaced }.count == 3,
            "Late arrival and replacement changes were not separate")
        let late = changed.changes.first { $0.key.sourceID == "vo2-d" }!
        try check(
            late.occurredAt == instant("2035-02-06T08:00:00-07:00") && late.acceptedAt == stamp(14),
            "Late evidence was attributed to receipt day")
        groups.append("late-occurrence-and-three-explicit-replacements")

        for page in try SampleHealthEvidence.deletionPages() {
            _ = try store.applyEvidencePage(page, acceptedAt: stamp(15).date)
        }
        let deleted = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: changed, asOf: stamp(15))
        try check(
            deleted.changes.count == 1 && deleted.changes[0].kind == .removed
                && deleted.changes[0].isRangeAttributed && deleted.changes[0].occurredAt != nil
                && family(deleted, .vo2Max).count == 3,
            "Known deletion lost exact attribution or current state")
        let seqBeforeReplay = deleted.asOfSequence
        for page in try SampleHealthEvidence.initialPages() {
            let receipt = try store.applyEvidencePage(page, acceptedAt: stamp(16).date)
            try check(receipt.replay, "Repeated page did not return its original receipt")
        }
        let replay = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: deleted, asOf: stamp(16))
        try check(
            replay.asOfSequence == seqBeforeReplay && replay.changes.isEmpty
                && family(replay, .vo2Max).records == family(deleted, .vo2Max).records,
            "Replay resurrected a tombstoned sample or invented a change")
        groups.append("deletion-then-replay-does-not-resurrect")

        let historical = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(
                in: selection.window,
                asOfSequence: initial.asOfSequence), selection: selection,
            ledgerID: "synthetic-main", asOf: stamp(12))
        try check(
            historical == initial,
            "Later replacements/deletions changed an earlier stored projection")
        let reopened = try WorkoutStore(file: root.appendingPathComponent("fixtures.sqlite"))
        let reopenedProjection = try HealthRangeProjector.project(
            snapshot: reopened.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: replay, asOf: stamp(16))
        try check(
            reopenedProjection.changes.isEmpty && reopenedProjection.families == replay.families,
            "Reopening changed sequence identity or measurements")
        groups.append("as-of-sequence-and-reopen-retain-exact-history")

        for page in try SampleHealthEvidence.emptyPages() {
            _ = try store.applyEvidencePage(page, acceptedAt: stamp(16).date)
        }
        let committedEmpty = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: replay, asOf: stamp(16))
        try check(
            committedEmpty.asOfSequence > replay.asOfSequence && committedEmpty.changes.isEmpty
                && family(committedEmpty, .vo2Max).count == family(replay, .vo2Max).count
                && family(committedEmpty, .vo2Max).lastAppliedRead == stamp(16),
            "An accepted empty page changed measurements or failed to advance its successful-read metadata"
        )
        groups.append("committed-empty-page-retains-measurements-and-updates-read-time")

        let unknownKey = try SampleHealthEvidence.key(.heartRate, "never-seen")
        let feed = try EvidenceFeed(
            id: "unknown-source", namespace: SampleHealthEvidence.namespace,
            family: .heartRate, window: selection.window)
        let removal = try EvidencePage(
            feed: feed, pageID: "unknown-delete", expectedCheckpoint: nil,
            nextCheckpoint: "u1", operations: [.remove(unknownKey)])
        _ = try store.applyEvidencePage(removal, acceptedAt: stamp(17).date)
        let unknown = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: replay, asOf: stamp(17))
        try check(
            unknown.changes.count == 1 && !unknown.changes[0].isRangeAttributed
                && unknown.changes[0].occurredAt == nil,
            "An unknown tombstone acquired an invented measurement date")
        let unknownSequence = unknown.asOfSequence
        let lateRetired = try SampleHealthEvidence.quantity(
            .heartRate, id: "never-seen", value: "70",
            at: "2035-02-15T08:00:00-07:00")
        let hidden = try EvidencePage(
            feed: feed, pageID: "late-retired", expectedCheckpoint: "u1", nextCheckpoint: "u2",
            operations: [.upsert(lateRetired)])
        _ = try store.applyEvidencePage(hidden, acceptedAt: stamp(18).date)
        let afterRetired = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(in: selection.window),
            selection: selection, ledgerID: "synthetic-main", previous: unknown, asOf: stamp(18))
        try check(
            family(afterRetired, .heartRate).count == 3 && afterRetired.changes.isEmpty,
            "A delayed retired sample became active")
        let pastUnknown = try HealthRangeProjector.project(
            snapshot: store.evidenceSnapshot(
                in: selection.window,
                asOfSequence: unknownSequence), selection: selection, ledgerID: "synthetic-main",
            previous: replay, asOf: stamp(17))
        try check(
            pastUnknown == unknown, "A later payload rewrote historical tombstone attribution")
        groups.append("unknown-tombstone-and-delayed-retired-payload")

        let stale = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: instant("2035-03-02T12:00:01Z"))
        let reversedClock = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: stamp(11))
        let exactFreshnessBoundary = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: instant("2035-03-02T12:00:00Z"))
        let justPastFreshnessBoundary = try HealthRangeProjector.project(
            snapshot: initialSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: instant("2035-03-02T12:00:00.000000000000000001Z"))
        try check(
            family(stale, .vo2Max).freshness == .stale
                && family(reversedClock, .vo2Max).freshness == .clockBeforeRead
                && family(exactFreshnessBoundary, .vo2Max).freshness == .current
                && family(justPastFreshnessBoundary, .vo2Max).freshness == .stale
                && family(reversedClock, .vo2Max).count == 3,
            "Display clock changed historical visibility or freshness meaning")
        groups.append("read-freshness-distinct-from-observation-age-and-clock-rollback")

        let edgeSelection = try HealthRangeSelection(
            period: .days7, endingBefore: "2035-02-26", timeZone: "America/Mazatlan")
        let edgeStore = try WorkoutStore(file: root.appendingPathComponent("edges.sqlite"))
        let edgeWindow = try EvidenceWindow(
            start: "2035-02-18T00:00:00-07:00", end: "2035-02-27T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        let edgeFeed = try EvidenceFeed(
            id: "edges", namespace: SampleHealthEvidence.namespace,
            family: .heartRate, window: edgeWindow)
        let edgeStamps = [
            "2035-02-18T23:59:59.999999999999999999-07:00", "2035-02-19T00:00:00-07:00",
            "2035-02-25T23:59:59.999999999999999999-07:00", "2035-02-26T00:00:00-07:00",
            "2035-02-26T00:00:00.000000000000000001-07:00",
        ]
        let edgeValues = try edgeStamps.enumerated().map { index, at in
            try SampleHealthEvidence.quantity(.heartRate, id: "edge-\(index)", value: "60", at: at)
        }
        _ = try edgeStore.applyEvidencePage(
            EvidencePage(
                feed: edgeFeed, pageID: "edge-page", expectedCheckpoint: nil,
                nextCheckpoint: "edge-c1", operations: edgeValues.map(EvidenceOperation.upsert)),
            acceptedAt: stamp(12).date)
        let edges = try HealthRangeProjector.project(
            snapshot: edgeStore.evidenceSnapshot(in: edgeSelection.window),
            selection: edgeSelection, ledgerID: "synthetic-edges", asOf: stamp(12))
        try check(
            family(edges, .heartRate).records.map { $0.observation.key.sourceID } == [
                "edge-1", "edge-2",
            ]
                && family(edges, .heartRate).observedDayCount == 2,
            "Exact half-open edges or floor-before-local-day conversion failed")
        groups.append("half-open-attosecond-edges-and-day-attribution")

        let spring = try HealthRangeSelection(
            period: .days7, endingBefore: "2035-03-12", timeZone: "America/Los_Angeles")
        let halfHour = try HealthRangeSelection(
            period: .days7, endingBefore: "2035-10-08", timeZone: "Australia/Lord_Howe")
        try check(
            spring.window.end.date.timeIntervalSince(spring.window.start.date) == 167 * 3600,
            "Calendar week became a fixed 168-hour spring interval")
        try check(
            halfHour.window.end.date.timeIntervalSince(halfHour.window.start.date) == 167.5 * 3600,
            "Half-hour DST was flattened")
        groups.append("calendar-days-across-hour-and-half-hour-DST")

        try reject {
            _ = try HealthRangeProjector.project(
                snapshot: initialSnapshot, selection: selection,
                ledgerID: "other-ledger", previous: initial, asOf: stamp(12))
        }
        try reject {
            _ = try HealthRangeProjector.project(
                snapshot: initialSnapshot, selection: selection,
                ledgerID: "synthetic-main", previous: changed, asOf: stamp(12))
        }
        try reject {
            _ = try HealthRangeProjector.project(
                snapshot: initialSnapshot,
                selection: HealthRangeSelection(
                    period: .days365, endingBefore: "2035-03-01", timeZone: "America/Mazatlan"),
                ledgerID: "synthetic-main", asOf: stamp(12))
        }
        try reject {
            _ = try HealthRangeSelection(
                period: .days7, endingBefore: "2035-02-30", timeZone: "America/Mazatlan")
        }
        groups.append("incomparable-ledger-sequence-range-and-calendar-rejections")

        let duplicate = EvidenceSnapshot(
            window: initialSnapshot.window, asOfSequence: initialSnapshot.asOfSequence,
            observations: initialSnapshot.observations + [initialSnapshot.observations[0]],
            tombstones: initialSnapshot.tombstones, coverage: initialSnapshot.coverage)
        try reject {
            _ = try HealthRangeProjector.project(
                snapshot: duplicate, selection: selection,
                ledgerID: "synthetic-main", asOf: stamp(12))
        }
        let conflictAttempt = HealthRangeAttempt(
            sequence: 1, family: .vo2Max, outcome: .failed,
            attemptedAt: try stamp(12), observedEvidenceSequence: initial.asOfSequence)
        try reject {
            _ = try HealthRangeProjector.project(
                snapshot: initialSnapshot, selection: selection,
                ledgerID: "synthetic-main", attempts: [attempts[0], conflictAttempt],
                attemptSequenceCutoff: 1, asOf: stamp(12))
        }
        groups.append("duplicate-observation-and-conflicting-attempt-fail-closed")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        try check(
            try decoder.decode(HealthRangeProjection.self, from: encoder.encode(initial))
                == initial,
            "Typed projection JSON did not preserve exact source values")
        let permutedSnapshot = EvidenceSnapshot(
            window: initialSnapshot.window, asOfSequence: initialSnapshot.asOfSequence,
            observations: initialSnapshot.observations.reversed(),
            tombstones: initialSnapshot.tombstones.reversed(),
            coverage: initialSnapshot.coverage.reversed())
        let permuted = try HealthRangeProjector.project(
            snapshot: permutedSnapshot, selection: selection,
            ledgerID: "synthetic-main", asOf: stamp(12))
        try check(
            try encoder.encode(permuted) == encoder.encode(initial),
            "Source input order changed canonical projection")
        groups.append("typed-roundtrip-and-input-order-determinism")
        let report: [String: Any] = [
            "status": "PASS", "synthetic_only": true, "groups": groups,
            "period_record_counts": periodCounts, "initial_evidence_sequence": initial.asOfSequence,
            "capture_completeness": "unknown", "physical_device_used": false,
        ]
        try FileHandle.standardOutput.write(
            contentsOf: JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                + Data([10]))
    }
}
