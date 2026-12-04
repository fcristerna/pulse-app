import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func instant(_ text: String) throws -> Date { try EvidenceInstant(text).date }

/// Synthetic end-to-end check of the incremental Health sync in the Pulse Personal journal.
/// Every input is generated; no HealthKit, device or network is involved.
@main
enum HealthSyncScenario {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var clock = try instant("2026-03-04T20:00:00-07:00")
        let zone = TimeZone(identifier: "America/Mazatlan")!
        func open() throws -> PersonalJournal {
            try PersonalJournal(root: root, now: { clock }, zone: { zone })
        }
        let ns = SyntheticHealthChanges.syntheticNamespace
        let source = SyntheticHealthChanges()
        var passed: [String] = []
        func status(_ journal: PersonalJournal, _ family: EvidenceFamily) throws -> HealthFeedStatus
        {
            try journal.healthStatus(namespace: ns).first { $0.spec.family == family }!
        }
        func result(_ results: [HealthSyncRunResult], _ family: EvidenceFamily)
            -> HealthSyncRunResult
        {
            results.first { $0.family == family }!
        }
        func pages(_ journal: PersonalJournal) throws -> Int {
            try journal.training.database.rows("SELECT COUNT(*) FROM evidence_pages") {
                $0.integer(0)
            }.first!
        }
        func sessions(_ journal: PersonalJournal) throws -> Int {
            try journal.training.database.rows("SELECT COUNT(*) FROM sessions") { $0.integer(0) }
                .first!
        }

        // Never synced.
        var journal = try open()
        let initial = try journal.healthStatus(namespace: ns)
        try check(
            initial.count == HealthMetricRegistry.live.count
                && initial.allSatisfy { $0.state == .neverSynced },
            "A new journal reports every live metric as never synced.")
        passed.append("never_synced")

        // First read: workouts, resting heart rate, HRV and Cardio Fitness.
        await source.add(
            try SyntheticHealthChanges.workout(
                "w-stairs", code: "stairClimbing", activity: .stairStepper,
                start: "2026-03-03T07:00:00.250-07:00", end: "2026-03-03T07:15:01.750-07:00",
                activeSeconds: "901.5"))
        await source.add(
            try SyntheticHealthChanges.workout(
                "w-walk", code: "walking", activity: .walk,
                start: "2026-03-03T18:00:00-07:00", end: "2026-03-03T18:25:00-07:00",
                activeSeconds: "1500"))
        await source.add(
            try SyntheticHealthChanges.workout(
                "w-strength", code: "traditionalStrengthTraining", activity: .strength,
                start: "2026-03-04T17:00:00-07:00", end: "2026-03-04T18:05:00-07:00",
                activeSeconds: "3900"))
        for (id, value, day) in [("r1", "58", "02"), ("r2", "57", "03"), ("r3", "59", "04")] {
            await source.add(
                try SyntheticHealthChanges.quantity(
                    .restingHeartRate, id, value: value, at: "2026-03-\(day)T08:00:00-07:00"))
        }
        await source.add(
            try SyntheticHealthChanges.quantity(
                .hrvSDNN, "h1", value: "42.5", at: "2026-03-03T08:05:00-07:00"))
        await source.add(
            try SyntheticHealthChanges.quantity(
                .hrvSDNN, "h2", value: "38", at: "2026-03-04T08:05:00-07:00"))
        await source.add(
            try SyntheticHealthChanges.quantity(
                .vo2Max, "v1", value: "41.2", at: "2026-03-01T09:30:00-07:00"))
        var engine = journal.healthSyncEngine(source: source)
        let first = await engine.sync(trigger: .test)
        try check(
            first.allSatisfy { $0.outcome == .success }, "The first sync succeeds for every metric."
        )
        try check(
            result(first, .workout).added == 3 && result(first, .restingHeartRate).added == 3
                && result(first, .hrvSDNN).added == 2 && result(first, .vo2Max).added == 1,
            "The first sync adds each generated record once.")
        let fresh = try journal.healthStatus(namespace: ns)
        try check(
            fresh.allSatisfy { $0.state == .fresh && $0.consecutiveProblems == 0 },
            "Every metric is up to date after the sync.")
        let resting = try status(journal, .restingHeartRate)
        try check(
            resting.sampleCount == 3
                && resting.latestSample == (try instant("2026-03-04T08:00:00-07:00"))
                && !resting.samplesOverdue,
            "Status reports the resting heart-rate count and latest sample.")
        try check(
            (try status(journal, .vo2Max)).samplesOverdue == false,
            "A three-day-old Cardio Fitness estimate is within its interval.")
        passed.append("first_sync")

        // Imported workouts wait for review with their exact source timing.
        var queue = try journal.healthReviewQueue()
        try check(queue.count == 3, "All three workouts wait for review.")
        try check(
            (try journal.history()).isEmpty
                && (try journal.week(containing: clock)).workouts.isEmpty,
            "Workouts awaiting review stay out of History and Week.")
        let stairs = queue.first { $0.revision.activity == .stairStepper }!
        let timing = stairs.evidenceTiming
        try check(
            timing?.durationSeconds == "901.5" && timing?.elapsedSeconds == "901.5"
                && (try timing.map { try EvidenceInstant($0.sourceStartedAt) })
                    == (try EvidenceInstant("2026-03-03T07:00:00.250-07:00"))
                && (try timing.map { try EvidenceInstant($0.sourceEndedAt) })
                    == (try EvidenceInstant("2026-03-03T07:15:01.750-07:00"))
                && stairs.revision.durationMinutes == nil,
            "The exact duration, start and end are kept; no whole-minute duration is invented.")
        passed.append("review_queue_exact_timing")

        // A repeated read with nothing new writes no page.
        let pagesBefore = try pages(journal)
        let replay = await engine.sync(trigger: .test)
        try check(
            replay.allSatisfy { $0.outcome == .success && $0.pages == 0 && $0.added == 0 }
                && (try pages(journal)) == pagesBefore, "A sync with no changes writes nothing.")
        passed.append("empty_replay")

        // Confirming one workout counts it once, with its exact timing.
        let strength = queue.first { $0.revision.activity == .strength }!
        let squat = try WorkoutExercise(name: "Back squat", loadKg: 60, reps: 5)
        try journal.apply(
            WorkoutCommand.review(
                commandId: "review-strength", sessionId: strength.id,
                expectedRevision: 1, exercises: [squat]))
        let afterReview = try journal.week(containing: clock)
        let history = try journal.history()
        try check(
            afterReview.workouts.count == 1 && history.count == 1
                && history[0].evidenceTiming?.durationSeconds == "3900"
                && history[0].revision.exercises == [squat],
            "A reviewed workout appears once in Week and History with its source timing and exercises."
        )
        passed.append("review_counts_once")

        // Later reads add a late, overlapping workout as its own session.
        await source.add(
            try SyntheticHealthChanges.workout(
                "w-late", code: "walking", activity: .walk,
                start: "2026-03-03T17:50:00-07:00", end: "2026-03-03T18:10:00-07:00",
                activeSeconds: "1200"))
        await source.add(
            try SyntheticHealthChanges.quantity(
                .restingHeartRate, "r4", value: "56", at: "2026-03-05T08:00:00-07:00"))
        clock = try instant("2026-03-05T09:00:00-07:00")
        let incremental = await engine.sync(trigger: .test)
        try check(
            result(incremental, .workout).added == 1
                && result(incremental, .restingHeartRate).added == 1
                && result(incremental, .hrvSDNN).pages == 0, "Only new records are read and added.")
        queue = try journal.healthReviewQueue()
        try check(
            queue.count == 3, "A late overlapping workout waits for review as a separate session.")
        passed.append("incremental_late_overlap")

        // Deletions reported by Health: a pending workout leaves the queue; a confirmed one stays in the
        // journal and is marked removed at the source; a quantity sample leaves the metric.
        await source.delete(.workout, sourceID: "w-stairs")
        await source.delete(.workout, sourceID: "w-strength")
        await source.delete(.restingHeartRate, sourceID: "r1")
        let deletion = await engine.sync(trigger: .test)
        try check(
            result(deletion, .workout).removed == 2
                && result(deletion, .restingHeartRate).removed == 1,
            "Each explicit deletion is applied once.")
        queue = try journal.healthReviewQueue()
        try check(
            !queue.contains { $0.revision.activity == .stairStepper } && queue.count == 2,
            "A pending workout deleted in Health leaves the review queue.")
        let kept = try journal.history()
        try check(
            kept.count == 1 && kept[0].sourceRemoved && kept[0].evidenceTiming == nil
                && (try journal.week(containing: try instant("2026-03-04T20:00:00-07:00"))).workouts
                    .count == 1,
            "A confirmed workout deleted in Health stays in the journal and is marked as removed at the source."
        )
        try check(
            (try status(journal, .restingHeartRate)).sampleCount == 3,
            "A deleted sample leaves the metric count.")
        passed.append("explicit_deletions")

        // A record added and deleted before the next read never appears.
        let sessionsBeforeGhost = try sessions(journal)
        await source.add(
            try SyntheticHealthChanges.workout(
                "w-ghost", code: "running", activity: .run,
                start: "2026-03-05T06:00:00-07:00", end: "2026-03-05T06:30:00-07:00",
                activeSeconds: "1800"))
        await source.delete(.workout, sourceID: "w-ghost")
        let ghost = await engine.sync([.workout], trigger: .test)
        try check(
            ghost[0].outcome == .success && ghost[0].added == 0
                && (try sessions(journal)) == sessionsBeforeGhost,
            "A record deleted before it was read creates no workout.")
        passed.append("add_then_delete_in_one_read")

        // Process loss between the anchor write-ahead and the page commit.
        await source.add(
            try SyntheticHealthChanges.quantity(
                .restingHeartRate, "r5", value: "55", at: "2026-03-05T08:30:00-07:00"))
        engine.afterAnchorSaved = { family in
            if family == .restingHeartRate {
                throw WorkoutError("simulated-crash", "Simulated process loss before commit.")
            }
        }
        let crashed = await engine.sync([.restingHeartRate], trigger: .test)
        try check(
            crashed[0].outcome == .failed && crashed[0].errorCode == "simulated-crash"
                && (try status(journal, .restingHeartRate)).sampleCount == 3
                && (try status(journal, .restingHeartRate)).state == .failing,
            "An interrupted commit saves nothing and the metric reports the failure.")
        journal = try open()
        engine = journal.healthSyncEngine(source: source)
        let recovered = await engine.sync([.restingHeartRate], trigger: .test)
        let afterRecovery = try status(journal, .restingHeartRate)
        try check(
            recovered[0].outcome == .success && recovered[0].added == 1 && !recovered[0].anchorReset
                && afterRecovery.sampleCount == 4 && afterRecovery.state == .fresh,
            "After reopening, the next sync resumes from the committed point and adds the record once."
        )
        passed.append("crash_before_commit_recovers")

        // A stopped process leaves a run marked as running.
        _ = try journal.healthSync.startRun(family: .hrvSDNN, trigger: .background, at: clock)
        try check(
            (try status(journal, .hrvSDNN)).state == .syncing,
            "A run that just started reports syncing.")
        clock = clock.addingTimeInterval(5 * 60)
        let stopped = try status(journal, .hrvSDNN)
        try check(
            stopped.state == .failing && stopped.issueCode == "interrupted"
                && stopped.consecutiveProblems == 1,
            "A run left running by a stopped process is reported as interrupted.")
        let resumed = await engine.sync([.hrvSDNN], trigger: .test)
        let hrvRuns = try journal.healthSync.runs(family: .hrvSDNN, limit: 2)
        try check(
            resumed[0].outcome == .success && hrvRuns[1].errorCode == "interrupted"
                && (try status(journal, .hrvSDNN)).state == .fresh,
            "The next sync closes the interrupted run and returns to up to date.")
        passed.append("interrupted_run")

        // Unavailable and failing readers change nothing and report consecutive problems.
        let pagesBeforeFailures = try pages(journal)
        await source.setMode(.unavailable)
        _ = await engine.sync([.vo2Max], trigger: .test)
        let unavailable = try status(journal, .vo2Max)
        try check(
            unavailable.state == .unavailable && unavailable.guidance.contains("unlocked"),
            "An unavailable reader is reported with what to check.")
        await source.setMode(.failing)
        _ = await engine.sync([.vo2Max], trigger: .test)
        _ = await engine.sync([.vo2Max], trigger: .test)
        let failing = try status(journal, .vo2Max)
        try check(
            failing.state == .failing && failing.consecutiveProblems == 3
                && failing.lastSuccess != nil
                && (try pages(journal)) == pagesBeforeFailures,
            "Repeated failures are counted, keep the last success and change no data.")
        await source.setMode(.normal)
        _ = await engine.sync([.vo2Max], trigger: .test)
        try check(
            (try status(journal, .vo2Max)).state == .fresh, "A working reader clears the failure.")
        passed.append("unavailable_and_failing")

        // Staleness and overdue samples.
        clock = clock.addingTimeInterval(30 * 3_600)
        let stale = try status(journal, .workout)
        try check(
            stale.state == .stale && stale.guidance.contains("7 days"),
            "A sync older than a day is stale and explains the signing renewal.")
        clock = try instant("2026-03-20T09:00:00-07:00")
        _ = await engine.sync(trigger: .test)
        let quiet = try status(journal, .restingHeartRate)
        try check(
            quiet.state == .fresh && quiet.samplesOverdue
                && quiet.headline == "Synced, no recent samples",
            "A fresh sync without recent samples says so instead of claiming current data.")
        try check(
            !(try status(journal, .workout)).samplesOverdue,
            "Workouts are events; a quiet period is not a data gap.")
        passed.append("stale_and_overdue")

        // A lost anchor restarts the reader without duplicates. Deletions made before the restart
        // cannot be observed and the status says so; deletions after it are applied.
        let hrvBefore = try status(journal, .hrvSDNN).sampleCount
        try journal.healthSync.database.execute("DELETE FROM anchors")
        await source.delete(.hrvSDNN, sourceID: "h1")
        await source.add(
            try SyntheticHealthChanges.quantity(
                .hrvSDNN, "h3", value: "44", at: "2026-03-19T08:05:00-07:00"))
        let reset = await engine.sync([.hrvSDNN], trigger: .test)
        let afterReset = try status(journal, .hrvSDNN)
        try check(
            reset[0].outcome == .success && reset[0].anchorReset && reset[0].added == 1
                && afterReset.sampleCount == hrvBefore + 1
                && afterReset.guidance.contains("cannot be detected"),
            "A restarted reader adds only the new record, keeps the unobservable deletion and explains it."
        )
        await source.delete(.hrvSDNN, sourceID: "h2")
        let afterResetDeletion = await engine.sync([.hrvSDNN], trigger: .test)
        try check(
            afterResetDeletion[0].removed == 1 && !afterResetDeletion[0].anchorReset
                && (try status(journal, .hrvSDNN)).sampleCount == hrvBefore,
            "Deletions after the restart are applied.")
        passed.append("lost_anchor_restart")

        // Losing the anchor with nothing new re-reads a position the feed has already committed.
        // The restart must still commit and resume, not collide with the earlier page.
        let hrvSettled = try status(journal, .hrvSDNN).sampleCount
        try journal.healthSync.database.execute("DELETE FROM anchors")
        let quietReset = await engine.sync([.hrvSDNN], trigger: .test)
        let afterQuietReset = await engine.sync([.hrvSDNN], trigger: .test)
        try check(
            quietReset[0].outcome == .success && quietReset[0].anchorReset
                && quietReset[0].added == 0
                && quietReset[0].existing > 0 && afterQuietReset[0].outcome == .success
                && afterQuietReset[0].pages == 0 && !afterQuietReset[0].anchorReset
                && (try status(journal, .hrvSDNN)).sampleCount == hrvSettled,
            "A restart with no new data recommits the same position and the next read resumes from it."
        )
        passed.append("lost_anchor_no_changes")

        // Another writer advances the feed between the read and the commit; the engine re-reads once.
        await source.add(
            try SyntheticHealthChanges.quantity(
                .restingHeartRate, "r6", value: "57", at: "2026-03-20T08:00:00-07:00"))
        var interfered = false
        engine.afterAnchorSaved = { [journal] family in
            guard family == .restingHeartRate, !interfered else { return }
            interfered = true
            let feedID = HealthSyncEngine.feedID(namespace: ns, family: .restingHeartRate)
            let feed = try EvidenceFeed(
                id: feedID, namespace: ns, family: .restingHeartRate,
                window: HealthSyncEngine.liveWindow)
            let current = try journal.training.evidenceCheckpoint(feedID: feedID)
            _ = try journal.training.applyEvidencePage(
                EvidencePage(
                    feed: feed, pageID: "external-writer",
                    expectedCheckpoint: current, nextCheckpoint: "external-1", operations: []),
                acceptedAt: clock)
        }
        let restingBefore = try status(journal, .restingHeartRate).sampleCount
        let contended = await engine.sync([.restingHeartRate], trigger: .test)
        try check(
            interfered && contended[0].outcome == .success && contended[0].added == 1
                && (try status(journal, .restingHeartRate)).sampleCount == restingBefore + 1,
            "A concurrent feed advance is retried once without duplicates.")
        engine.afterAnchorSaved = { _ in }
        passed.append("stale_checkpoint_retry")

        // Large reads are split into bounded pages.
        for index in 0..<120 {
            let day = 1 + index % 28
            await source.add(
                try SyntheticHealthChanges.quantity(
                    .hrvSDNN, "bulk-\(index)", value: "\(30 + index % 20)",
                    at: String(
                        format: "2025-02-%02dT%02d:%02d:00-07:00", day, 6 + index % 12, index % 60))
            )
        }
        let bounded = HealthSyncEngine(
            store: journal.training, state: journal.healthSync, source: source,
            now: { clock }, pageLimit: 50)
        let bulk = await bounded.sync([.hrvSDNN], trigger: .test)
        try check(
            bulk[0].outcome == .success && bulk[0].pages == 3 && bulk[0].added == 120,
            "A large read is committed in bounded pages.")
        passed.append("bounded_pages")

        // State persists across reopening, and the sync log refuses foreign databases.
        journal = try open()
        let reopened = try journal.healthStatus(namespace: ns)
        try check(reopened.allSatisfy { $0.lastSuccess != nil }, "The run log survives reopening.")
        let foreign = root.appendingPathComponent("PulsePersonal").appendingPathComponent(
            "workouts.sqlite")
        var refused = false
        do { _ = try HealthSyncStateStore(file: foreign) } catch let error as WorkoutError {
            refused = error.code == "unsupported-schema"
        }
        try check(refused, "The sync log refuses to open another Pulse database.")
        try journal.training.verifyIntegrity()
        passed.append("persistence_and_isolation")

        passed += try await HealthReviewChecks.run(root: root.appendingPathComponent("Review"))
        passed += try await TrendsChecks.run(root: root.appendingPathComponent("Trends"))
        passed += try await CombinedWorkoutChecks.run(root: root.appendingPathComponent("Combined"))
        passed += try await MetricChecks.run(root: root.appendingPathComponent("Metrics"))
        passed += try await ReplicaChecks.run(root: root.appendingPathComponent("Replica"))

        let summary: [String: Any] = ["result": "pass", "checks": passed, "namespace": ns]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
