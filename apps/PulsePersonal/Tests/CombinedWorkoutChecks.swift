import Foundation
import HealthKit

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func rejects(_ code: String, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError where error.code == code { return }
    throw WorkoutError("scenario-failed", "Expected the operation to fail with \(code).")
}

/// One workout recorded by two apps, its totals, and syncs that cannot finish in one run. Generated inputs only.
enum CombinedWorkoutChecks {
    private static let ns = SyntheticHealthChanges.syntheticNamespace
    private static let apple = HealthWorkoutDetail.appleWorkoutID
    private static let strava = "com.example.route-recorder"

    private static func walk(_ id: String, _ start: String, _ end: String) throws
        -> EvidenceObservation
    {
        try SyntheticHealthChanges.workout(
            id, code: "walking", activity: .walk, start: "2026-03-\(start):00-07:00",
            end: "2026-03-\(end):00-07:00", activeSeconds: "1800")
    }

    @MainActor
    static func run(root: URL) async throws -> [String] {
        var passed: [String] = []
        let clock = try EvidenceInstant("2026-03-12T20:00:00-07:00").date
        let zone = TimeZone(identifier: "America/Mazatlan")!
        func open(_ name: String) throws -> PersonalJournal {
            try PersonalJournal(
                root: root.appendingPathComponent(name), now: { clock }, zone: { zone })
        }
        func find(_ journal: PersonalJournal, _ id: String) throws -> WorkoutHistoryEntry {
            let log = try journal.training.log(limit: 200)
            return (log.inbox + log.history).first { $0.evidenceTiming?.key.sourceID == id }!
        }
        func matches(_ journal: PersonalJournal, _ id: String) throws -> [String] {
            try journal.recordings(matching: find(journal, id)).compactMap {
                if case .recording(let entry, _) = $0 {
                    entry.evidenceTiming?.key.sourceID
                } else {
                    nil
                }
            }
        }

        // Apps are named without device identifiers, and only the authorized types are requested.
        let watch = HealthRecordMapping.app(
            bundleID: "com.apple.health.7C0B6E2A-0000-0000-0000-000000000000",
            name: "Someone’s Watch")
        try check(
            watch.id == apple && watch.name == "Apple Workout"
                && HealthRecordMapping.app(bundleID: "com.apple.Health", name: "Health").id
                    == "apple-health-entry"
                && HealthRecordMapping.app(bundleID: strava, name: " Route\u{7} ").name == "Route",
            "Apps are named without device identifiers.")
        let types = HealthKitChangeSource.readTypes.map(\.identifier)
        try check(
            types.contains(HKQuantityTypeIdentifier.activeEnergyBurned.rawValue)
                && types.contains(HKQuantityTypeIdentifier.heartRate.rawValue)
                && types.contains(HKQuantityTypeIdentifier.distanceWalkingRunning.rawValue)
                && !types.contains { $0.lowercased().contains("route") },
            "Totals are requested and routes are not.")
        let empty = HealthWorkoutDetail(
            sourceID: "x", appID: strava, appName: "Route", activeEnergyKilocalories: 0,
            averageHeartRate: .nan)
        try check(
            empty.activeEnergyKilocalories == nil && empty.averageHeartRate == nil,
            "A zero or unusable total is unknown.")
        passed.append("apps_and_totals")

        // The same walk from two apps is proposed; other overlaps are not.
        var journal = try open("pair")
        let source = SyntheticHealthChanges(
            initial: [
                try walk("a", "10T18:00", "10T18:30"), try walk("s", "10T18:01", "10T18:31"),
                try walk("a2", "10T18:05", "10T18:29"),  // same app as "a"
                try walk("late", "10T18:25", "10T19:10"),  // only 5 minutes of "a" are shared
                try walk("unknown", "10T18:00", "10T18:30"),  // no app known
            ],
            details: [
                HealthWorkoutDetail(
                    sourceID: "a", appID: apple, appName: "Apple Workout",
                    activeEnergyKilocalories: 150,
                    averageHeartRate: 118, maximumHeartRate: 140),
                HealthWorkoutDetail(sourceID: "a2", appID: apple, appName: "Apple Workout"),
                HealthWorkoutDetail(
                    sourceID: "s", appID: strava, appName: "Route", activeEnergyKilocalories: 90,
                    distanceMeters: 2_100),
                HealthWorkoutDetail(sourceID: "late", appID: "com.example.third", appName: "Third"),
            ])
        let engine = journal.healthSyncEngine(source: source)
        _ = await engine.sync([.workout], trigger: .test)
        try check(
            Set(try matches(journal, "s")) == ["a", "a2"] && (try matches(journal, "a")) == ["s"]
                && (try matches(journal, "unknown")).isEmpty
                && !(try matches(journal, "late")).contains("a"),
            "Only a different app that covers at least half of the time is proposed.")
        passed.append("recordings_proposed")

        // Combining from the other app's form keeps Apple's recording, counts once and names each value's app.
        try journal.confirmHealthWorkout(
            find(journal, "s"), exercises: [], feeling: .easy, plan: nil, actionID: "combine",
            combineWith: find(journal, "a"))
        let main = try find(journal, "a")
        let facts = try journal.workoutFacts(for: main)
        try check(
            main.revision.phase == .saved && main.revision.feeling == .easy
                && (try journal.history()).map(\.id) == [main.id]
                && (try journal.week(containing: clock)).workouts.count == 1
                && (try journal.trends(namespace: ns)).weeks.last?.sessions == 1,
            "A combined workout counts once everywhere.")
        try check(
            facts
                == WorkoutFacts(
                    apps: ["Apple Workout", "Route"],
                    energy: WorkoutFact(value: 150, app: "Apple Workout"),
                    averageHeartRate: WorkoutFact(value: 118, app: "Apple Workout"),
                    maximumHeartRate: WorkoutFact(value: 140, app: "Apple Workout"),
                    distance: WorkoutFact(value: 2_100, app: "Route")),
            "Each total comes from one app and is never added.")
        _ = await engine.sync([.workout], trigger: .test)
        try check(
            !(try journal.healthReviewQueue()).contains { $0.id == (try? find(journal, "s").id) },
            "A later sync keeps the copy hidden.")
        try rejects("review-decision-chain") {
            try journal.healthSync.recordDuplicate(sessionID: main.id, of: "another", at: clock)
        }
        try journal.undoHealthDuplicate(sessionID: find(journal, "s").id)
        try check(
            try journal.healthReviewQueue().contains { $0.evidenceTiming?.key.sourceID == "s" }
                && journal.workoutFacts(for: main).distance == nil,
            "Undo returns the copy and its totals.")
        passed.append("combine_waiting_recordings")

        // Later totals replace earlier ones, and a deletion in Health removes them.
        await source.set(
            HealthWorkoutDetail(
                sourceID: "a", appID: apple, appName: "Apple Workout", activeEnergyKilocalories: 155
            ))
        try journal.healthSync.database.execute("DELETE FROM anchors")
        _ = await engine.sync([.workout], trigger: .test)
        try check(
            try journal.workoutFacts(for: main).energy?.value == 155,
            "Refreshed totals never conflict with the saved workout.")
        await source.delete(.workout, sourceID: "late")
        _ = await engine.sync([.workout], trigger: .test)
        try check(
            try journal.healthSync.detail(namespace: ns, sourceID: "late") == nil,
            "Deleted workouts lose their totals.")
        passed.append("totals_refresh_and_delete")

        // Both saved: one is hidden, owner details are never lost, and the last copy is never hidden.
        journal = try open("saved")
        let saved = SyntheticHealthChanges(
            initial: [
                try walk("a", "11T07:00", "11T07:30"), try walk("s", "11T07:00", "11T07:30"),
            ],
            details: [
                HealthWorkoutDetail(sourceID: "a", appID: apple, appName: "Apple Workout"),
                HealthWorkoutDetail(sourceID: "s", appID: strava, appName: "Route"),
            ])
        _ = await journal.healthSyncEngine(source: saved).sync([.workout], trigger: .test)
        let squat = try WorkoutExercise(name: "Stretch", loadKg: nil, reps: nil)
        try journal.confirmHealthWorkout(
            find(journal, "a"), exercises: [], feeling: nil, plan: nil, actionID: "a")
        try journal.confirmHealthWorkout(
            find(journal, "s"), exercises: [squat], feeling: nil, plan: nil, actionID: "s")
        try check(
            try journal.week(containing: clock).workouts.count == 2,
            "Two confirmed recordings count twice until combined.")
        let kept = try journal.combineSaved(find(journal, "a"), find(journal, "s"))
        try check(
            kept.evidenceTiming?.key.sourceID == "s"
                && (try journal.history()).map(\.id) == [kept.id]
                && (try journal.week(containing: clock)).workouts.count == 1,
            "The recording with your details stays.")
        try journal.undoHealthDuplicate(sessionID: find(journal, "a").id)
        try journal.apply(
            WorkoutCommand.correctWatch(
                commandId: "feel", sessionId: find(journal, "a").id, expectedRevision: 2,
                exercises: [], feeling: .hard))
        try rejects("duplicate-has-details") {
            try journal.combineSaved(find(journal, "a"), find(journal, "s"))
        }
        passed.append("combine_saved_recordings")

        // Plan links, failed confirmations and a main recording deleted in Health.
        journal = try open("plan")
        let planned = SyntheticHealthChanges(
            initial: [
                try walk("a", "11T07:00", "11T07:30"), try walk("s", "11T07:00", "11T07:30"),
            ],
            details: [
                HealthWorkoutDetail(sourceID: "a", appID: apple, appName: "Apple Workout"),
                HealthWorkoutDetail(
                    sourceID: "s", appID: strava, appName: "Route", distanceMeters: 900),
            ])
        let planEngine = journal.healthSyncEngine(source: planned)
        _ = await planEngine.sync([.workout], trigger: .test)
        try rejects("command-conflict") {
            // The action ID already belongs to another request, so the confirmation fails.
            try journal.apply(
                WorkoutCommand.saveManual(
                    commandId: "taken", sessionId: "m", activity: .soccer,
                    startedAt: "2026-03-01T10:00:00-07:00"))
            try journal.confirmHealthWorkout(
                find(journal, "a"), exercises: [], feeling: nil, plan: nil, actionID: "taken",
                combineWith: find(journal, "s"))
        }
        try check(
            try journal.healthSync.duplicateDecisions().isEmpty
                && journal.healthReviewQueue().count == 2,
            "A failed confirmation hides nothing.")
        try journal.healthSync.recordDuplicate(
            sessionID: find(journal, "s").id, of: find(journal, "a").id, at: clock)
        try check(
            try journal.healthReviewQueue().count == 1,
            "The copy is hidden while its main recording waits.")
        await planned.delete(.workout, sourceID: "a")
        _ = await planEngine.sync([.workout], trigger: .test)
        try check(
            try journal.healthReviewQueue().map { $0.evidenceTiming?.key.sourceID } == ["s"],
            "Deleting the main recording brings the copy back.")
        let item = try TrainingPlanSession(
            id: "p", activity: .walk, start: "2026-03-11T07:00:00-07:00",
            end: "2026-03-11T08:00:00-07:00")
        _ = try journal.training.applyPlanCommand(.accept(actionID: "p", session: item))
        let window = try EvidenceWindow(
            start: "2026-03-11T00:00:00-07:00", end: "2026-03-12T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        try journal.confirmHealthWorkout(
            find(journal, "s"), exercises: [], feeling: nil,
            plan: journal.training.trainingPlan(in: window).items[0], actionID: "s")
        await planned.add(try walk("b", "11T07:00", "11T07:30"))
        await planned.set(
            HealthWorkoutDetail(
                sourceID: "b", appID: apple, appName: "Apple Workout", activeEnergyKilocalories: 70)
        )
        _ = await planEngine.sync([.workout], trigger: .test)
        try journal.confirmHealthWorkout(
            find(journal, "b"), exercises: [], feeling: nil, plan: nil, actionID: "b")
        let planMain = try journal.combineSaved(find(journal, "b"), find(journal, "s"))
        try check(
            planMain.evidenceTiming?.key.sourceID == "s"
                && (try journal.workoutFacts(for: planMain)).energy?.value == 70
                && (try journal.workoutFacts(for: planMain)).distance?.value == 900
                && (try journal.trends(namespace: ns)).plan.completed == 1,
            "The recording linked to a plan stays and gains the other's totals.")
        passed.append("combine_plan_failure_deletion")

        // An entry typed by the owner gains the totals of the copy it replaces; paging skips hidden rows exactly.
        journal = try open("paging")
        var many: [EvidenceObservation] = [], about: [HealthWorkoutDetail] = []
        for day in 1...9 {
            many.append(try walk("a\(day)", "0\(day)T07:00", "0\(day)T07:30"));
            about.append(
                HealthWorkoutDetail(
                    sourceID: "a\(day)", appID: apple, appName: "Apple Workout",
                    activeEnergyKilocalories: 100))
            many.append(try walk("s\(day)", "0\(day)T07:00", "0\(day)T07:30"));
            about.append(HealthWorkoutDetail(sourceID: "s\(day)", appID: strava, appName: "Route"))
        }
        many.append(try walk("typed", "10T09:00", "10T09:30"));
        about.append(
            HealthWorkoutDetail(
                sourceID: "typed", appID: apple, appName: "Apple Workout",
                activeEnergyKilocalories: 81))
        _ = await journal.healthSyncEngine(
            source: SyntheticHealthChanges(initial: many, details: about)
        ).sync([.workout], trigger: .test)
        for day in 1...9 {
            for prefix in ["a", "s"] {
                try journal.confirmHealthWorkout(
                    find(journal, "\(prefix)\(day)"), exercises: [], feeling: nil, plan: nil,
                    actionID: "\(prefix)\(day)")
            }
            try journal.combineSaved(find(journal, "a\(day)"), find(journal, "s\(day)"))
        }
        let pages = try [
            journal.history(limit: 4), journal.history(limit: 4, offset: 4),
            journal.history(limit: 4, offset: 8),
        ]
        try check(
            pages.map(\.count) == [4, 4, 1] && Set(pages.flatMap { $0 }.map(\.id)).count == 9,
            "Paging shows each combined workout once.")
        try journal.apply(
            WorkoutCommand.saveManual(
                commandId: "mine", sessionId: "mine", activity: .walk,
                startedAt: "2026-03-10T09:00:00-07:00", durationMinutes: 30))
        let mine = try journal.history().first { $0.id == "mine" }!
        try journal.markHealthDuplicate(find(journal, "typed"), of: mine)
        try check(
            try journal.workoutFacts(for: mine).energy
                == WorkoutFact(value: 81, app: "Apple Workout"),
            "Your entry shows the copy's totals.")
        passed.append("paging_and_owner_entries")

        // Only the last 30 days are asked about. Older workouts wait apart, even behind a very long history.
        journal = try open("window")
        var long: [EvidenceObservation] = [], apps: [HealthWorkoutDetail] = []
        func add(_ id: String, _ date: Date, app: String = apple) throws {
            long.append(
                try SyntheticHealthChanges.workout(
                    id, code: "walking", activity: .walk,
                    start: EvidenceInstant(date: date).original,
                    end: EvidenceInstant(date: date.addingTimeInterval(1_800)).original,
                    activeSeconds: "1800"))
            apps.append(HealthWorkoutDetail(sourceID: id, appID: app, appName: app))
        }
        // Today is March 12, so the window starts on February 10 at local midnight.
        let edge = try EvidenceInstant("2026-02-10T00:00:00-07:00").date
        try add("inside", edge); try add("outside", edge.addingTimeInterval(-1));
        try add("recent", clock.addingTimeInterval(-86_400))
        for index in 0..<430 {
            try add("old\(index)", edge.addingTimeInterval(-Double(index + 2) * 43_200))
        }
        try add("old-twin", edge.addingTimeInterval(-Double(429 + 2) * 43_200), app: strava)
        _ = await journal.healthSyncEngine(
            source: SyntheticHealthChanges(initial: long, details: apps)
        ).sync([.workout], trigger: .test)
        try check(
            try journal.healthReviewQueue().map { $0.evidenceTiming?.key.sourceID } == [
                "recent", "inside",
            ]
                && journal.olderHealthReviewCount() == 432
                && journal.trends(namespace: ns).pendingReviews == 2,
            "The review window is 30 local days.")
        let older = try journal.olderHealthReviews(limit: 500)
        try check(
            older.count == 432 && older.first?.evidenceTiming?.key.sourceID == "outside"
                && (try journal.olderHealthReviews(limit: 50)).count == 50,
            "Older workouts stay reachable.")
        let twin = older.first { $0.evidenceTiming?.key.sourceID == "old-twin" }!
        let original = older.first { $0.evidenceTiming?.key.sourceID == "old429" }!
        try check(
            try journal.recordings(matching: twin).map(\.id) == ["recording-" + original.id],
            "Old recordings still find their copy.")
        try journal.confirmHealthWorkout(
            twin, exercises: [], feeling: nil, plan: nil, actionID: "old", combineWith: original)
        try check(
            try journal.healthDuplicates().map(\.imported.id) == [twin.id]
                && journal.olderHealthReviewCount() == 430
                && journal.history().map(\.id) == [original.id],
            "An old workout counts only after it is confirmed, and can be undone.")
        passed.append("review_window")

        // A partial first read is not "up to date"; unreadable records and huge deletions do not block a metric.
        journal = try open("sync")
        let bulk = try (0..<9).map {
            try SyntheticHealthChanges.quantity(
                .hrvSDNN, "q\($0)", value: "40", at: "2026-03-0\($0 + 1)T08:00:00-07:00")
        }
        let slow = SyntheticHealthChanges(initial: bulk)
        func limited() -> HealthSyncEngine {
            HealthSyncEngine(
                store: journal.training, state: journal.healthSync, source: slow, now: { clock },
                pageLimit: 2, maxPagesPerRun: 2)
        }
        func hrv() throws -> HealthFeedStatus {
            try journal.healthStatus(namespace: ns).first { $0.spec.family == .hrvSDNN }!
        }
        let partial = await limited().sync([.hrvSDNN], trigger: .test)
        try check(
            partial[0].incomplete && (try hrv()).state == .catchingUp
                && (try hrv()).headline == "Reading history", "A partial read says so.")
        var rounds = 1
        while await limited().sync([.hrvSDNN], trigger: .test)[0].incomplete {
            rounds += 1; try check(rounds < 10, "Partial reads finish.")
        }
        try check(
            try hrv().state == .fresh && hrv().sampleCount == 9, "Reading continues to the end.")
        passed.append("partial_history")

        for index in 0..<6 {
            await slow.add(
                try SyntheticHealthChanges.quantity(
                    .hrvSDNN, "bad\(index)", value: "41", at: "2026-03-11T0\(index):00:00-07:00"))
        }
        await slow.markUnreadable(Set((0..<6).map { "bad\($0)" }))
        await slow.add(
            try SyntheticHealthChanges.quantity(
                .hrvSDNN, "good", value: "42", at: "2026-03-12T08:00:00-07:00"))
        let skipping = await journal.healthSyncEngine(source: slow).sync([.hrvSDNN], trigger: .test)
        try check(
            skipping[0].outcome == .success && skipping[0].skipped == 6
                && (try hrv()).sampleCount == 10
                && (try hrv()).guidance.contains("couldn’t read"),
            "Unreadable records are passed over and reported.")
        for index in 0..<4 {
            await slow.add(
                try SyntheticHealthChanges.quantity(
                    .hrvSDNN, "worse\(index)", value: "41", at: "2026-03-11T1\(index):00:00-07:00"))
        }
        await slow.markUnreadable(Set((0..<4).map { "worse\($0)" }))
        let allBad = HealthSyncEngine(
            store: journal.training, state: journal.healthSync, source: slow, now: { clock },
            pageLimit: 2, maxPagesPerRun: 9)
        let passedOver = await allBad.sync([.hrvSDNN], trigger: .test)
        try check(
            passedOver[0].outcome == .success && passedOver[0].skipped == 4
                && !passedOver[0].incomplete, "Full pages of unreadable records still move on.")
        passed.append("unreadable_records")

        for index in 0..<900 {
            await slow.add(
                try SyntheticHealthChanges.quantity(
                    .restingHeartRate, "r\(index)", value: "55",
                    at: String(
                        format: "2026-02-%02dT%02d:%02d:00-07:00", 1 + index % 28, index % 24,
                        index % 60)))
        }
        let big = journal.healthSyncEngine(source: slow)
        _ = await big.sync([.restingHeartRate], trigger: .test)
        for index in 0..<900 { await slow.delete(.restingHeartRate, sourceID: "r\(index)") }
        // All 900 deletions arrive in one read, and the process stops after the first part.
        let wide = HealthSyncEngine(
            store: journal.training, state: journal.healthSync, source: slow, now: { clock },
            pageLimit: 500)
        let flood = FloodSource(base: slow)
        let burst = HealthSyncEngine(
            store: journal.training, state: journal.healthSync, source: flood, now: { clock },
            pageLimit: 500)
        var parts = 0
        burst.afterAnchorSaved = { _ in
            parts += 1;
            if parts == 2 { throw WorkoutError("simulated-crash", "Stop between parts.") }
        }
        let stopped = await burst.sync([.restingHeartRate], trigger: .test)
        func resting() throws -> Int {
            try journal.healthStatus(namespace: ns).first { $0.spec.family == .restingHeartRate }!
                .sampleCount
        }
        try check(
            stopped[0].outcome == .failed && (try resting()) == 500,
            "The first part of a large deletion is kept.")
        burst.afterAnchorSaved = { _ in }
        let resumed = await burst.sync([.restingHeartRate], trigger: .test)
        try check(
            resumed[0].outcome == .success && !resumed[0].anchorReset && (try resting()) == 0,
            "The rest is applied on the next sync.")
        _ = wide
        passed.append("large_deletion_in_parts")

        // Version 1 sync logs, with and without the decisions table, keep their contents.
        for withDecisions in [true, false] {
            let file = root.appendingPathComponent("v1-\(withDecisions).sqlite")
            do {
                let old = try SQLiteDatabase(file: file)
                try old.execute(
                    """
                    CREATE TABLE anchors (feed_id TEXT NOT NULL, token TEXT NOT NULL, anchor BLOB NOT NULL, saved_at REAL NOT NULL, PRIMARY KEY (feed_id, token));
                    CREATE TABLE runs (id INTEGER PRIMARY KEY AUTOINCREMENT, family TEXT NOT NULL, trigger TEXT NOT NULL, started_at REAL NOT NULL, finished_at REAL,
                        outcome TEXT NOT NULL, pages INTEGER NOT NULL DEFAULT 0, added INTEGER NOT NULL DEFAULT 0, existing INTEGER NOT NULL DEFAULT 0,
                        removed INTEGER NOT NULL DEFAULT 0, anchor_reset INTEGER NOT NULL DEFAULT 0, error_code TEXT, message TEXT);
                    INSERT INTO runs (family, trigger, started_at, finished_at, outcome, added) VALUES ('workout', 'test', 1.5, 2.5, 'success', 7);
                    INSERT INTO anchors VALUES ('f', 't', x'01', 1.5);
                    """)
                if withDecisions {
                    try old.execute(
                        """
                        CREATE TABLE review_decisions (session_id TEXT PRIMARY KEY NOT NULL, decision TEXT NOT NULL, target_session_id TEXT NOT NULL, decided_at REAL NOT NULL);
                        INSERT INTO review_decisions VALUES ('copy', 'duplicate', 'main', 1.5);
                        """)
                }
                try old.execute(
                    "PRAGMA application_id = \(HealthSyncStateStore.applicationID); PRAGMA user_version = 1;"
                )
            }
            for _ in 0..<2 {
                let state = try HealthSyncStateStore(file: file)
                let runs = try state.runs(family: .workout)
                try check(
                    runs.count == 1 && runs[0].added == 7 && runs[0].skipped == 0
                        && !runs[0].incomplete
                        && (try state.anchor(feedID: "f", token: "t")) == Data([1])
                        && (try state.duplicateDecisions())
                            == (withDecisions ? ["copy": "main"] : [:]),
                    "Version 1 sync logs keep their contents.")
            }
        }
        passed.append("sync_log_migration")
        return passed
    }
}

/// Reports every pending deletion in one read, as HealthKit can.
private struct FloodSource: HealthChangeSource {
    let base: SyntheticHealthChanges
    var namespace: String { base.namespace }
    func changes(for family: EvidenceFamily, since anchor: Data?, limit: Int) async throws
        -> HealthChangeBatch
    {
        try await base.changes(for: family, since: anchor, limit: 10_000)
    }
}
