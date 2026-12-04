import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func near(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-6) -> Bool {
    a.map { abs($0 - b) <= tolerance } ?? false
}

/// The metric catalog, store, sleep nights, sync and periods. Generated inputs only.
enum MetricChecks {
    static let zone = TimeZone(identifier: "America/Mazatlan")!

    static func at(_ text: String) throws -> Date { try EvidenceInstant(text).date }

    @MainActor
    static func run(root: URL) async throws -> [String] {
        var passed: [String] = []
        let ns = SyntheticHealthChanges.syntheticNamespace
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Catalog: one definition per metric, real HealthKit types, units and statistics.
        let ids = HealthMetricCatalog.all.map(\.id)
        try check(Set(ids).count == ids.count, "Every metric ID is unique.")
        let problems = HealthKitMetricSource.catalogProblems()
        try check(
            problems.isEmpty,
            "Every catalog metric maps to HealthKit: " + problems.joined(separator: "; "))
        let excluded = [
            "Electrocardiogram", "AtrialFibrillationBurden", "MenstrualFlow", "SleepApneaEvent",
            "AppleSleepingBreathingDisturbances", "BloodAlcoholContent",
            "NumberOfAlcoholicBeverages",
            "IrregularHeartRhythmEvent", "HighHeartRateEvent", "LowHeartRateEvent",
            "HypertensionEvent",
        ]
        let requested = HealthKitChangeSource.readTypeNames
        try check(
            excluded.allSatisfy { name in !requested.contains { $0.hasSuffix(name) } }
                && !requested.contains { $0.contains("Route") || $0.contains("Location") },
            "Pulse never asks for routes, location, ECG, heart alerts, reproductive health, alcohol or sleep apnea."
        )
        passed.append("metric_catalog")

        // Store: a recent read replaces only its window; a full read replaces everything.
        let store = try HealthMetricStore(inMemory: ())
        let date = try at("2026-05-10T12:00:00Z")
        let old = (1...9).map { MetricDay(day: "2026-05-0\($0)", value: Double($0)) }
        try check(
            try store.replace(
                "day.steps", namespace: ns, from: "2026-05-01", with: old, full: true,
                timeZone: "America/Mazatlan", at: date) == 9, "A first read adds every day.")
        let recent = [
            MetricDay(day: "2026-05-06", value: 60), MetricDay(day: "2026-05-08", value: 8),
        ]
        try check(
            try store.replace(
                "day.steps", namespace: ns, from: "2026-05-06", with: recent, full: false,
                timeZone: "America/Mazatlan", at: date) == 3,
            "A recent read counts one changed and two removed days.")
        let kept = try store.days("day.steps", namespace: ns)
        try check(
            kept.map(\.day) == [
                "2026-05-01", "2026-05-02", "2026-05-03", "2026-05-04", "2026-05-05", "2026-05-06",
                "2026-05-08",
            ]
                && near(kept.last?.value, 8) && near(kept[5].value, 60),
            "Days before the window stay; inside it, Health's current answer wins, including deletions."
        )
        try check(
            try store.coverage("day.steps", namespace: ns)?.firstDay == "2026-05-01",
            "Only a full read records coverage.")
        try store.replace(
            "day.steps", namespace: ns, from: "2026-05-05",
            with: [MetricDay(day: "2026-05-09", value: 1)], full: true,
            timeZone: "UTC", at: date)
        try check(
            try store.days("day.steps", namespace: ns).map(\.day) == ["2026-05-09"]
                && (try store.coverage("day.steps", namespace: ns))?.timeZone == "UTC",
            "A full read drops older days and records its zone.")
        try check(try store.days("day.steps", namespace: "other").isEmpty, "Namespaces stay apart.")
        passed.append("metric_store_windows")

        // Nights: the app with stages wins, apps are never added, naps and the 18:00 boundary.
        func piece(_ start: String, _ end: String, _ stage: SleepStage, _ app: String = "Watch")
            throws -> SleepPiece
        {
            SleepPiece(start: try at(start), end: try at(end), stage: stage, app: app)
        }
        let pieces = [
            try piece("2026-05-09T23:00:00-07:00", "2026-05-10T01:00:00-07:00", .core),
            try piece("2026-05-10T01:00:00-07:00", "2026-05-10T01:30:00-07:00", .deep),
            try piece("2026-05-10T01:30:00-07:00", "2026-05-10T01:40:00-07:00", .awake),
            try piece("2026-05-10T01:40:00-07:00", "2026-05-10T03:00:00-07:00", .rem),
            try piece("2026-05-10T03:00:00-07:00", "2026-05-10T07:00:00-07:00", .core),
            // A nap the same afternoon, and an iPhone estimate that covers the whole night.
            try piece("2026-05-10T15:00:00-07:00", "2026-05-10T15:40:00-07:00", .asleep),
            try piece("2026-05-09T22:30:00-07:00", "2026-05-10T07:30:00-07:00", .inBed, "iPhone"),
            // Another app with more, unstaged sleep loses to the staged night.
            try piece(
                "2026-05-09T22:00:00-07:00", "2026-05-10T08:00:00-07:00", .asleep, "Sleep App"),
            // Sleep ending after 18:00 belongs to the next day.
            try piece("2026-05-10T17:00:00-07:00", "2026-05-10T18:30:00-07:00", .asleep),
        ]
        let nights = SleepNights.build(pieces, zone: zone)
        let night = nights.first { $0.day == "2026-05-10" }
        try check(
            nights.map(\.day) == ["2026-05-10", "2026-05-11"] && night?.app == "Watch",
            "One night per day, from the app with sleep stages.")
        try check(
            near(night?.asleep, 7 * 3_600 + 50 * 60) && near(night?.awake, 600)
                && near(night?.deep, 1_800)
                && near(night?.rem, 80 * 60) && near(night?.core, 6 * 3_600)
                && near(night?.naps, 40 * 60)
                && night?.start == (try at("2026-05-09T23:00:00-07:00"))
                && night?.end == (try at("2026-05-10T07:00:00-07:00")),
            "The main sleep, its stages, time awake and naps are measured exactly.")
        try check(
            near(MetricRules.clockHours(try at("2026-05-09T23:30:00-07:00"), zone: zone), 5.5)
                && MetricText.clock(5.5) == "23:30" && MetricText.clock(13) == "7:00",
            "Bedtimes are counted from 18:00 so averages work across midnight.")
        passed.append("sleep_nights")

        // Sync: the first read is full, then only recent days; a new zone reads everything again.
        var clock = try at("2026-05-20T09:00:00-07:00")
        var currentZone = zone
        let source = SyntheticMetrics()
        let metrics = try HealthMetricStore(file: root.appendingPathComponent("metrics.sqlite"))
        let engine = HealthMetricEngine(
            store: metrics, source: source, now: { clock }, zone: { currentZone })
        var results = await engine.sync(trigger: .test)
        try check(
            results.count == HealthMetricGroup.allCases.count
                && results.allSatisfy { $0.outcome == .success && $0.full },
            "The first sync reads every group in full.")
        let steps = try metrics.days("day.steps", namespace: ns)
        try check(
            steps.count == HealthMetricEngine.historyDays && steps.last?.day == "2026-05-20",
            "Two years of daily steps are stored, through today.")
        try check(
            try metrics.nights(namespace: ns).last?.day == "2026-05-20",
            "Last night is stored under today.")
        clock = clock.addingTimeInterval(3_600)
        await source.set("day.steps", [MetricDay(day: "2026-05-20", value: 4_000)])
        results = await engine.sync(trigger: .test)
        let firstRead = await source.reads.last { $0.metric == "day.steps" }!.from
        try check(
            results.allSatisfy { !$0.full } && firstRead == (try at("2026-04-16T00:00:00-07:00")),
            "Later syncs read the last 35 days only.")
        let afterRecent = try metrics.days("day.steps", namespace: ns)
        try check(
            afterRecent.first?.day == steps.first?.day
                && afterRecent.last.map { near($0.value, 4_000) } == true
                && !afterRecent.contains { $0.day == "2026-05-19" },
            "A recent read keeps older days and mirrors Health inside its window.")
        currentZone = TimeZone(identifier: "Europe/Madrid")!
        results = await engine.sync(trigger: .test, groups: [.day])
        try check(
            results.first?.full == true,
            "Changing time zone reads everything again in the new zone.")
        currentZone = zone
        passed.append("metric_sync_windows")

        // Failures: one metric failing keeps its values and the others still update; a locked phone stops the sync.
        let before = try metrics.days("day.exercise", namespace: ns)
        await source.setMode(.failing(["day.exercise"]))
        clock = clock.addingTimeInterval(3_600)
        results = await engine.sync(trigger: .test, groups: [.day])
        try check(
            results.first?.outcome == .failed && results.first?.failedMetrics == ["day.exercise"]
                && (try metrics.days("day.exercise", namespace: ns)) == before,
            "A failing metric keeps its values and is named in the run.")
        var status = try MetricStatus.groups(store: metrics, namespace: ns, now: clock).first {
            $0.group == .day
        }!
        try check(
            status.state == .failing && status.headline == "1 metric failed",
            "Data health names the failure.")
        await source.setMode(.unavailable)
        results = await engine.sync(trigger: .test)
        try check(
            results.count == 1 && results[0].outcome == .unavailable,
            "A locked phone stops the sync at the first read.")
        await source.setMode(.normal)
        clock = clock.addingTimeInterval(60)
        _ = await engine.sync(trigger: .test)
        status = try MetricStatus.groups(store: metrics, namespace: ns, now: clock).first {
            $0.group == .day
        }!
        try check(
            status.state == .fresh && status.metricsWithData == 7 && status.metricsTotal == 7,
            "After a good sync the group is up to date and counts the metrics with data.")
        status = try MetricStatus.groups(
            store: metrics, namespace: ns, now: clock.addingTimeInterval(27 * 3_600)
        ).first { $0.group == .day }!
        try check(status.state == .stale, "A day without a sync is overdue.")
        passed.append("metric_failures")

        // Periods: partial today, coverage for comparisons, weekly and monthly buckets.
        let stepsMetric = HealthMetricCatalog.metric("day.steps")!
        var daily = try (0..<70).map { offset -> TrendDay in
            let day = try SleepEnergyCalendar.nextDay("2026-03-12", adding: offset)
            return TrendDay(
                day: day,
                date: try SleepEnergyCalendar.start(of: day, timeZone: "America/Mazatlan").date,
                value: offset == 69 ? 100 : Double(offset < 63 ? 1_000 : 2_000), samples: 1)
        }
        var week = try MetricRules.period(
            stepsMetric, daily: daily, range: .week, today: "2026-05-20", zone: zone)
        try check(
            week.buckets.count == 7 && week.buckets.last?.isPartial == true
                && near(week.average, 2_000)
                && near(week.previousAverage, 1_000) && near(week.change, 1_000)
                && week.daysWithData == 6 && week.daysInPeriod == 6,
            "Today's partial total is shown but left out of the average and the comparison.")
        daily.removeAll { $0.day >= "2026-05-16" && $0.day < "2026-05-20" }
        week = try MetricRules.period(
            stepsMetric, daily: daily, range: .week, today: "2026-05-20", zone: zone)
        try check(
            week.change == nil && week.daysWithData == 2,
            "No comparison when fewer than half the days have data.")
        let half = try MetricRules.period(
            stepsMetric, daily: daily, range: .halfYear, today: "2026-05-20", zone: zone)
        let year = try MetricRules.period(
            stepsMetric, daily: daily, range: .year, today: "2026-05-20", zone: zone)
        try check(
            half.buckets.dropFirst().allSatisfy {
                (try? SleepEnergyCalendar.day($0.firstDay)).map {
                    Calendar(identifier: .gregorian).dateComponents(
                        in: TimeZone(identifier: "UTC")!, from: $0
                    ).weekday == 2
                } == true
            }
                && half.buckets.last?.lastDay == "2026-05-20",
            "Six months are drawn as Monday weeks, ending today.")
        try check(
            year.buckets.count == 13 && year.buckets.last?.firstDay == "2026-05-01"
                && year.buckets.dropFirst().allSatisfy { $0.firstDay.hasSuffix("-01") },
            "A year is drawn as calendar months, the current one partial.")
        let resting = HealthMetricCatalog.metric("heart.resting")!
        let restDays = try MetricRules.daily(
            resting, days: [], nights: [],
            evidence: [
                (try at("2026-05-19T23:30:00-07:00"), 60),
                (try at("2026-05-20T06:00:00-07:00"), 56),
                (try at("2026-05-20T20:00:00-07:00"), 58),
            ], zone: zone)
        try check(
            restDays.map(\.day) == ["2026-05-19", "2026-05-20"] && near(restDays.last?.value, 57),
            "Evidence samples become local daily means.")
        passed.append("metric_periods")

        // Workout heart rate: read once, again while recent, and dropped when the workout is gone.
        let workout = (
            sourceID: "sw1", start: try at("2026-05-20T07:00:00-07:00"),
            end: try at("2026-05-20T07:30:00-07:00")
        )
        var read = await engine.syncWorkoutHeart([workout])
        try check(
            read == 1 && (try metrics.workoutHeart(namespace: ns, sourceID: "sw1")).count == 30,
            "A workout's heart rate is read per minute.")
        clock = workout.end.addingTimeInterval(4 * 86_400)
        read = await engine.syncWorkoutHeart([workout])
        try check(read == 1, "A workout is read again while the Watch may still send data.")
        clock = clock.addingTimeInterval(86_400)
        read = await engine.syncWorkoutHeart([workout])
        try check(read == 0, "An older workout is not read again.")
        _ = await engine.syncWorkoutHeart([])
        try check(
            try metrics.workoutHeart(namespace: ns, sourceID: "sw1").isEmpty,
            "Heart rate of a removed workout is dropped.")
        passed.append("workout_heart")

        // Day arithmetic matches the calendar from 1900 to 2100, including leap days and weekdays.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let low = DayMath.ordinal("1900-01-01")!, high = DayMath.ordinal("2100-12-31")!
        try check(
            (low...high).allSatisfy { DayMath.ordinal(DayMath.day($0)) == $0 }
                && high - low == 73_413,
            "Every day from 1900 to 2100 converts both ways.")
        try check(
            stride(from: low, through: high, by: 997).allSatisfy { n in
                let date = Date(timeIntervalSince1970: Double(n) * 86_400)
                return SleepEnergyCalendar.dayString(date, zone: utc.timeZone) == DayMath.day(n)
                    && (utc.component(.weekday, from: date) + 5) % 7 == DayMath.weekday(n)
            } && DayMath.ordinal("2026-02-29") == nil && DayMath.ordinal("2028-02-29") != nil
                && DayMath.day(DayMath.monthEnd(DayMath.ordinal("2028-02-10")!)) == "2028-02-29",
            "Day arithmetic agrees with the calendar and rejects impossible dates.")
        let slots = [
            MetricBucketSize.day.slot("2026-12-08", "2026-12-08"),
            MetricBucketSize.week.slot("2026-12-07", "2026-12-08"),
            MetricBucketSize.week.slot("2026-06-10", "2026-06-14"),
            MetricBucketSize.month.slot("2026-12-01", "2026-12-08"),
        ]
        try check(
            slots.map { [$0.first, $0.last] } == [
                ["2026-12-08", "2026-12-08"], ["2026-12-07", "2026-12-13"],
                ["2026-06-08", "2026-06-14"], ["2026-12-01", "2026-12-31"],
            ],
            "A partial first or last week or month is drawn in its whole Monday week or calendar month."
        )
        passed.append("day_math")

        // The board: two years of every metric with data, read fast enough for each refresh.
        let boardRoot = root.appendingPathComponent("Board")
        var boardClock = try at("2026-05-20T15:00:00-07:00")
        let journal = try PersonalJournal(root: boardRoot, now: { boardClock }, zone: { zone })
        let generated = SyntheticMetrics()
        let boardEngine = journal.metricEngine(source: generated)
        _ = await boardEngine.sync(trigger: .test)
        let started = Date()
        var board = try journal.metricBoard(namespace: ns)
        let seconds = Date().timeIntervalSince(started)
        try check(
            board.hasData("day.steps")
                && board.days("day.steps").count == HealthMetricEngine.historyDays
                && !board.hasData("workout.oscillation") && !board.hasData("heart.resting")
                && board.groupsWithData.contains(.sleep)
                && !board.metrics(in: .workout).contains { $0.id == "workout.contact" },
            "The board holds two years of each metric with data and hides metrics without data.")
        try check(seconds < 3, "The board is built in under three seconds: \(seconds)")
        try check(
            board.lastNight?.day == "2026-05-20"
                && board.days("sleep.bedtime").last.map { $0.value > 4 && $0.value < 7 } == true,
            "Last night ends today and bedtimes read as hours after 18:00.")
        let stepsWeek = board.period(stepsMetric, .week)!
        let lines = MetricInsight.cardLines(
            stepsMetric, week: stepsWeek, days: board.days("day.steps"), today: board.today,
            zone: zone)
        try check(
            lines.first?.hasPrefix("Daily average") == true
                && stepsWeek.buckets.last?.isPartial == true,
            "A card gives the 7-day average without today's partial total.")
        try check(
            MetricInsight.when(
                board.days("day.steps").last!, stepsMetric, today: board.today, zone: zone)
                == "Today so far"
                && MetricInsight.when(
                    board.days("sleep.asleep").last!, HealthMetricCatalog.metric("sleep.asleep")!,
                    today: board.today, zone: zone) == "Last night",
            "Values say when they were recorded.")
        let weight = HealthMetricCatalog.metric("body.weight")!
        try check(
            MetricInsight.cardLines(
                weight, week: board.period(weight, .week)!,
                days: Array(board.days(weight.id).suffix(1)),
                today: board.today, zone: zone) == ["First reading"],
            "A sparse metric shows its previous reading instead of an average.")
        passed.append("metric_board")

        // Today: sleep, movement and the plan. Recovery waits for evidence.
        var tiles = TodaySummary.tiles(board: board, plans: [], now: boardClock, zone: zone)
        try check(
            tiles.map(\.id) == ["sleep", "movement", "plan"]
                && tiles[0].lines.first?.contains("–") == true
                && tiles[1].value.hasSuffix("steps") && tiles[2].value == "Nothing planned",
            "Today summarizes last night, movement so far and the plan.")
        boardClock = try at("2026-05-21T05:00:00-07:00")
        board = try journal.metricBoard(namespace: ns)
        tiles = TodaySummary.tiles(board: board, plans: [], now: boardClock, zone: zone)
        try check(
            tiles.first { $0.id == "sleep" }?.metricID == "sleep.asleep"
                && tiles.first { $0.id == "movement" }?.value == "No steps yet",
            "Before the next sync, Today still shows the latest night and no steps for the new day."
        )
        tiles = TodaySummary.tiles(board: nil, plans: [], now: boardClock, zone: zone)
        try check(tiles.map(\.id) == ["plan"], "Without Apple Health, Today shows only the plan.")
        passed.append("today_summary")

        // Heart rate zones relative to the highest workout heart rate.
        try check(
            HeartZones.zone(99, peak: 200) == nil && HeartZones.zone(100, peak: 200) == 1
                && HeartZones.zone(179.9, peak: 200) == 4
                && HeartZones.zone(180, peak: 200) == 5
                && HeartZones.minutes([(0, 90), (1, 130), (2, 131), (3, 195)], peak: 200) == [
                    0, 2, 0, 0, 1,
                ]
                && HeartZones.range(1, peak: 200) == (100, 119)
                && HeartZones.range(5, peak: 200).high == nil,
            "Zones start at half the highest heart rate, in steps of a tenth.")
        try check(board.heartPeak == nil, "Zones wait for workouts with heart rate.")
        let zoneWorkouts = try (0..<3).map { index in
            let start = try at("2026-05-1\(index)T07:00:00-07:00")
            return (sourceID: "zone\(index)", start: start, end: start.addingTimeInterval(1_800))
        }
        _ = await boardEngine.syncWorkoutHeart(zoneWorkouts)
        board = try journal.metricBoard(namespace: ns)
        try check(board.heartPeak != nil, "Three workouts with heart rate are enough for zones.")
        passed.append("heart_zones")

        // The file belongs to Pulse metrics only.
        let foreign = root.appendingPathComponent("foreign.sqlite")
        _ = try HealthSyncStateStore(file: foreign)
        var refused = false
        do { _ = try HealthMetricStore(file: foreign) } catch let error as WorkoutError {
            refused = error.code == "unsupported-schema"
        }
        try check(refused, "The metric store refuses another Pulse database.")
        passed.append("metric_store_isolation")
        return passed
    }
}
