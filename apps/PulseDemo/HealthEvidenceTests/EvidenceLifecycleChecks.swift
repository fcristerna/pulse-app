import Foundation

func checkEvidenceLifecycle(_ root: URL) throws -> [String] {
    let file = root.appendingPathComponent("lifecycle.sqlite")
    let store = try WorkoutStore(file: file)
    let window = SampleHealthEvidence.window
    let vo2Feed = "vo2-1"
    var checks: [String] = []
    let initial = try applyScenario(.initial, to: store)
    let first = try initial.first { $0.feedID == vo2Feed }.unwrap(
        "Missing initial Cardio Fitness page")
    let baseline = try store.evidenceSnapshot(in: window)
    try expect(
        try measurements(baseline, .vo2Max) == [39.2, 40, 41.5],
        "E01 initial Cardio Fitness estimates")
    checks.append("E01")

    let repeated = try applyScenario(.replay, to: store)
    let replay = try repeated.first { $0.feedID == vo2Feed }.unwrap("Missing Cardio Fitness repeat")
    try expect(
        replay.replay && replay.acceptedAt == first.acceptedAt
            && replay.acceptedSequence == first.acceptedSequence,
        "E02 exact replay must keep the original receipt")
    try expect(
        store.evidenceSnapshot(in: window) == baseline, "E02 replay changed the baseline projection"
    )
    checks.append("E02")

    _ = try applyScenario(.lateAndReplacement, to: store)
    let late = try store.evidenceSnapshot(in: window)
    try expect(
        try measurements(late, .vo2Max) == [39.2, 39.6, 40.6, 41.5],
        "E03 late arrival and replacement")
    try expect(
        store.evidenceSnapshot(in: window, asOfSequence: baseline.asOfSequence) == baseline,
        "E03 historical projection must retain what Pulse knew before replacement")
    checks.append("E03")

    _ = try applyScenario(.deleteLatest, to: store)
    let afterRemoval = try store.evidenceSnapshot(in: window)
    try expect(
        try measurements(afterRemoval, .vo2Max) == [39.2, 39.6, 40.6],
        "E04 must expose the previous active latest")
    _ = try applyScenario(.replay, to: store)
    try expect(
        store.evidenceSnapshot(in: window) == afterRemoval,
        "E04 replay must never make a deletion active")
    try checkOtherVO2Transitions(root, baseline: first)
    checks += ["E04", "E05"]

    let staleBefore = try store.evidenceSnapshot(in: window)
    let staleRequests = try SampleEvidenceScenario.staleClock.requests()
    try expect(
        staleRequests.isEmpty, "E06 stale clock should never modify observations or the cursor")
    let previousRead = try staleBefore.coverage.first { $0.family == .vo2Max }.unwrap(
        "Missing Cardio Fitness coverage")
    try expect(
        previousRead.isStale(at: SampleEvidenceScenario.staleClock.now),
        "E06 should mark the stored read stale")
    let unavailable = try SampleEvidenceScenario.unavailable.requests()
    try expect(
        !unavailable.isEmpty
            && unavailable.allSatisfy { if case .unavailable = $0 { true } else { false } },
        "E06 unavailable refresh must not request any writes")
    _ = try applyScenario(.unavailable, to: store)
    try expect(
        store.evidenceSnapshot(in: window) == staleBefore,
        "E06 unavailable refresh changed durable state")
    let emptyReceipts = try applyScenario(.empty, to: store)
    try expect(
        !emptyReceipts.isEmpty
            && emptyReceipts.allSatisfy {
                !$0.replay && $0.added + $0.existing + $0.removed + $0.replaced == 0
            }, "E06 empty pages should only advance read and cursor metadata")
    let afterEmpty = try store.evidenceSnapshot(in: window)
    try expect(
        afterEmpty.observations == staleBefore.observations
            && afterEmpty.asOfSequence > staleBefore.asOfSequence,
        "E06 empty refresh must leave evidence intact")
    let renewedRead = try afterEmpty.coverage.first { $0.family == .vo2Max }.unwrap(
        "Missing committed empty coverage")
    try expect(
        renewedRead.lastAppliedRead?.date == SampleEvidenceScenario.empty.now
            && renewedRead.latestOccurrence == previousRead.latestOccurrence,
        "E06 should keep occurrence separate from refresh time")
    checks.append("E06")

    try expect(
        try measurements(baseline, .heartRate) == [60, 120, 90], "E07 discrete heart samples")
    try expect(
        try measurements(baseline, .restingHeartRate) == [58],
        "E07 initial separate resting estimate")
    try expect(
        try measurements(late, .restingHeartRate) == [56], "E07 revised separate resting estimate")
    try expect(try measurements(baseline, .hrvSDNN) == [25, 45], "E07 SDNN remains separate")
    try checkOtherFamilies(store, baseline: baseline, late: late)
    checks += ["E07", "E08"]

    try checkWorkoutEvidence(root)
    checks += ["E09", "E10", "E12"]
    try store.verifyIntegrity()
    return checks
}

extension Optional {
    fileprivate func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw EvidenceCheckFailure(description: message) }
        return self
    }
}

func quantityRecord(
    feed: EvidenceFeed, id: String, at time: EvidenceInstant, value: String,
    source: EvidenceSource? = nil, unit: String? = nil
) throws -> EvidenceObservation {
    let key = try EvidenceObjectKey(namespace: feed.namespace, family: feed.family, sourceID: id)
    let amount = try EvidenceQuantity(value: value, unit: unit ?? feed.family.canonicalUnit)
    return try EvidenceObservation(
        key: key, occurredAt: time,
        source: source ?? EvidenceSource(sourceName: "Synthetic source"),
        payload: .quantity(amount))
}

private func measurements(_ snapshot: EvidenceSnapshot, _ family: EvidenceFamily) throws -> [Double]
{
    try snapshot.observations.filter { $0.observation.key.family == family }
        .sorted { $0.observation.occurredAt < $1.observation.occurredAt }
        .map { record in
            guard case .quantity(let quantity) = record.observation.payload else {
                throw EvidenceCheckFailure(description: "Expected a quantity payload")
            }
            return quantity.value.doubleValue
        }
}

private func checkOtherVO2Transitions(_ root: URL, baseline: EvidencePageReceipt) throws {
    let file = root.appendingPathComponent("conflicts.sqlite")
    let store = try WorkoutStore(file: file)
    let page = try familyPages(.initial, feedID: baseline.feedID).first.unwrap("Initial page")
    _ = try accept(store, page)
    guard case .upsert(let first) = page.operations[0] else {
        throw EvidenceCheckFailure(description: "Initial upsert")
    }
    let overlapping = try quantityRecord(
        feed: page.feed, id: "vo2-overlap", at: first.occurredAt, value: "35")
    let changed = try quantityRecord(
        feed: page.feed, id: first.key.sourceID, at: first.occurredAt, value: "55",
        source: first.source)
    let missing = try EvidenceObjectKey(
        namespace: page.feed.namespace, family: .vo2Max, sourceID: "pre-removed")
    let retired = try quantityRecord(
        feed: page.feed, id: missing.sourceID,
        at: EvidenceInstant("2035-02-22T15:00:00Z"), value: "42")
    func follow(
        _ id: String, _ expected: String?, _ cursor: String?, _ operations: [EvidenceOperation]
    ) throws -> EvidencePage {
        try EvidencePage(
            feed: page.feed, pageID: id, expectedCheckpoint: expected, nextCheckpoint: cursor,
            operations: operations)
    }
    let before = try store.evidenceSnapshot(in: SampleHealthEvidence.window)
    let conflict = try follow(
        "position-2-conflict", baseline.checkpoint, "temporary-2",
        [.upsert(overlapping), .upsert(changed)])
    try expectRejection { _ = try accept(store, conflict) }
    try expect(
        store.evidenceSnapshot(in: SampleHealthEvidence.window) == before,
        "Conflicting page partially committed")
    try expect(
        store.evidenceCheckpoint(feedID: baseline.feedID) == baseline.checkpoint,
        "Failure advanced the cursor")
    let operations: [EvidenceOperation] = [.upsert(overlapping), .remove(missing)]
    let contenders = try ["A", "B"].map { label in
        try follow("contender-\(label)", baseline.checkpoint, "temporary-2-\(label)", operations)
    }
    let children = try contenders.enumerated().map { index, contender in
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        let input = root.appendingPathComponent("race-\(index).json")
        try JSONEncoder().encode(contender).write(to: input)
        child.arguments = ["race", file.path, input.path]
        return child
    }
    for child in children { try child.run() }
    for child in children { child.waitUntilExit() }
    try expect(
        children.map(\.terminationStatus).sorted() == [73, 74],
        "Only one concurrent page can commit")
    let currentToken = try store.evidenceCheckpoint(feedID: baseline.feedID).unwrap(
        "Concurrent winner needs a checkpoint")

    let state = try store.evidenceSnapshot(in: SampleHealthEvidence.window)
    try expect(
        state.observations.filter { $0.observation.occurredAt == first.occurredAt }.count == 2,
        "Overlapping points must remain inspectable")
    let narrowWindow = try EvidenceWindow(
        start: "2035-02-01T00:00:00-07:00",
        end: "2035-02-06T00:00:00-07:00", timeZone: "America/Mazatlan")
    let beforeArrival = try store.evidenceSnapshot(in: narrowWindow)
    try expectRejection {
        _ = try accept(store, follow("reused-cursor", currentToken, baseline.checkpoint, []))
    }
    try expectRejection { _ = try accept(store, follow(page.pageID, currentToken, "fraud", [])) }
    _ = try accept(store, follow("late-retired", currentToken, "temporary-3", [.upsert(retired)]))
    let withRetired = try store.evidenceSnapshot(in: SampleHealthEvidence.window)
    try expect(
        withRetired.observations.count == 4
            && withRetired.tombstones.contains { $0.key == missing },
        "An object removed before arriving resurfaced")
    try expect(
        store.evidenceSnapshot(in: narrowWindow, asOfSequence: beforeArrival.asOfSequence)
            == beforeArrival,
        "A later out-of-range arrival changed what was known at an earlier cutoff")
    _ = try accept(store, follow("no-new-token", "temporary-3", nil, []))
    try expect(
        store.evidenceCheckpoint(feedID: baseline.feedID) == "temporary-3",
        "No-token read changed the checkpoint")
    let removals = withRetired.observations.map { EvidenceOperation.remove($0.observation.key) }
    _ = try accept(store, follow("remove-all", "temporary-3", "temporary-4", removals))
    try expect(
        store.evidenceSnapshot(in: SampleHealthEvidence.window).observations.isEmpty,
        "Removing all points must produce an empty visible range")
    try store.verifyIntegrity()
}

private func checkOtherFamilies(
    _ store: WorkoutStore, baseline: EvidenceSnapshot, late: EvidenceSnapshot
) throws {
    func daily(_ snapshot: EvidenceSnapshot) -> [EvidenceRecord] {
        snapshot.observations.filter { $0.observation.key.family == .dailySteps }
    }
    func stepsData(_ snapshot: EvidenceSnapshot) -> [EvidenceDailySteps] {
        daily(snapshot).compactMap { record in
            if case .dailySteps(let value) = record.observation.payload { return value }
            return nil
        }
    }
    let initial = stepsData(baseline)
    let updated = stepsData(late)
    let reconciled = try initial.first { $0.total?.canonical == "7200" }.unwrap(
        "Missing independent reconciled total")
    try expect(
        Set(reconciled.sourceCounts.values) == ["5000", "3000"],
        "Source counts are independent provenance")
    try expect(
        initial.contains { $0.total == nil } && initial.contains { $0.total?.canonical == "0" },
        "Unreconciled day must differ from a recorded zero")
    try expect(
        updated.filter { $0.total?.canonical == "7500" }.count == 1,
        "Revised day must show one reconciled observation")
    let current = try store.evidenceSnapshot(in: SampleHealthEvidence.window)
    let latest = try daily(current).first { record in
        if case .dailySteps(let value) = record.observation.payload {
            return value.total?.canonical == "7500"
        }
        return false
    }.unwrap("Missing latest reconciled snapshot")
    let feed = try SampleHealthEvidence.feeds.first { $0.family == .dailySteps }.unwrap(
        "Missing steps feed")
    let previousCursor = try store.evidenceCheckpoint(feedID: feed.id)
    let older = try SampleHealthEvidence.steps(
        id: "steps-older-other-identity", revision: 1, total: "7000",
        day: reconciled.day)
    let backward = try EvidencePage(
        feed: feed, pageID: "backward-step-replacement", expectedCheckpoint: previousCursor,
        nextCheckpoint: "backward-rejected",
        operations: [.replace(old: latest.observation.key, new: older)])
    try expectRejection { _ = try accept(store, backward) }
    try expect(
        store.evidenceSnapshot(in: SampleHealthEvidence.window) == current
            && store.evidenceCheckpoint(feedID: feed.id) == previousCursor,
        "A retrograde replacement changed daily evidence")
    let delete = try EvidencePage(
        feed: feed, pageID: "test-remove-steps",
        expectedCheckpoint: store.evidenceCheckpoint(feedID: feed.id),
        nextCheckpoint: "test-steps-after-remove", operations: [.remove(latest.observation.key)])
    _ = try accept(store, delete)
    let remaining = try stepsData(store.evidenceSnapshot(in: SampleHealthEvidence.window))
    try expect(
        !remaining.contains { $0.day == reconciled.day },
        "Deleting the latest day must not revive the former total")

    let heart = try SampleHealthEvidence.feeds.first { $0.family == .heartRate }.unwrap(
        "Missing heart feed")
    let before = try store.evidenceSnapshot(in: SampleHealthEvidence.window)
    try expectRejection {
        _ = try quantityRecord(
            feed: heart, id: "wrong-unit", at: before.window.start, value: "70", unit: "ms")
    }
    try expect(
        store.evidenceSnapshot(in: SampleHealthEvidence.window) == before,
        "Wrong-unit fixture changed evidence")
}

private func checkWorkoutEvidence(_ root: URL) throws {
    let initial = try familyPages(.initial, feedID: "workouts-1").first.unwrap(
        "Missing workouts page")
    guard case .upsert(let original) = initial.operations[0] else {
        throw EvidenceCheckFailure(description: "Missing workout")
    }
    for confirm in [false, true] {
        let file = root.appendingPathComponent("workout-\(confirm).sqlite")
        let store = try WorkoutStore(file: file)
        _ = try accept(store, initial)
        let pending = try store.log().inbox.first.unwrap("Expected a linked workout in Review")
        let timing = try pending.evidenceTiming.unwrap("Pending workout needs precise timing")
        try expect(
            timing.durationSeconds == "3901.25" && timing.elapsedSeconds == "3960",
            "Exact reported active duration and elapsed time must remain independent")
        try expect(
            timing.sourceStartedAt.hasPrefix("2035-02-21T10:00:00.125")
                && timing.sourceEndedAt.hasPrefix("2035-02-21T11:06:00.125")
                && pending.revision.durationMinutes == nil,
            "Must retain fractional start/end without rounding to legacy minutes")
        let exercise = try WorkoutExercise(
            name: "Seated Cable Row", loadKg: nil, reps: nil, catalogID: "seated-cable-row")
        if confirm {
            _ = try store.apply(
                .review(
                    commandId: "fixture-owner-review", sessionId: pending.id,
                    expectedRevision: pending.revision.version, exercises: [exercise],
                    feeling: .steady))
            let reopened = try WorkoutStore(file: file)
            let saved = try reopened.log().history.first.unwrap("Workout must survive reopen")
            try expect(
                saved.evidenceTiming == timing, "Review and reopened History must agree on timing")
            _ = try reopened.apply(
                .correctWatch(
                    commandId: "fixture-owner-correct", sessionId: saved.id,
                    expectedRevision: saved.revision.version, exercises: [exercise], feeling: .hard)
            )
            try expect(
                reopened.log().history.first?.evidenceTiming == timing,
                "Correcting owner details changed source timing")
        }
        let remove = try EvidencePage(
            feed: initial.feed, pageID: "delete-workout",
            expectedCheckpoint: initial.nextCheckpoint,
            nextCheckpoint: "workouts-removed", operations: [.remove(original.key)])
        _ = try accept(store, remove)
        let reopened = try WorkoutStore(file: file)
        let log = try reopened.log()
        try expect(log.inbox.isEmpty, "Removed workout must leave Review")
        if confirm {
            let retained = try log.history.first.unwrap(
                "Owner-confirmed workout must remain in History")
            try expect(
                retained.sourceRemoved && retained.evidenceTiming == nil
                    && retained.revision.exercises == [exercise]
                    && retained.revision.feeling == .hard,
                "Source removal discarded user details or exposed retired data")
        } else {
            try expect(
                log.history.isEmpty, "Removing unconfirmed source work must not create History")
        }
        try reopened.verifyIntegrity()
    }

    let partial = try WorkoutStore(file: root.appendingPathComponent("partial.sqlite"))
    _ = try applyScenario(.initial, to: partial)
    let before = try partial.evidenceCheckpoint(feedID: "vo2-1")
    let requests = try SampleEvidenceScenario.partial.requests()
    try expect(
        requests.contains {
            if case .failed(let feed, _) = $0 { feed.id == "vo2-1" } else { false }
        },
        "The partial scenario must expose its failing family")
    let receipts = try applyScenario(.partial, to: partial)
    try expect(
        receipts.count == 1 && receipts.first?.feedID == "heart-1"
            && partial.evidenceCheckpoint(feedID: "vo2-1") == before,
        "A different valid feed must still commit")
}
