import Foundation

public enum HealthFeedState: String, Sendable {
    case neverSynced = "never-synced", syncing, catchingUp = "catching-up", fresh, stale,
        unavailable, failing
}

/// What the owner needs to know about one live metric: whether Pulse is reading it,
/// whether the data is current, and what to do when it is not.
public struct HealthFeedStatus: Sendable {
    public let spec: HealthMetricSpec
    public let state: HealthFeedState
    public let lastAttempt: Date?
    public let lastSuccess: Date?
    /// Finished runs since the last success that did not succeed.
    public let consecutiveProblems: Int
    public let issueCode: String?
    public let sampleCount: Int
    public let latestSample: Date?
    /// A metric that a worn watch updates regularly has no sample within its expected interval.
    public let samplesOverdue: Bool
    /// The latest successful run restarted its reader without an anchor.
    public let anchorReset: Bool
    public let headline: String
    public let guidance: String
}

public enum HealthSyncStatus {
    /// A running row older than this belongs to a process that stopped.
    static let interruptedAfter: TimeInterval = 120

    public static func feeds(
        store: WorkoutStore, state: HealthSyncStateStore, namespace: String, now: Date,
        registry: [HealthMetricSpec] = HealthMetricRegistry.live
    ) throws -> [HealthFeedStatus] {
        try registry.map { spec in
            let runs = try state.runs(family: spec.family, limit: 50)
            let samples = try store.liveSampleSummary(namespace: namespace, family: spec.family)
            return status(spec, runs: runs, samples: samples, now: now)
        }
    }

    static func status(
        _ spec: HealthMetricSpec, runs: [HealthSyncRun],
        samples: (count: Int, latest: Date?), now: Date
    ) -> HealthFeedStatus {
        let lastSuccess = runs.first { $0.outcome == HealthSyncOutcome.success.rawValue }
        let finished = runs.drop { $0.outcome == "running" }
        let problems = finished.prefix { $0.outcome != HealthSyncOutcome.success.rawValue }
        let overdue =
            spec.expectedSampleInterval.map { interval in
                samples.latest.map { now.timeIntervalSince($0) > interval } ?? true
            } ?? false
        let successDate = lastSuccess?.finishedAt
        let state: HealthFeedState
        let code: String?
        if let latest = runs.first {
            if latest.outcome == "running" {
                let stopped = now.timeIntervalSince(latest.startedAt) >= interruptedAfter
                state = stopped ? .failing : .syncing
                code = stopped ? "interrupted" : nil
            } else if latest.outcome == HealthSyncOutcome.unavailable.rawValue {
                state = .unavailable; code = latest.errorCode
            } else if latest.outcome == HealthSyncOutcome.failed.rawValue {
                state = .failing; code = latest.errorCode
            } else if latest.incomplete {
                // A partial read never counts as up to date.
                state = .catchingUp; code = nil
            } else if let successDate,
                now.timeIntervalSince(successDate) <= HealthMetricRegistry.syncStaleAfter
            {
                state = .fresh; code = nil
            } else {
                state = .stale; code = nil
            }
        } else {
            state = .neverSynced; code = nil
        }
        let anchorReset = lastSuccess?.anchorReset ?? false
        let (headline, guidance) = advice(
            spec, state: state, code: code, overdue: overdue, anchorReset: anchorReset,
            skipped: runs.contains { $0.skipped > 0 })
        // A stopped process leaves its run marked running; count it with the finished problems.
        let stopped = state == .failing && code == "interrupted" && runs.first?.outcome == "running"
        let problemCount = problems.count + (stopped ? 1 : 0)
        return HealthFeedStatus(
            spec: spec, state: state, lastAttempt: runs.first?.startedAt,
            lastSuccess: successDate, consecutiveProblems: problemCount, issueCode: code,
            sampleCount: samples.count, latestSample: samples.latest, samplesOverdue: overdue,
            anchorReset: anchorReset, headline: headline, guidance: guidance)
    }

    private static func advice(
        _ spec: HealthMetricSpec, state: HealthFeedState, code: String?,
        overdue: Bool, anchorReset: Bool, skipped: Bool
    ) -> (String, String) {
        let name = spec.title.lowercased()
        var result: (String, String)
        switch state {
        case .neverSynced:
            result = (
                "Not synced yet", "Open Pulse on your iPhone to read \(name) from Apple Health."
            )
        case .syncing:
            result = ("Syncing", "Pulse is reading Apple Health.")
        case .catchingUp:
            result = (
                "Reading history",
                "Pulse has not read all of your \(name) yet. Keep Pulse open or tap Sync now until this says up to date."
            )
        case .fresh:
            result =
                overdue
                ? (
                    "Synced, no recent samples",
                    "Apple Health has no recent \(name). The watch may not have been worn. \(spec.note)"
                )
                : ("Up to date", spec.note)
        case .stale:
            result = (
                "Sync overdue",
                "The last successful sync is more than a day old. Open Pulse on your iPhone. If Pulse no longer opens, reinstall it from your Mac: free signing expires every 7 days."
            )
        case .unavailable:
            result = (
                "Health unavailable",
                "Apple Health could not be read, usually because the iPhone was locked. Open Pulse with the iPhone unlocked and check Settings › Health › Data Access & Devices › Pulse Personal."
            )
        case .failing:
            switch code {
            case "interrupted":
                result = (
                    "Sync interrupted",
                    "The last sync stopped before finishing. Nothing partial was saved; the next sync resumes from the last saved point."
                )
            case "health-authorization-needed":
                result = (
                    "Connect Apple Health",
                    "Pulse has not asked for read access yet. Open Data health and tap Connect Apple Health."
                )
            case "evidence-conflict":
                result = (
                    "Record conflict",
                    "A record in Apple Health no longer matches the copy Pulse saved. Pulse keeps its copy and stops this metric until the conflict is reviewed."
                )
            default:
                result = (
                    "Sync failing",
                    "Pulse keeps everything already saved and tries again on the next sync."
                )
            }
        }
        if anchorReset && (state == .fresh || state == .stale) {
            result.1 +=
                " Pulse restarted this reader, so deletions made in Apple Health before the restart cannot be detected."
        }
        if skipped {
            result.1 += " Pulse passed over at least one record it couldn’t read."
        }
        return result
    }
}

extension WorkoutStore {
    /// Current (not removed) live observations for one feed namespace and family.
    func liveSampleSummary(namespace: String, family: EvidenceFamily) throws -> (
        count: Int, latest: Date?
    ) {
        try database.rows(
            """
            SELECT COUNT(*), MAX(o.occurred_at) FROM evidence_objects o
            WHERE o.namespace = ? AND o.family = ?
              AND NOT EXISTS (SELECT 1 FROM evidence_tombstones t WHERE t.object_key = o.object_key)
            """, [.text(namespace), .text(family.rawValue)]
        ) { row in
            let latest: Date?
            if case .text(let key) = try row.value(1) {
                latest = try EvidenceInstant(key + "Z").date
            } else {
                latest = nil
            }
            return (row.integer(0), latest)
        }.first ?? (0, nil)
    }
}
