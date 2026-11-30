import Foundation

private struct ReviewCheckFailure: Error { let message: String }
private func expectReview(_ value: Bool, _ message: String) throws {
    if !value { throw ReviewCheckFailure(message: message) }
}
private func rejectReview(_ body: () throws -> Void) throws {
    do { try body() } catch is WorkoutError { return }
    throw ReviewCheckFailure(message: "Invalid review data was accepted")
}
private func workout(
    _ id: String, at: String, minutes: Int? = nil, imported: Bool = false,
    pending: Bool = false, removed: Bool = false, timing: WorkoutEvidenceTiming? = nil
) throws -> WorkoutHistoryEntry {
    let observation =
        imported
        ? try WatchObservation(
            externalId: "synthetic-source-" + id, activity: .strength, startedAt: at,
            durationMinutes: minutes) : nil
    let revision = try WorkoutRevision(
        version: imported && !pending ? 2 : 1,
        phase: pending ? .review : .saved,
        action: pending ? .receive : imported ? .review : .create,
        activity: .strength, startedAt: at, durationMinutes: minutes, exercises: [], feeling: nil)
    return WorkoutHistoryEntry(
        id: id, origin: imported ? "apple-watch" : "manual", revision: revision,
        observation: observation, evidenceTiming: timing, sourceRemoved: removed)
}
private func plan(
    _ id: String, start: String, end: String, workoutID: String? = nil,
    cancelled: Bool = false, embedded: WorkoutHistoryEntry? = nil
) throws -> TrainingPlanItem {
    TrainingPlanItem(
        session: try TrainingPlanSession(
            id: id, activity: .strength, start: start, end: end, strengthFocus: "push"),
        version: cancelled || workoutID != nil ? 2 : 1, workoutID: workoutID,
        isCancelled: cancelled, workout: embedded)
}
private let captured = "2035-02-22T23:59:59-07:00"

@main struct WeeklyReviewChecks {
    static func main() throws {
        let window = try WeeklyReviewWindow(
            startDay: "2035-02-19", throughDay: "2035-02-22", timeZone: "America/Mazatlan")
        try expectReview(
            window.days.count == 7 && window.endDay == "2035-02-25"
                && window.elapsedEnd.canonical.hasPrefix("2035-02-23T07:00:00"),
            "Incorrect inclusive-through/half-open boundaries")
        let spring = try WeeklyReviewWindow(
            startDay: "2024-03-04", throughDay: "2024-03-10", timeZone: "America/Los_Angeles")
        try expectReview(
            spring.end.date.timeIntervalSince(spring.start.date) == 167 * 3600,
            "A DST week was treated as7 fixed24-hour days")
        try rejectReview {
            _ = try WeeklyReviewWindow(
                startDay: "2035-02-19", throughDay: "2035-02-26", timeZone: window.timeZone)
        }
        var groups = ["local-midnight-and-dst-calendar-window"]

        let a = try workout("manual-a", at: "2035-02-19T10:00:00-07:00", minutes: 30)
        let bTiming = try WorkoutEvidenceTiming(
            key: EvidenceObjectKey(
                namespace: "synthetic-review", family: .workout, sourceID: "native-b"),
            sourceStartedAt: "2035-02-20T11:00:00-07:00",
            sourceEndedAt: "2035-02-20T12:06:00-07:00", durationSeconds: "3901.25")
        let b = try workout(
            "native-b", at: "2035-02-20T11:00:00-07:00", imported: true, timing: bTiming)
        let cTiming = try WorkoutEvidenceTiming(
            key: EvidenceObjectKey(
                namespace: "synthetic-review", family: .workout, sourceID: "unknown-c"),
            sourceStartedAt: "2035-02-21T09:00:00-07:00",
            sourceEndedAt: "2035-02-21T11:00:00-07:00", durationSeconds: nil)
        let c = try workout(
            "unknown-c", at: "2035-02-21T09:00:00-07:00", imported: true, timing: cTiming)
        let d = try workout(
            "removed-d", at: "2035-02-22T07:00:00-07:00", minutes: 65, imported: true, removed: true
        )
        let pending = try workout(
            "pending-e", at: "2035-02-22T12:00:00-07:00", minutes: 20, imported: true, pending: true
        )
        let future = try workout("future-f", at: "2035-02-23T10:00:00-07:00", minutes: 40)
        let edge = try workout(
            "precise-edge", at: "2035-02-19T07:00:00.000000000000000000000001Z", minutes: 1)
        let outside = try workout("outside-embedded", at: "2035-02-18T10:00:00-07:00", minutes: 60)
        let missingInWeek = try workout(
            "inweek-missing", at: "2035-02-20T15:00:00-07:00", minutes: 30)
        let records = [
            WeeklyReviewWorkoutRecord(entry: a),
            WeeklyReviewWorkoutRecord(entry: b, linkedPlanID: "p1"),
            WeeklyReviewWorkoutRecord(entry: c),
            WeeklyReviewWorkoutRecord(entry: d, linkedPlanID: "prior-week-plan"),
            WeeklyReviewWorkoutRecord(entry: pending),
            WeeklyReviewWorkoutRecord(entry: future, linkedPlanID: "p4"),
            WeeklyReviewWorkoutRecord(entry: edge), WeeklyReviewWorkoutRecord(entry: a),
        ]
        let plans = try [
            plan(
                "p1", start: "2035-02-19T10:00:00-07:00", end: "2035-02-19T11:00:00-07:00",
                workoutID: b.id, embedded: b),
            plan("p2", start: "2035-02-20T12:00:00-07:00", end: "2035-02-20T13:00:00-07:00"),
            plan(
                "p3", start: "2035-02-21T10:00:00-07:00", end: "2035-02-21T11:00:00-07:00",
                cancelled: true),
            plan(
                "p4", start: "2035-02-22T14:00:00-07:00", end: "2035-02-22T15:00:00-07:00",
                workoutID: future.id, embedded: future),
            plan(
                "p5", start: "2035-02-22T16:00:00-07:00", end: "2035-02-22T17:00:00-07:00",
                workoutID: outside.id, embedded: outside),
            plan(
                "p6", start: "2035-02-22T18:00:00-07:00", end: "2035-02-22T19:00:00-07:00",
                workoutID: missingInWeek.id, embedded: missingInWeek),
            plan("p7", start: "2035-02-23T10:00:00-07:00", end: "2035-02-23T11:00:00-07:00"),
            plan("p8", start: "2035-02-22T23:30:00-07:00", end: "2035-02-23T00:30:00-07:00"),
        ]
        let diaryStore = try SleepEnergyStore(inMemory: ())
        _ = try diaryStore.apply(
            .record(
                actionID: "synthetic.monday",
                entry: SleepEnergyEntry(
                    morningDay: "2035-02-19", timeZone: window.timeZone, energy: 2,
                    estimatedBedtime: "2035-02-18T23:00:00-07:00",
                    estimatedWakeTime: "2035-02-19T06:00:00-07:00")),
            recordedAt: "2035-02-19T08:00:00-07:00")
        _ = try diaryStore.apply(
            .record(
                actionID: "synthetic.wednesday",
                entry: SleepEnergyEntry(
                    morningDay: "2035-02-21", timeZone: window.timeZone, energy: 4,
                    estimatedWakeTime: "2035-02-21T07:00:00-07:00")),
            recordedAt: "2035-02-21T08:00:00-07:00")
        _ = try diaryStore.apply(
            .record(
                actionID: "synthetic.thursday",
                entry: SleepEnergyEntry(
                    morningDay: "2035-02-22", timeZone: window.timeZone, energy: 3)),
            recordedAt: "2035-02-22T18:00:00-07:00")
        _ = try diaryStore.apply(
            .record(
                actionID: "synthetic.friday-future",
                entry: SleepEnergyEntry(
                    morningDay: "2035-02-23", timeZone: window.timeZone, energy: 5)),
            recordedAt: "2035-02-23T18:00:00-07:00")
        let diary = try diaryStore.week(starting: window.startDay)
        let training = try WeeklyReviewTrainingInput(
            workouts: records, plans: plans, capturedAt: captured)
        let result = try WeeklyReview.build(window: window, training: training, diary: diary)
        let t = result.training!, j = result.diary!
        try expectReview(
            t.savedWorkoutCount == 5 && t.pendingReviewCount == 1
                && t.unlinkedSavedWorkoutCount == 3,
            "Actuals were duplicated, planned by coincidence, or future/pending rows counted as saved"
        )
        try expectReview(
            t.knownDurationSeconds == "5761.25" && t.knownDurationCount == 3
                && t.unknownDurationCount == 2 && t.sourceRemovedCount == 1,
            "Duration guessed from elapsed time, rounded, or counted after source withdrawal")
        try expectReview(
            t.planCount == 8 && t.elapsedPlanCount == 6 && t.elapsedCancelledPlanCount == 1
                && t.elapsedUnlinkedPlanCount == 1
                && t.elapsedLinkedThisWeekCount == 1 && t.elapsedLinkedOutsideElapsedCount == 1
                && t.elapsedLinkedOutsideWindowCount == 1
                && t.elapsedLinkedUnavailableCount == 1 && t.upcomingPlanCount == 2,
            "Plan outcomes collapsed distinct time/link states")
        let allPlans = result.days.flatMap(\.plans)
        try expectReview(
            allPlans.first { $0.id == "p5" }?.status == .linkedOutsideWindow
                && allPlans.first { $0.id == "p6" }?.status == .linkedUnavailable,
            "Embedded outside proof was lost or in-week missing proof was invented")
        try expectReview(
            allPlans.first { $0.id == "p8" }?.status == .upcoming,
            "A session spanning the elapsed end was called elapsed")
        try expectReview(
            j.elapsedDayCount == 4 && j.reportedMorningCount == 3 && j.missingMorningCount == 1
                && j.estimatedWindowCount == 1 && j.wakeOnlyCount == 1 && j.bedtimeOnlyCount == 0
                && j.energyOnlyCount == 1,
            "Diary coverage invented endpoints, future ratings or missing future mornings")
        try expectReview(
            j.energyCounts.map(\.count) == [0, 1, 1, 1, 0] && result.days[4].diary == nil
                && result.days[4].diaryState == .upcoming,
            "Ordinal counts or elapsed diary labels were wrong")
        try expectReview(
            result.days[1].workouts.first?.sourceID == "native-b"
                && result.days[2].diary?.revision == 1
                && result.diaryAsOfSequence == 4 && result.trainingCapturedAt != nil,
            "Revision/source markers were lost")
        groups.append("independent-golden-cross-source-counts-duration-links-and-coverage")

        let reordered = try WeeklyReview.build(
            window: window,
            training: WeeklyReviewTrainingInput(
                workouts: Array(records.reversed()), plans: Array(plans.reversed()),
                capturedAt: captured), diary: diary)
        try expectReview(reordered == result, "Dictionary or delivery ordering changed the review")
        let noDiary = try WeeklyReview.build(window: window, training: training, diary: nil)
        try expectReview(
            noDiary.training == result.training && noDiary.diary == nil
                && noDiary.days[0].diaryState == .unavailable,
            "Unavailable diary erased training or became zero evidence")
        let noTraining = try WeeklyReview.build(window: window, training: nil, diary: diary)
        try expectReview(
            noTraining.training == nil && noTraining.diary == result.diary
                && noTraining.days.allSatisfy { $0.workouts.isEmpty && $0.plans.isEmpty },
            "Unavailable training erased diary or invented training")
        groups.append("deterministic-order-and-independent-unavailable-sources")

        let before = try workout(
            "before-elapsed", at: "2035-02-23T06:59:59.999999999999999999999999Z", minutes: 1)
        let exactEnd = try workout(
            "at-elapsed-end", at: "2035-02-23T07:00:00.000000000000000000000001Z", minutes: 1)
        let beforeWeek = try workout(
            "before-week", at: "2035-02-19T06:59:59.999999999999999999999999Z", minutes: 1)
        let weekEnd = try workout(
            "at-week-end", at: "2035-02-26T07:00:00.000000000000000000000001Z", minutes: 1)
        let boundary = try WeeklyReview.build(
            window: window,
            training: WeeklyReviewTrainingInput(
                workouts: [before, exactEnd, beforeWeek, weekEnd].map {
                    WeeklyReviewWorkoutRecord(entry: $0)
                }, plans: [], capturedAt: captured), diary: nil)
        try expectReview(
            boundary.training?.savedWorkoutCount == 1
                && boundary.training?.knownDurationSeconds == "60"
                && boundary.days[3].workouts.count == 1 && boundary.days[4].workouts.count == 1
                && boundary.days.flatMap(\.workouts).count == 2,
            "Whole-second membership rounded high-precision legacy starts")
        groups.append("half-open-whole-second-membership-beyond-18-fractions")

        let nfc = "work-Caf\u{00e9}", nfd = "work-Cafe\u{0301}", pnfc = "plan-Caf\u{00e9}",
            pnfd = "plan-Cafe\u{0301}"
        let wnfc = try workout(nfc, at: "2035-02-19T10:00:00-07:00", minutes: 10)
        let wnfd = try workout(nfd, at: "2035-02-19T10:00:00-07:00", minutes: 15)
        let unicodePlans = try [
            plan(
                pnfc, start: "2035-02-19T10:00:00-07:00", end: "2035-02-19T11:00:00-07:00",
                workoutID: nfc, embedded: wnfc),
            plan(
                pnfd, start: "2035-02-19T10:00:00-07:00", end: "2035-02-19T11:00:00-07:00",
                workoutID: nfd, embedded: wnfd),
        ]
        let unicode = try WeeklyReview.build(
            window: window,
            training: WeeklyReviewTrainingInput(
                workouts: [
                    WeeklyReviewWorkoutRecord(entry: wnfc, linkedPlanID: pnfc),
                    WeeklyReviewWorkoutRecord(entry: wnfd, linkedPlanID: pnfd),
                ], plans: unicodePlans, capturedAt: captured), diary: nil)
        try expectReview(
            unicode.training?.savedWorkoutCount == 2
                && unicode.training?.elapsedLinkedThisWeekCount == 2
                && unicode.training?.knownDurationSeconds == "1500",
            "Canonically equivalent opaque IDs were conflated")
        try expectReview(
            unicode.days[0].workouts.map { Data($0.id.utf8) } == [Data(nfd.utf8), Data(nfc.utf8)],
            "Opaque-ID tie ordering was not byte deterministic")
        let trap = try WeeklyReview.build(
            window: window,
            training: WeeklyReviewTrainingInput(
                workouts: [WeeklyReviewWorkoutRecord(entry: wnfc, linkedPlanID: pnfd)],
                plans: [unicodePlans[0]], capturedAt: captured), diary: nil)
        try expectReview(
            trap.days[0].plans[0].status == .linkedUnavailable,
            "Unicode-equivalent plan IDs formed a false explicit link")
        groups.append("sqlite-binary-unicode-identities-and-link-ties")

        let mixedStore = try SleepEnergyStore(inMemory: ())
        _ = try mixedStore.apply(
            .record(
                actionID: "synthetic.utc",
                entry: SleepEnergyEntry(morningDay: window.startDay, timeZone: "UTC", energy: 3)),
            recordedAt: "2035-02-19T18:00:00Z")
        try rejectReview {
            _ = try WeeklyReview.build(
                window: window, training: training,
                diary: mixedStore.week(starting: window.startDay))
        }
        try rejectReview {
            _ = try WeeklyReview.build(
                window: window,
                training: WeeklyReviewTrainingInput(
                    workouts: [
                        WeeklyReviewWorkoutRecord(entry: a),
                        WeeklyReviewWorkoutRecord(
                            entry: workout(a.id, at: a.revision.startedAt, minutes: 31)),
                    ], plans: [], capturedAt: captured), diary: nil)
        }
        let repeatedOwner = try plan(
            "another-plan", start: "2035-02-20T10:00:00-07:00", end: "2035-02-20T11:00:00-07:00",
            workoutID: b.id, embedded: b)
        try rejectReview {
            _ = try WeeklyReview.build(
                window: window,
                training: WeeklyReviewTrainingInput(
                    workouts: records, plans: [plans[0], repeatedOwner], capturedAt: captured),
                diary: nil)
        }
        groups.append("mixed-zone-conflicting-identity-and-multiple-owner-rejection")
        let output: [String: Any] = [
            "status": "PASS", "groups": groups,
            "golden": [
                "saved_workouts": 5, "known_duration_seconds": "5761.25", "unknown_durations": 2,
                "elapsed_plans": 6, "upcoming_plans": 2, "reported_mornings": 3,
                "elapsed_missing_mornings": 1,
            ],
            "limits": [
                "generated typed facts only", "pure read-only projection",
                "no clinical inference or historical availability claim",
            ],
        ]
        try FileHandle.standardOutput.write(
            contentsOf: JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
                + Data([10]))
    }
}
