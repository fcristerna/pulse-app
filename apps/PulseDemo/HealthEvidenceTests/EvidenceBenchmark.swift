import Foundation

private struct Timings {
    var milliseconds: [Double] = []

    mutating func measure<T>(_ action: () throws -> T) rethrows -> T {
        let initial = DispatchTime.now().uptimeNanoseconds
        let result = try action()
        milliseconds.append(Double(DispatchTime.now().uptimeNanoseconds - initial) / 1_000_000)
        return result
    }

    var summary: [String: Any] {
        let ordered = milliseconds.sorted()
        func at(_ fraction: Double) -> Double {
            ordered[max(0, Int(ceil(Double(ordered.count) * fraction)) - 1)]
        }
        return [
            "count": ordered.count, "median_ms": at(0.5), "p95_ms": at(0.95),
            "max_ms": ordered.last!,
        ]
    }
}

private struct EvidenceWorkload {
    let window = try! EvidenceWindow(
        start: "2035-01-01T00:00:00Z", end: "2036-01-01T00:00:00Z", timeZone: "UTC")
    let source = try! EvidenceSource(sourceName: "Synthetic benchmark")
    let day: TimeInterval = 86_400
    let yearDays = 365
    let families: [(EvidenceFamily, Int)] = [
        (.workout, 200), (.vo2Max, 100), (.heartRate, 8_000),
        (.restingHeartRate, 365), (.hrvSDNN, 970), (.dailySteps, 365),
    ]

    func page(_ feed: EvidenceFeed, ordinal: Int, splicing operations: [EvidenceOperation]) throws
        -> EvidencePage
    {
        try EvidencePage(
            feed: feed, pageID: "page-\(ordinal)",
            expectedCheckpoint: ordinal == 1 ? nil : "cursor-\(ordinal - 1)",
            nextCheckpoint: "cursor-\(ordinal)", operations: operations)
    }

    func feed(_ family: EvidenceFamily) throws -> EvidenceFeed {
        try EvidenceFeed(
            id: "benchmark-\(family.rawValue)",
            namespace: "pulse-synthetic-test.evidence.benchmark.v1",
            family: family, window: window)
    }

    func evidence(_ feed: EvidenceFeed, index: Int) throws -> EvidenceObservation {
        let start = window.start.date.addingTimeInterval(day * Double(index % yearDays))
        let id = "sample-\(index)"
        let key = try EvidenceObjectKey(
            namespace: feed.namespace, family: feed.family, sourceID: id)
        switch feed.family {
        case .heartRate, .vo2Max, .hrvSDNN, .restingHeartRate:
            let date = start.addingTimeInterval(Double(index / yearDays) * 60)
            return try quantityRecord(
                feed: feed, id: id, at: EvidenceInstant(date: date),
                value: String(30 + index % 21), source: source)
        case .workout:
            let occurrence = try EvidenceInstant(date: start.addingTimeInterval(10 * 3600))
            let end = try EvidenceInstant(date: occurrence.date.addingTimeInterval(3600))
            let timing = try EvidenceWorkout(
                sourceActivityCode: "synthetic-walk", mappedActivity: .walk,
                start: occurrence.canonical, end: end.canonical, activeDurationSeconds: "3598.5")
            return try EvidenceObservation(
                key: key, occurredAt: occurrence, source: source, payload: .workout(timing))
        case .dailySteps:
            let interval = try range(offset: index, length: 1)
            let snapshot = try EvidenceDailySteps(
                day: String(interval.start.canonical.prefix(10)), interval: interval,
                aggregationPolicy: "synthetic-reconciled-v1", revision: 1,
                total: String(4000 + index), sourceCounts: [:])
            return try EvidenceObservation(
                key: key, occurredAt: interval.start, source: source, payload: .dailySteps(snapshot)
            )
        }
    }

    func range(offset: Int, length: Int) throws -> EvidenceWindow {
        let lower = try EvidenceInstant(
            date: window.start.date.addingTimeInterval(day * Double(offset)))
        let upper = try EvidenceInstant(date: lower.date.addingTimeInterval(day * Double(length)))
        return try EvidenceWindow(start: lower.canonical, end: upper.canonical, timeZone: "UTC")
    }
}

func measureEvidence(_ root: URL) throws {
    let workload = EvidenceWorkload()
    let feeds = try workload.families.map { (try workload.feed($0.0), $0.1) }
    let baseline = try feeds.flatMap { (feed, count) in
        try stride(from: 0, to: count, by: 500).enumerated().map { pageIndex, start in
            let operations = try (start..<min(start + 500, count)).map {
                EvidenceOperation.upsert(try workload.evidence(feed, index: $0))
            }
            return try workload.page(feed, ordinal: pageIndex + 1, splicing: operations)
        }
    }
    let heart = try workload.feed(.heartRate)
    let replacements = try (0..<20).map { index in
        let old = try workload.evidence(heart, index: index)
        let successor = try quantityRecord(
            feed: heart, id: "replacement-\(index)", at: old.occurredAt, value: "71")
        return EvidenceOperation.replace(old: old.key, new: successor)
    }
    let removals = try (20..<70).map {
        EvidenceOperation.remove(try workload.evidence(heart, index: $0).key)
    }
    let changes = try workload.page(heart, ordinal: 17, splicing: replacements + removals)
    let originalHeart = try baseline.first { $0.feed.id == heart.id }.unwrapForBenchmark()
    let duplicate = try workload.page(
        heart, ordinal: 18, splicing: Array(originalHeart.operations.suffix(20)))
    let queries = try (0..<1000).map { try workload.range(offset: ($0 * 37) % 336, length: 30) }
    let acceptedAt = workload.window.end.date
    var fullPages = Timings(), mixedPages = Timings(), projections = Timings(),
        reopenTimes = Timings()

    for storeIndex in 0..<5 {
        let file = root.appendingPathComponent("benchmark-\(storeIndex).sqlite")
        try loadBenchmark(
            file, baseline: baseline, changes: changes, duplicate: duplicate,
            acceptedAt: acceptedAt,
            fullPages: &fullPages, mixedPages: &mixedPages)
        let reopened = try reopenTimes.measure { try WorkoutStore(file: file) }
        try expect(
            reopened.evidenceSnapshot(in: workload.window).observations.count == 9950,
            "Benchmark record count drifted")
        for query in queries.dropFirst(storeIndex * 200).prefix(200) {
            let snapshot = try projections.measure { try reopened.evidenceSnapshot(in: query) }
            try expect(
                !snapshot.observations.isEmpty, "Rotating benchmark range yielded no evidence")
        }
    }
    try printEvidenceResult([
        "status": "MEASURED", "records_per_store": 10_000, "stores": 5,
        "active_records_per_store": 9_950, "full_page": fullPages.summary,
        "mixed_page": mixedPages.summary,
        "rotating_30_day_projection": projections.summary, "first_reopen": reopenTimes.summary,
    ])
}

private func loadBenchmark(
    _ file: URL, baseline: [EvidencePage], changes: EvidencePage,
    duplicate: EvidencePage, acceptedAt: Date, fullPages: inout Timings,
    mixedPages: inout Timings
) throws {
    let store = try WorkoutStore(file: file)
    for page in baseline {
        if page.operations.count == 500 {
            _ = try fullPages.measure { try accept(store, page, acceptedAt) }
        } else {
            _ = try mixedPages.measure { try accept(store, page, acceptedAt) }
        }
    }
    _ = try mixedPages.measure { try accept(store, changes, acceptedAt) }
    let receipt = try mixedPages.measure { try accept(store, duplicate, acceptedAt) }
    try expect(
        receipt.existing == 20 && receipt.added == 0, "Repeated deliveries should not add records")
    try expect(try accept(store, baseline[0], acceptedAt).replay, "Page retry did not replay")
}

extension Optional {
    fileprivate func unwrapForBenchmark() throws -> Wrapped {
        guard let self else {
            throw EvidenceCheckFailure(description: "Missing benchmark heart feed")
        }
        return self
    }
}
