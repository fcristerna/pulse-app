import Foundation

private struct EvidenceWireCheckFailure: Error { let message: String }
private func wireCheck(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw EvidenceWireCheckFailure(message: message) }
}
private func wireReject(_ action: () throws -> Void) throws {
    do { try action() } catch is EvidenceWireCheckFailure {
        throw EvidenceWireCheckFailure(message: "A check failed unexpectedly.")
    } catch { return }
    throw EvidenceWireCheckFailure(message: "An invalid wire value was accepted.")
}

/// Root's native runner calls this; no additional executable, device or persistence boundary.
func checkEvidenceWire() throws {
    let forty = try EvidenceDecimal("+0040.000")
    try wireCheck(
        forty.canonical == "40" && forty.original == "+0040.000",
        "Preserve raw decimal while normalizing identity")
    try wireCheck(forty == EvidenceDecimal("40.0"), "Equivalent decimal spelling")
    try wireCheck(EvidenceDecimal("-0.000").canonical == "0", "Negative zero normalization")
    for text in [
        "", " ", "NaN", "Infinity", "1e2", ".2", "2.", "1\n", " 1", "1 ",
        "1234567890123456789", "0.1234567891", "+", "--1",
    ] {
        try wireReject { _ = try EvidenceDecimal(text) }
    }
    _ = try EvidenceDecimal("123456789012345678")
    _ = try EvidenceDecimal("0.000000001")

    let offset = try EvidenceInstant("2035-02-21T03:00:00.125000-07:00")
    let utc = try EvidenceInstant("2035-02-21T10:00:00.125Z")
    try wireCheck(
        offset == utc && offset.canonical == "2035-02-21T10:00:00.125000000Z",
        "Offset and fractional normalization")
    let beyondDate = try EvidenceInstant("2035-02-21T10:00:00.125000000000000001Z")
    try wireCheck(
        utc < beyondDate && utc.sortKey < beyondDate.sortKey,
        "Represented precision survives native Date limits")
    for text in [
        "2035-02-30T10:00:00Z", "2035-02-29T10:00:00Z", "2035-02-21T24:00:00Z",
        "2035-02-21T10:00:00", "2035-02-21T10:00Z", "2035-02-21T10:00:00-00:00",
        "2035-02-21T10:00:00+24:00", "2035-02-21T10:00:00Z\n",
    ] {
        try wireReject { _ = try EvidenceInstant(text) }
    }
    _ = try EvidenceInstant("2036-02-29T10:00:00Z")
    try wireCheck(
        EvidenceInstant(date: utc.date) == utc, "Representable native dates round-trip exactly")

    let initial = try SampleHealthEvidence.initialPages()
    try wireCheck(
        initial.count == 6 && Set(initial.map(\.feed.family)) == Set(EvidenceFamily.allCases),
        "Six explicit fixture feeds")
    let vo2 = initial.first { $0.feed.family == .vo2Max }!
    let observations = vo2.operations.compactMap { operation -> EvidenceObservation? in
        if case .upsert(let observation) = operation { return observation }; return nil
    }
    let values = observations.compactMap { observation -> String? in
        if case .quantity(let quantity) = observation.payload { return quantity.value.canonical };
        return nil
    }
    try wireCheck(values == ["39.2", "40", "41.5"], "E01 golden VO₂ values")
    try wireCheck(
        observations.map { $0.key.sourceID } == ["vo2-a", "vo2-b", "vo2-c"], "E01 immutable keys")
    try wireCheck(
        vo2.pageID == "vo2-p1" && vo2.expectedCheckpoint == nil
            && vo2.nextCheckpoint == "vo2-cursor-1", "Golden checkpoint")
    try wireCheck(
        SampleHealthEvidence.window.contains(EvidenceInstant("2035-02-01T07:00:00Z")),
        "Inclusive fixture lower bound")
    try wireCheck(
        !SampleHealthEvidence.window.contains(EvidenceInstant("2035-03-01T07:00:00Z")),
        "Exclusive fixture upper bound")

    let equivalent = try EvidenceObservation(
        key: observations[1].key,
        occurredAt: EvidenceInstant("2035-02-10T15:00:00.000Z"),
        source: SampleHealthEvidence.source,
        payload: .quantity(EvidenceQuantity(value: "+0040.00", unit: "mL/kg/min")))
    try wireCheck(
        equivalent.canonicalFingerprint == observations[1].canonicalFingerprint,
        "Object fingerprint excludes original equivalent spelling")
    try wireCheck(
        equivalent.canonicalData == observations[1].canonicalData, "Normalized BLOB remains stable")
    try wireCheck(
        JSONEncoder().encode(equivalent) != JSONEncoder().encode(observations[1]),
        "First raw encoding remains available separately")
    let equivalentPage = try EvidencePage(
        feed: vo2.feed, pageID: vo2.pageID, expectedCheckpoint: nil,
        nextCheckpoint: vo2.nextCheckpoint,
        operations: [.upsert(observations[0]), .upsert(equivalent), .upsert(observations[2])])
    try wireCheck(
        equivalentPage.canonicalFingerprint == vo2.canonicalFingerprint,
        "Page fingerprint normalizes operations")
    try wireCheck(
        JSONDecoder().decode(EvidencePage.self, from: JSONEncoder().encode(vo2))
            .canonicalFingerprint == vo2.canonicalFingerprint,
        "Typed decoding revalidates and preserves the canonical page")

    for (family, value, unit) in [
        (EvidenceFamily.vo2Max, "40", "bpm"), (.heartRate, "60", "ms"),
        (.restingHeartRate, "0", "count/min"), (.hrvSDNN, "-1", "ms"),
    ] {
        try wireReject {
            _ = try SampleHealthEvidence.quantity(
                family, id: "bad", value: value,
                at: "2035-02-21T08:00:00-07:00", unit: unit)
        }
    }
    _ = try SampleHealthEvidence.quantity(
        .hrvSDNN, id: "zero-sdnn", value: "0", at: "2035-02-21T08:00:00-07:00")
    try wireReject {
        _ = try EvidenceObservation(
            wireVersion: 2, key: observations[0].key,
            occurredAt: observations[0].occurredAt, source: observations[0].source,
            payload: observations[0].payload)
    }
    try wireReject {
        _ = try EvidencePage(
            feed: vo2.feed, pageID: "missing-next", expectedCheckpoint: nil,
            nextCheckpoint: nil, operations: [.upsert(observations[0])])
    }
    try wireReject {
        _ = try EvidencePage(
            feed: vo2.feed, pageID: "same-next", expectedCheckpoint: "cursor",
            nextCheckpoint: "cursor", operations: [])
    }
    try wireReject {
        _ = try EvidencePage(
            feed: vo2.feed, pageID: "duplicate-key", expectedCheckpoint: nil,
            nextCheckpoint: "next",
            operations: [.upsert(observations[0]), .remove(observations[0].key)])
    }
    try wireReject {
        _ = try EvidencePage(
            feed: SampleHealthEvidence.feed(.heartRate), pageID: "wrong-feed",
            expectedCheckpoint: nil, nextCheckpoint: "next", operations: [.upsert(observations[0])])
    }
    try wireReject {
        _ = try EvidencePage(
            feed: vo2.feed, pageID: "too-many", expectedCheckpoint: nil,
            nextCheckpoint: "next", operations: (0...512).map { _ in .remove(observations[0].key) })
    }
    var malformed = String(decoding: try JSONEncoder().encode(vo2), as: UTF8.self)
    malformed = malformed.replacingOccurrences(of: "mL\\/kg\\/min", with: "bpm")
        .replacingOccurrences(of: "mL/kg/min", with: "bpm")
    try wireReject { _ = try JSONDecoder().decode(EvidencePage.self, from: Data(malformed.utf8)) }

    let steps = try SampleHealthEvidence.steps(
        id: "step-raw", revision: 1, total: "07200",
        sourceCounts: ["Watch fixture": "+05000", "Phone fixture": "3000"])
    let revised = try SampleHealthEvidence.steps(id: "step-new", revision: 2, total: "7500")
    try wireCheck(
        steps.snapshotKey == revised.snapshotKey && steps.snapshotRevision == 1
            && revised.snapshotRevision == 2,
        "Daily logical identity excludes revision and source object identity")
    if case .dailySteps(let daily) = steps.payload {
        try wireCheck(
            daily.total?.canonical == "7200" && daily.sourceCounts["Watch fixture"] == "+05000",
            "E08 reconciled total is not a sum and raw provenance is retained")
    } else {
        throw EvidenceWireCheckFailure(message: "Missing steps payload")
    }
    for total in ["-1", "1.5"] {
        try wireReject {
            _ = try SampleHealthEvidence.steps(id: "bad-total", revision: 1, total: total)
        }
    }
    let unknown = try SampleHealthEvidence.steps(
        id: "unknown", revision: 1, total: nil, day: "2035-02-20")
    let zero = try SampleHealthEvidence.steps(
        id: "zero", revision: 1, total: "0", day: "2035-02-19")
    if case .dailySteps(let absent) = unknown.payload,
        case .dailySteps(let knownZero) = zero.payload
    {
        try wireCheck(
            absent.total == nil && knownZero.total?.canonical == "0",
            "Unknown and recorded zero remain different")
    }
    let dst = try EvidenceWindow(
        start: "2024-03-10T00:00:00-05:00", end: "2024-03-11T00:00:00-04:00",
        timeZone: "America/New_York")
    _ = try EvidenceDailySteps(
        day: "2024-03-10", interval: dst, aggregationPolicy: "fixture", revision: 1, total: "0",
        sourceCounts: [:])

    let workout = try SampleHealthEvidence.workout()
    guard case .workout(let timing) = workout.payload else {
        throw EvidenceWireCheckFailure(message: "Missing workout timing")
    }
    try wireCheck(
        timing.activeDurationSeconds?.canonical == "3901.25" && timing.elapsedSeconds == "3960"
            && timing.compatibilityDurationMinutes == nil,
        "E09 exact active and elapsed durations remain distinct")
    let linked = try WorkoutEvidenceTiming(
        key: workout.key, sourceStartedAt: timing.start.original,
        sourceEndedAt: timing.end.original, durationSeconds: timing.activeDurationSeconds?.original)
    try wireCheck(
        linked.durationSeconds == "3901.25" && linked.elapsedSeconds == "3960",
        "Timing link preserves exact source values")
    let whole = try EvidenceWorkout(
        sourceActivityCode: "strength", mappedActivity: .strength,
        start: timing.start.original, end: timing.end.original, activeDurationSeconds: "3900")
    try wireCheck(
        whole.compatibilityDurationMinutes == 65,
        "Only exact whole minutes fill the compatibility field")
    let missing = try EvidenceWorkout(
        sourceActivityCode: "strength", mappedActivity: .strength,
        start: timing.start.original, end: timing.end.original, activeDurationSeconds: nil)
    try wireCheck(
        missing.activeDurationSeconds == nil && missing.compatibilityDurationMinutes == nil,
        "Missing source duration stays unknown")

    let late = try SampleHealthEvidence.lateAndReplacementPages()
    try wireCheck(
        late.count == 3 && late[0].pageID == "vo2-p2"
            && late[0].expectedCheckpoint == "vo2-cursor-1",
        "E03 explicit lifecycle page")
    try wireCheck(
        SampleHealthEvidence.deletionPages()[0].nextCheckpoint == "vo2-cursor-3",
        "E04 deletion checkpoint")
    try wireCheck(
        SampleHealthEvidence.emptyPages()[0].operations.isEmpty, "E06 completed empty page")
    try wireCheck(
        SampleEvidenceScenario.staleClock.requests().isEmpty, "Stale clock is not an automatic read"
    )
    let coverage = EvidenceCoverage(
        family: .vo2Max, observationCount: 3, latestOccurrence: observations.last!.occurredAt,
        lastAppliedRead: try EvidenceInstant(date: SampleHealthEvidence.initialNow))
    try wireCheck(
        coverage.isStale(at: SampleEvidenceScenario.staleClock.now),
        "E06 stale policy uses applied read time")
    try wireCheck(
        !coverage.isStale(at: SampleHealthEvidence.initialNow.addingTimeInterval(24 * 60 * 60)),
        "24-hour threshold is explicit")
}
