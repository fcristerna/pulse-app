import Foundation

/// A piece of sleep as Apple Health stores it, before nights are built.
struct SleepPiece: Equatable, Sendable {
    let start: Date
    let end: Date
    let stage: SleepStage
    /// App or device that recorded it. Only a name: no device identifier is kept.
    let app: String
}

/// Reads daily statistics, sleep and workout heart rate. HealthKit in the app; generated data in tests.
protocol HealthMetricSource: Sendable {
    var namespace: String { get }
    /// One value per local day from `first` through `last`, in `zone`. Days without data are absent.
    func days(_ metric: HealthMetric, from first: Date, to last: Date, zone: TimeZone) async throws
        -> [MetricDay]
    /// Sleep pieces that end inside the interval.
    func sleep(from first: Date, to last: Date) async throws -> [SleepPiece]
    /// Average heart rate per minute of a workout, counted from its start.
    func workoutHeart(start: Date, end: Date) async throws -> [(minute: Int, value: Double)]
}

enum SleepNights {
    /// A night belongs to the local day it ends on. Sleep ending after 18:00 belongs to the next day.
    static let dayStartsAtHour = 18
    /// Sleep pieces closer than this form one sleep; the longest sleep of the day is the main one.
    static let sessionGap: TimeInterval = 2 * 3_600

    static func day(ending end: Date, zone: TimeZone) -> String {
        SleepEnergyCalendar.dayString(
            end.addingTimeInterval(TimeInterval((24 - dayStartsAtHour) * 3_600)), zone: zone)
    }

    /// One night per day. When several apps recorded sleep, the one with stages wins, then the one with
    /// the most sleep. Apps are never added together.
    static func build(_ pieces: [SleepPiece], zone: TimeZone) -> [SleepNight] {
        var byDay: [String: [String: [SleepPiece]]] = [:]
        for piece in pieces where piece.end > piece.start {
            byDay[day(ending: piece.end, zone: zone), default: [:]][piece.app, default: []].append(
                piece)
        }
        return byDay.keys.sorted().compactMap { day in
            let candidates = byDay[day]!.compactMap { app, pieces in
                night(day: day, app: app, pieces: pieces)
            }
            return candidates.max { a, b in
                if a.hasStages != b.hasStages { return !a.hasStages }
                if a.asleep != b.asleep { return a.asleep < b.asleep }
                return a.app > b.app
            }
        }
    }

    /// Stages win over plain "asleep", which wins over "awake" and "in bed" where pieces overlap.
    private static let priority: [SleepStage] = [.deep, .rem, .core, .asleep, .awake, .inBed]

    private static func night(day: String, app: String, pieces: [SleepPiece]) -> SleepNight? {
        // Split time at every boundary and keep the strongest stage of each slice.
        let bounds = Array(Set(pieces.flatMap { [$0.start, $0.end] })).sorted()
        var slices: [SleepSegment] = []
        for (low, high) in zip(bounds, bounds.dropFirst()) {
            let covering = pieces.filter { $0.start <= low && $0.end >= high }.map(\.stage)
            guard let stage = priority.first(where: covering.contains) else { continue }
            if let last = slices.last, last.stage == stage, last.end == low {
                slices[slices.count - 1] = SleepSegment(start: last.start, end: high, stage: stage)
            } else {
                slices.append(SleepSegment(start: low, end: high, stage: stage))
            }
        }
        // Sessions: asleep slices with gaps of at most two hours between them.
        let asleep = slices.filter { $0.stage.isAsleep }
        guard !asleep.isEmpty else { return nil }
        var sessions: [[SleepSegment]] = [[asleep[0]]]
        for slice in asleep.dropFirst() {
            if slice.start.timeIntervalSince(sessions[sessions.count - 1].last!.end) <= sessionGap {
                sessions[sessions.count - 1].append(slice)
            } else {
                sessions.append([slice])
            }
        }
        func total(_ session: [SleepSegment]) -> TimeInterval {
            session.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
        }
        let main = sessions.max { total($0) < total($1) }!
        let start = main.first!.start, end = main.last!.end
        let inside = slices.filter { $0.start >= start && $0.end <= end }
        func time(_ stage: SleepStage) -> TimeInterval {
            inside.filter { $0.stage == stage }.reduce(0) {
                $0 + $1.end.timeIntervalSince($1.start)
            }
        }
        let staged = inside.contains { [.core, .deep, .rem].contains($0.stage) }
        return SleepNight(
            day: day, app: app, start: start, end: end, asleep: total(main),
            core: staged ? time(.core) : nil, deep: staged ? time(.deep) : nil,
            rem: staged ? time(.rem) : nil,
            awake: end.timeIntervalSince(start) - total(main),
            naps: asleep.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } - total(main),
            segments: inside)
    }
}

/// What one sync of the daily metrics did for a group.
struct MetricGroupResult: Sendable {
    let group: HealthMetricGroup
    let outcome: HealthSyncOutcome
    let full: Bool
    let changed: Int
    let failedMetrics: [String]
}

/// Reads daily metrics, nights and workout heart rate into the metric store. Each metric is replaced
/// in one transaction, so a failure leaves the earlier values of that metric in place.
@MainActor
final class HealthMetricEngine {
    /// Days read on every sync. Late Watch data and deletions inside this window appear on the next sync.
    nonisolated static let recentDays = 35
    /// Days read in full: two years, so a year can be compared with the one before.
    nonisolated static let historyDays = 735
    /// A full read repeats after this, or when the time zone changes.
    static let fullEvery: TimeInterval = 7 * 86_400
    /// Workouts whose heart rate is read, and how long a recent one is read again.
    nonisolated static let heartDays = 120
    static let heartRefreshAfterEnd: TimeInterval = 3 * 86_400

    let store: HealthMetricStore
    let source: any HealthMetricSource
    let now: () -> Date
    let zone: () -> TimeZone

    init(
        store: HealthMetricStore, source: any HealthMetricSource, now: @escaping () -> Date,
        zone: @escaping () -> TimeZone
    ) {
        self.store = store; self.source = source; self.now = now; self.zone = zone
    }

    var namespace: String { source.namespace }

    @discardableResult
    func sync(trigger: HealthSyncTrigger, groups: [HealthMetricGroup] = HealthMetricGroup.allCases)
        async -> [MetricGroupResult]
    {
        var results: [MetricGroupResult] = []
        for group in groups {
            let metrics = HealthMetricCatalog.group(group).filter(\.isDaily)
            let reads = group == .sleep ? ["sleep"] + metrics.map(\.id) : metrics.map(\.id)
            guard !reads.isEmpty else { continue }
            let result = await sync(group, metrics: metrics, trigger: trigger)
            results.append(result)
            if result.outcome == .unavailable { break }  // Locked phone: every other read would fail the same way.
        }
        return results
    }

    private func sync(
        _ group: HealthMetricGroup, metrics: [HealthMetric], trigger: HealthSyncTrigger
    ) async -> MetricGroupResult {
        let started = now()
        guard
            let run = try? store.startRun(
                group, namespace: namespace, trigger: trigger.rawValue, at: started)
        else {
            return MetricGroupResult(
                group: group, outcome: .failed, full: false, changed: 0, failedMetrics: ["log"])
        }
        var changed = 0, failed: [String] = [], anyFull = false
        var outcome = HealthSyncOutcome.success, code: String?
        func record(_ error: Error, _ id: String) {
            if case HealthSourceError.unavailable = error {
                outcome = .unavailable; code = "health-unavailable"; return
            }
            failed.append(id)
            outcome = .failed
            if case HealthSourceError.failed(let reason) = error {
                code = reason
            } else {
                code = (error as? WorkoutError)?.code ?? "metric-read-failed"
            }
        }
        if group == .sleep {
            do {
                let (count, full) = try await syncNights()
                changed += count; anyFull = anyFull || full
            } catch { record(error, "sleep") }
        }
        for metric in metrics where outcome != .unavailable {
            do {
                let (count, full) = try await syncDays(metric)
                changed += count; anyFull = anyFull || full
            } catch { record(error, metric.id) }
        }
        try? store.finishRun(
            run, outcome: outcome, full: anyFull, changed: changed, failed: failed, code: code,
            at: now())
        return MetricGroupResult(
            group: group, outcome: outcome, full: anyFull, changed: changed, failedMetrics: failed)
    }

    /// The first day to read and whether the read is full.
    private func window(_ key: String) throws -> (first: String, start: Date, full: Bool) {
        let timeZone = zone()
        let zoneID = PersonalJournal.storedZoneID(timeZone)
        let today = SleepEnergyCalendar.dayString(now(), zone: timeZone)
        let coverage = try store.coverage(key, namespace: namespace)
        let full =
            coverage.map {
                $0.timeZone != zoneID || now().timeIntervalSince($0.fullAt) > Self.fullEvery
                    || now() < $0.fullAt
            } ?? true
        let first = try SleepEnergyCalendar.nextDay(
            today, adding: -((full ? Self.historyDays : Self.recentDays) - 1))
        return (first, try SleepEnergyCalendar.start(of: first, timeZone: zoneID).date, full)
    }

    private func syncDays(_ metric: HealthMetric) async throws -> (Int, Bool) {
        let (first, start, full) = try window(metric.id)
        let values = try await source.days(metric, from: start, to: now(), zone: zone())
        let changed = try store.replace(
            metric.id, namespace: namespace, from: first, with: values, full: full,
            timeZone: PersonalJournal.storedZoneID(zone()), at: now())
        return (changed, full)
    }

    private func syncNights() async throws -> (Int, Bool) {
        let (first, start, full) = try window("sleep")
        // Start six hours early so a night that began before the window still belongs to its day.
        let pieces = try await source.sleep(from: start.addingTimeInterval(-6 * 3_600), to: now())
        let nights = SleepNights.build(pieces, zone: zone()).filter { $0.day >= first }
        let changed = try store.replaceNights(
            namespace: namespace, from: first, with: nights, full: full,
            timeZone: PersonalJournal.storedZoneID(zone()), at: now())
        return (changed, full)
    }

    /// Reads heart rate for saved and waiting workouts of the last months that have not been read, and
    /// again for recent ones while the Watch may still be sending data. Returns how many were read.
    @discardableResult
    func syncWorkoutHeart(_ workouts: [(sourceID: String, start: Date, end: Date)]) async -> Int {
        let cutoff = now().addingTimeInterval(-Double(Self.heartDays) * 86_400)
        var read = 0
        for workout in workouts where workout.start >= cutoff && workout.end <= now() {
            let last = try? store.heartReadAt(namespace: namespace, sourceID: workout.sourceID)
            if let last, last.timeIntervalSince(workout.end) > Self.heartRefreshAfterEnd {
                continue
            }
            guard
                let minutes = try? await source.workoutHeart(start: workout.start, end: workout.end)
            else { continue }
            try? store.saveWorkoutHeart(
                minutes, namespace: namespace, sourceID: workout.sourceID, workoutEnd: workout.end,
                at: now())
            read += 1
        }
        try? store.removeWorkoutHeart(namespace: namespace, keeping: Set(workouts.map(\.sourceID)))
        return read
    }
}

/// What Data health shows for a group of daily metrics.
struct MetricGroupStatus: Sendable {
    let group: HealthMetricGroup
    let state: HealthFeedState
    let lastSuccess: Date?
    let lastAttempt: Date?
    let metricsWithData: Int
    let metricsTotal: Int
    let failedMetrics: [String]
    let headline: String
    let guidance: String
}

enum MetricStatus {
    static func groups(store: HealthMetricStore, namespace: String, now: Date) throws
        -> [MetricGroupStatus]
    {
        let present = try store.metricsWithData(namespace: namespace)
        let hasNights = try !store.nights(namespace: namespace).isEmpty
        return try HealthMetricGroup.allCases.compactMap { group in
            let metrics = HealthMetricCatalog.group(group).filter {
                $0.isDaily || group == .sleep && $0.id == "sleep.asleep"
            }
            guard !metrics.isEmpty else { return nil }
            let runs = try store.runs(group, namespace: namespace, limit: 30)
            let withData = metrics.filter { $0.isDaily ? present.contains($0.id) : hasNights }.count
            return status(group, runs: runs, withData: withData, total: metrics.count, now: now)
        }
    }

    static func status(
        _ group: HealthMetricGroup, runs: [MetricRun], withData: Int, total: Int, now: Date
    ) -> MetricGroupStatus {
        let success = runs.first { $0.outcome == HealthSyncOutcome.success.rawValue }?.finishedAt
        let state: HealthFeedState
        let headline: String, guidance: String
        let name = group.title.lowercased()
        let latest = runs.first
        switch latest?.outcome {
        case nil:
            state = .neverSynced; headline = "Not synced yet";
            guidance = "Open Pulse to read \(name) from Apple Health."
        case "running":
            let stopped =
                now.timeIntervalSince(latest!.startedAt) >= HealthSyncStatus.interruptedAfter
            state = stopped ? .failing : .syncing
            headline = stopped ? "Sync interrupted" : "Syncing"
            guidance =
                stopped
                ? "The last read stopped. The next sync reads again."
                : "Pulse is reading Apple Health."
        case "unavailable":
            state = .unavailable; headline = "Health unavailable"
            guidance =
                "Apple Health could not be read, usually because the iPhone was locked. Open Pulse with the iPhone unlocked."
        case "failed":
            state = .failing
            headline =
                latest!.failedMetrics.count == 1
                ? "1 metric failed" : "\(latest!.failedMetrics.count) metrics failed"
            guidance = "Pulse keeps the values it already had and tries again on the next sync."
        default:
            if let success, now.timeIntervalSince(success) <= HealthMetricRegistry.syncStaleAfter {
                state = .fresh; headline = "Up to date"
                guidance =
                    withData == 0
                    ? "Apple Health has none of these yet. They appear once your iPhone or Watch records them."
                    : "\(withData) of \(total) have data."
            } else {
                state = .stale; headline = "Sync overdue"
                guidance =
                    "The last successful sync is more than a day old. Open Pulse on your iPhone."
            }
        }
        return MetricGroupStatus(
            group: group, state: state, lastSuccess: success, lastAttempt: latest?.startedAt,
            metricsWithData: withData, metricsTotal: total,
            failedMetrics: latest?.failedMetrics ?? [],
            headline: headline, guidance: guidance)
    }
}
