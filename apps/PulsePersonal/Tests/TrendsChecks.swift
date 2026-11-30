import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func near(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-9) -> Bool {
    a.map { abs($0 - b) <= tolerance } ?? false
}

/// The Trends projection against hand-computed values. Generated inputs only.
enum TrendsChecks {
    @MainActor
    static func run(root: URL) async throws -> [String] {
        var passed: [String] = []

        // Quantiles use linear interpolation between closest ranks.
        let ten = (50...59).map(Double.init)
        try check(
            near(TrendRules.quantile(ten, 0.5), 54.5) && near(TrendRules.quantile(ten, 0.25), 52.25)
                && near(TrendRules.quantile(ten, 0.75), 56.75)
                && near(TrendRules.quantile([7], 0.25), 7),
            "Median and quartiles follow linear interpolation.")
        try check(
            TrendRules.baseline(Array(ten.prefix(9))) == nil
                && TrendRules.baseline(ten)?.days == 10,
            "A usual range needs ten daily values.")
        passed.append("trends_quantiles")

        // Twenty-nine days of resting heart rate and HRV ending today, in Mazatlán.
        let zone = TimeZone(identifier: "America/Mazatlan")!
        var clock = try EvidenceInstant("2026-03-31T21:00:00-07:00").date  // Tuesday
        let journal = try PersonalJournal(root: root, now: { clock }, zone: { zone })
        var observations: [EvidenceObservation] = []
        for offset in 0...28 {
            let day = try SleepEnergyCalendar.nextDay("2026-03-03", adding: offset)
            // Values 50...59 repeat; the last day (today) reads 62, above the usual range.
            let rhr = offset == 28 ? "62" : String(50 + offset % 10)
            observations.append(
                try SyntheticHealthChanges.quantity(
                    .restingHeartRate, "r\(offset)", value: rhr, at: day + "T07:30:00-07:00"))
            // Two HRV samples a day average to 40 + offset % 5.
            let base = 40 + offset % 5
            observations.append(
                try SyntheticHealthChanges.quantity(
                    .hrvSDNN, "h\(offset)a", value: "\(base - 2)", at: day + "T06:00:00-07:00"))
            observations.append(
                try SyntheticHealthChanges.quantity(
                    .hrvSDNN, "h\(offset)b", value: "\(base + 2)", at: day + "T20:00:00-07:00"))
        }
        // A late-evening sample belongs to its local day, not the UTC day.
        observations.append(
            try SyntheticHealthChanges.quantity(
                .vo2Max, "v1", value: "40.4", at: "2025-11-02T09:00:00-07:00"))
        observations.append(
            try SyntheticHealthChanges.quantity(
                .vo2Max, "v2", value: "41.2", at: "2026-03-29T23:30:00-07:00"))
        observations.append(
            try SyntheticHealthChanges.quantity(
                .vo2Max, "v-old", value: "38", at: "2025-01-02T09:00:00-07:00"))
        let source = SyntheticHealthChanges(initial: observations)
        _ = await journal.healthSyncEngine(source: source).sync(trigger: .test)
        let ns = SyntheticHealthChanges.syntheticNamespace

        var trends = try journal.trends(namespace: ns)
        let rhr = trends.restingHeartRate
        try check(
            rhr.days.count == 28 && rhr.days.first?.day == "2026-03-04"
                && rhr.latest?.day == "2026-03-31"
                && near(rhr.latest?.value, 62),
            "The chart holds the last 28 local days ending today.")
        // The 28 days before today hold offsets 0...27: values 50...59 with 50...57 three times.
        let expected = (0...27).map { Double(50 + $0 % 10) }.sorted()
        try check(
            rhr.baseline?.days == 28
                && near(rhr.baseline?.median, TrendRules.quantile(expected, 0.5))
                && near(rhr.baseline?.low, TrendRules.quantile(expected, 0.25))
                && near(rhr.baseline?.high, TrendRules.quantile(expected, 0.75))
                && rhr.position == .above && rhr.latestIsRecent,
            "Today's resting heart rate is compared with the 28 days before it.")
        let hrv = trends.heartRateVariability
        try check(
            hrv.days.allSatisfy { $0.samples == 2 } && near(hrv.latest?.value, Double(40 + 28 % 5))
                && hrv.position == .within, "HRV is the mean of each local day's samples.")
        try check(
            trends.fitness.estimates.map(\.day) == ["2025-11-02", "2026-03-29"]
                && near(trends.fitness.latest?.value, 41.2)
                && near(trends.fitness.previous?.value, 40.4),
            "Cardio Fitness keeps the last year of estimates in local days.")
        passed.append("trends_recovery_baseline")

        // A deleted sample leaves the projection; an old latest reading is not compared.
        await source.delete(.restingHeartRate, sourceID: "r28")
        _ = await journal.healthSyncEngine(source: source).sync([.restingHeartRate], trigger: .test)
        trends = try journal.trends(namespace: ns)
        try check(
            trends.restingHeartRate.latest?.day == "2026-03-30"
                && trends.restingHeartRate.position != nil,
            "A sample deleted in Health leaves the trend.")
        clock = try EvidenceInstant("2026-04-03T21:00:00-07:00").date
        trends = try journal.trends(namespace: ns)
        try check(
            !trends.restingHeartRate.latestIsRecent && trends.restingHeartRate.position == nil
                && trends.restingHeartRate.baseline != nil,
            "A reading older than two days is shown without a comparison.")
        clock = try EvidenceInstant("2026-03-31T21:00:00-07:00").date
        passed.append("trends_deletion_and_age")

        // Training weeks: confirmed minutes by kind, exact imported durations, unknown durations, pending excluded.
        try journal.apply(
            WorkoutCommand.saveManual(
                commandId: "m1", sessionId: "m1", activity: .strength,
                startedAt: "2026-03-30T17:00:00-07:00", durationMinutes: 60))
        try journal.apply(
            WorkoutCommand.saveManual(
                commandId: "m2", sessionId: "m2", activity: .soccer,
                startedAt: "2026-03-31T19:00:00-07:00"))
        try journal.apply(
            WorkoutCommand.saveManual(
                commandId: "m3", sessionId: "m3", activity: .hybrid,
                startedAt: "2026-03-25T07:00:00-07:00", durationMinutes: 45))
        let walks = SyntheticHealthChanges(initial: [
            try SyntheticHealthChanges.workout(
                "w1", code: "stairClimbing", activity: .stairStepper,
                start: "2026-03-31T07:00:00-07:00", end: "2026-03-31T07:15:01.500-07:00",
                activeSeconds: "901.5"),
            try SyntheticHealthChanges.workout(
                "w2", code: "walking", activity: .walk,
                start: "2026-03-31T08:00:00-07:00", end: "2026-03-31T08:30:00-07:00",
                activeSeconds: "1800"),
        ])
        _ = await journal.healthSyncEngine(source: walks).sync([.workout], trigger: .test)
        let stairs = try journal.healthReviewQueue().first {
            $0.revision.activity == .stairStepper
        }!
        try journal.confirmHealthWorkout(
            stairs, exercises: [], feeling: nil, plan: nil, actionID: "confirm-stairs")
        trends = try journal.trends(namespace: ns)
        let week = trends.weeks.last!
        try check(
            trends.weeks.count == 6 && week.startDay == "2026-03-30"
                && trends.weeks[4].startDay == "2026-03-23",
            "Six Monday weeks end with the current one.")
        try check(
            near(week.minutes[.strength], 60) && near(week.minutes[.cardio], 901.5 / 60)
                && week.minutes[.sport] == nil
                && week.sessions == 3 && week.sessionsWithoutDuration == 1
                && near(trends.weeks[4].minutes[.hybrid], 45)
                && trends.pendingReviews == 1,
            "Minutes are exact, unknown durations are counted apart and pending imports are excluded."
        )
        passed.append("trends_training_weeks")

        // Plan progress for the current week.
        func accept(_ id: String, _ start: String, _ end: String) throws {
            _ = try journal.training.applyPlanCommand(
                .accept(
                    actionID: "accept-" + id,
                    session:
                        TrainingPlanSession(id: id, activity: .strength, start: start, end: end)))
        }
        try accept("p-done", "2026-03-30T16:30:00-07:00", "2026-03-30T18:30:00-07:00")
        try accept("p-missed", "2026-03-31T06:00:00-07:00", "2026-03-31T06:45:00-07:00")
        try accept("p-cancel", "2026-04-01T17:00:00-07:00", "2026-04-01T18:00:00-07:00")
        try accept("p-next", "2026-04-02T17:00:00-07:00", "2026-04-02T18:00:00-07:00")
        let window = try EvidenceWindow(
            start: "2026-03-30T00:00:00-07:00", end: "2026-04-06T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        let items = try journal.training.trainingPlan(in: window).items
        let done = items.first { $0.session.id == "p-done" }!,
            cancel = items.first { $0.session.id == "p-cancel" }!
        _ = try journal.training.applyPlanCommand(
            .linkExisting(
                actionID: "link-done", itemID: done.session.id,
                expectedVersion: done.version, workoutID: "m1"))
        _ = try journal.training.applyPlanCommand(
            .cancel(
                actionID: "cancel-it", itemID: cancel.session.id, expectedVersion: cancel.version))
        trends = try journal.trends(namespace: ns)
        try check(
            trends.plan
                == PlanProgress(planned: 4, completed: 1, cancelled: 1, missed: 1, upcoming: 1),
            "The week's plan counts completed, cancelled, missed and upcoming sessions.")
        passed.append("trends_plan_progress")

        // Morning energy: the chart window and the two most recent weeks.
        for (day, energy) in [
            ("2026-03-24", 2), ("2026-03-26", 3), ("2026-03-30", 4), ("2026-03-31", 5),
            ("2026-02-20", 1),
        ] {
            try journal.apply(
                SleepEnergyCommand.record(
                    actionID: "m-" + day,
                    entry: SleepEnergyEntry(
                        morningDay: day, timeZone: "America/Mazatlan", energy: energy)))
        }
        trends = try journal.trends(namespace: ns)
        try check(
            trends.energy.days.map(\.day) == [
                "2026-03-24", "2026-03-26", "2026-03-30", "2026-03-31",
            ]
                && near(trends.energy.thisWeekAverage, 4.5) && trends.energy.thisWeekCount == 2
                && near(trends.energy.previousWeekAverage, 2.5)
                && trends.energy.previousWeekCount == 2,
            "Energy keeps 28 days and compares this week with the previous one.")
        passed.append("trends_energy")

        // Freshness travels with the dashboard.
        try check(
            trends.health.count == HealthMetricRegistry.live.count && trends.today == "2026-03-31"
                && trends.timeZone == "America/Mazatlan",
            "The dashboard carries the data health of every metric.")
        passed.append("trends_freshness")
        return passed
    }
}
