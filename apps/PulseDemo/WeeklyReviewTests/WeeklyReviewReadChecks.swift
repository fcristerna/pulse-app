import Foundation

private struct ReviewCheckFailure: Error {
    let message: String
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw ReviewCheckFailure(message: message) }
}

@main
struct WeeklyReviewReadChecks {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let location = directory.appendingPathComponent("weekly-training.sqlite")
        let store = try WorkoutStore(file: location)
        let window = try WeeklyReviewWindow(
            startDay: "2035-02-19", throughDay: "2035-02-22", timeZone: "America/Mazatlan")
        let fixtureTime = try EvidenceInstant("2035-02-23T07:15:00Z").date

        func save(_ id: String, _ instant: String, minutes: Int? = nil) throws {
            _ = try store.apply(
                .saveManual(
                    commandId: id + ".save", sessionId: id, activity: .walk,
                    startedAt: instant, durationMinutes: minutes, exercises: []))
        }

        try save("before", "2035-02-19T06:59:59.99999999999999999999Z")
        try save("start", "2035-02-19T00:00:00-07:00", minutes: 42)
        try save("missing-duration", "2035-02-21T07:00:00-07:00")
        try save("inside-precision", "2035-02-26T06:59:59.99999999999999999999Z")
        try save("end", "2035-02-26T07:00:00Z")

        let oldSlot = try TrainingPlanSession(
            id: "plan-before", activity: .walk,
            start: "2035-02-18T20:00:00-07:00", end: "2035-02-18T20:30:00-07:00")
        _ = try store.applyPlanCommand(.accept(actionID: "old.accept", session: oldSlot))
        _ = try store.applyPlanCommand(
            .linkExisting(
                actionID: "old.link", itemID: oldSlot.id,
                expectedVersion: 1, workoutID: "start"))
        let unlinked = try TrainingPlanSession(
            id: "plan-unlinked", activity: .walk,
            start: "2035-02-20T10:00:00-07:00", end: "2035-02-20T10:30:00-07:00")
        _ = try store.applyPlanCommand(.accept(actionID: "unlinked.accept", session: unlinked))
        let inside = try TrainingPlanSession(
            id: "plan-in", activity: .walk,
            start: "2035-02-22T10:00:00-07:00", end: "2035-02-22T10:30:00-07:00")
        _ = try store.applyPlanCommand(.accept(actionID: "in.accept", session: inside))
        _ = try store.applyPlanCommand(
            .linkExisting(
                actionID: "in.link", itemID: inside.id,
                expectedVersion: 1, workoutID: "end"))
        let cancelled = try TrainingPlanSession(
            id: "plan-cancelled", activity: .walk,
            start: "2035-02-24T20:00:00-07:00", end: "2035-02-24T20:30:00-07:00")
        _ = try store.applyPlanCommand(.accept(actionID: "cancelled.accept", session: cancelled))
        _ = try store.applyPlanCommand(
            .cancel(actionID: "cancelled.cancel", itemID: cancelled.id, expectedVersion: 1))

        let sample = try WatchObservation(
            externalId: "demo-source-pending",
            activity: .stairStepper, startedAt: "2035-02-22T14:44:00-07:00", durationMinutes: 25)
        _ = try store.apply(
            .receive(commandId: "pending.receive", sessionId: "pending", observation: sample))

        // Fill the ordinary most-recent page with later sessions. The weekly read must still include its full week.
        for n in 0..<202 { try save("outside-\(n)", "2035-03-01T10:00:00-07:00") }
        let ordinary = try store.log(limit: 200)
        try check(
            !ordinary.history.contains { $0.id == "start" },
            "The pagination control did not exclude the weekly fixture.")
        let priorBytes = try Data(contentsOf: location)
        let read = try store.weeklyReviewTraining(in: window, capturedAt: fixtureTime)
        try check(
            read.workouts.map(\.entry.id) == [
                "start", "missing-duration", "pending", "inside-precision",
            ],
            "The exact week edges were wrong.")
        try check(
            read.workouts[0].linkedPlanID == oldSlot.id,
            "A plan starting before the week lost its link.")
        try check(
            read.workouts[2].entry.revision.phase == .review,
            "The pending workout lost its review phase.")
        try check(
            read.plans.map(\.session.id) == [unlinked.id, inside.id, cancelled.id],
            "Weekly plan scope or order differed.")
        try check(
            read.plans[1].workoutID == "end" && read.plans[1].workout?.id == "end",
            "The distinct outside-week actual reference was lost.")
        try check(
            read.plans[2].isCancelled && read.plans[2].version == 2,
            "Cancelled plan revision was unavailable.")
        try check(
            read.capturedAt == EvidenceInstant(date: fixtureTime).canonical,
            "Capture instant was improperly derived from the date horizon.")
        try check(Data(contentsOf: location) == priorBytes, "The report rewrote training data.")
        let diary = try SleepEnergyStore(inMemory: ())
        let entry = try SleepEnergyEntry(
            morningDay: "2035-02-19", timeZone: window.timeZone, energy: 3)
        _ = try diary.apply(
            .record(actionID: "weekly-diary.first", entry: entry),
            recordedAt: "2035-02-19T10:00:00-07:00")
        let snapshot = try WeeklyReview.build(
            window: window, training: read, diary: diary.week(starting: window.startDay))
        let candidates = Dictionary(
            uniqueKeysWithValues: snapshot.highlightCandidates().map { ($0.kind, $0.evidence) })
        try check(
            candidates[.pendingWorkouts]?.map(\.id) == ["pending"]
                && candidates[.elapsedUnlinkedPlans]?.map(\.id) == [unlinked.id]
                && candidates[.missingWorkoutDuration]?.map(\.id) == ["missing-duration"]
                && candidates[.missingDiaryMornings]?.map(\.day) == Array(window.days[1...3]),
            "The live candidate wiring emitted inaccurate evidence.")
        let missingDiary = try WeeklyReview.build(window: window, training: read, diary: nil)
        try check(
            !missingDiary.highlightCandidates().contains { $0.kind == .missingDiaryMornings },
            "An unavailable diary emitted a false gap.")
        try check(
            WeeklyHighlightPolicy.select(snapshot.highlightCandidates()).map(\.kind) == [
                .pendingWorkouts, .elapsedUnlinkedPlans,
            ],
            "The selected follow-ups differ from the evidence-backed fixture.")
        do {
            _ = try store.weeklyReviewTraining(in: window, limit: 2)
            throw ReviewCheckFailure(
                message: "A capped weekly read returned a partial result as complete.")
        } catch let error as WorkoutError {
            try check(
                error.code == "weekly-source-bound", "Unexpected failure for a capped weekly read.")
        }
        try checkConcurrentRead(directory: directory, window: window)
        let walkthroughStore = try WorkoutStore(
            file: directory.appendingPathComponent("walkthrough.sqlite"))
        try WeeklyReviewFixture.seed(walkthroughStore)
        try WeeklyReviewFixture.seed(walkthroughStore)
        let walkthrough = try walkthroughStore.weeklyReviewTraining(
            in: window, capturedAt: fixtureTime)
        let walkthroughReview = try WeeklyReview.build(
            window: window, training: walkthrough, diary: nil)
        try check(
            walkthroughReview.training?.savedWorkoutCount == 2
                && walkthroughReview.training?.pendingReviewCount == 1
                && walkthroughReview.training?.knownDurationSeconds == "4200"
                && walkthroughReview.training?.elapsedLinkedThisWeekCount == 1
                && walkthroughReview.training?.elapsedUnlinkedPlanCount == 1
                && walkthroughReview.training?.upcomingPlanCount == 1,
            "The production walkthrough fixture cannot seed and replay its joined records.")
        let report: [String: Any] = [
            "status": "PASS", "synthetic_only": true, "outside_page_rows": 202,
            "weekly_workouts": 4, "weekly_plans": 3,
            "checks": [
                "whole-week-beyond-ordinary-page", "exact-exclusive-midnight",
                "cancelled-and-pending-distinct", "cross-boundary-links",
                "capped-reads-refuse-partial",
                "separate-capture-instant", "source-file-bytes-preserved",
                "actual-native-highlight-wiring",
                "cross-table-snapshot-isolation-with-wal-writer",
                "joined-walkthrough-fixture-and-replay",
            ],
        ]
        print(
            String(
                decoding: try JSONSerialization.data(
                    withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
    }

    private static func checkConcurrentRead(directory: URL, window: WeeklyReviewWindow) throws {
        let location = directory.appendingPathComponent("concurrent.sqlite")
        let reader = try WorkoutStore(file: location)
        try reader.database.execute("PRAGMA journal_mode = WAL;")
        let writer = try WorkoutStore(file: location)
        let session = try TrainingPlanSession(
            id: "linked-during-read", activity: .walk,
            start: "2035-02-22T12:00:00-07:00", end: "2035-02-22T12:30:00-07:00")
        _ = try writer.applyPlanCommand(.accept(actionID: "concurrent.accept", session: session))
        _ = try writer.apply(
            .saveManual(
                commandId: "concurrent.workout", sessionId: "linked-actual",
                activity: .walk, startedAt: "2035-02-22T12:02:00-07:00", durationMinutes: 25,
                exercises: []))
        let captured = try reader.weeklyReviewTraining(
            in: window,
            betweenSourceReads: {
                _ = try writer.applyPlanCommand(
                    .linkExisting(
                        actionID: "concurrent.link", itemID: session.id,
                        expectedVersion: 1, workoutID: "linked-actual"))
            })
        try check(
            captured.workouts.first?.linkedPlanID == nil && captured.plans.first?.workoutID == nil
                && captured.plans.first?.version == 1,
            "The read combined two different training revisions.")
        let refreshed = try reader.weeklyReviewTraining(in: window)
        try check(
            refreshed.workouts.first?.linkedPlanID == session.id
                && refreshed.plans.first?.workoutID == "linked-actual"
                && refreshed.plans.first?.version == 2,
            "The fresh snapshot did not reflect the committed link.")
    }
}
