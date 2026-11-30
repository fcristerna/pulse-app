import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func rejects(_ body: () throws -> Void) throws {
    do { try body() } catch is WorkoutError { return }
    throw WorkoutError("scenario-failed", "Expected the mutation or store open to fail.")
}

@main
enum PersonalJournalScenario {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let demo = root.appendingPathComponent("PulseDemo")
        try fm.createDirectory(at: demo, withIntermediateDirectories: true)
        let sentinel = demo.appendingPathComponent("workouts.sqlite")
        let sentinelBytes = Data("Synthetic demo isolation marker".utf8)
        try sentinelBytes.write(to: sentinel)
        let first = try EvidenceInstant("2026-03-02T16:00:00Z").date
        let second = try EvidenceInstant("2026-03-09T16:00:00Z").date
        var clock = first
        var tz = TimeZone(identifier: "America/Mazatlan")!
        func open() throws -> PersonalJournal {
            try PersonalJournal(root: root, now: { clock }, zone: { tz })
        }
        do {
            let journal = try open()
            let empty = try journal.week(containing: first)
            try check(
                empty.workouts.isEmpty && empty.weights.isEmpty && empty.mornings.isEmpty,
                "Fresh store must be empty.")
            let exercise = try WorkoutExercise(name: "Squat", loadKg: 35, reps: 8)
            let create = try WorkoutCommand.saveManual(
                commandId: "s1-add", sessionId: "s1", activity: .strength,
                startedAt: "2026-03-03T18:00:00-07:00", durationMinutes: 40, exercises: [exercise])
            try check(try journal.apply(create).revision == 1, "First workout receipt.")
            try check(try journal.apply(create).replay, "Workout retry.")
            let correct = try WorkoutCommand.correctManual(
                commandId: "s1-edit", sessionId: "s1", expectedRevision: 1,
                activity: .strength, startedAt: "2026-03-03T18:00:00-07:00", durationMinutes: 45,
                exercises: [exercise], feeling: .steady)
            try journal.apply(correct)
            try check(try journal.apply(correct).replay, "Workout correction retry.")
            try rejects {
                try journal.apply(
                    .correctManual(
                        commandId: "s1-stale", sessionId: "s1", expectedRevision: 1,
                        activity: .strength, startedAt: "2026-03-03T18:00:00-07:00",
                        durationMinutes: 50, exercises: []))
            }
            func reading(_ id: String, _ value: String) throws -> BodyWeightEntry {
                try BodyWeightEntry(
                    measurementID: id, measuredAt: journal.localTimestamp(clock),
                    measuredDay: journal.day(clock), timeZone: tz.identifier, value: value,
                    unit: .kg)
            }
            try journal.apply(.record(actionID: "w1-add", entry: reading("w1", "73.8")))
            let edit = try BodyWeightCommand.correct(
                actionID: "w1-edit", measurementID: "w1", expectedRevision: 1,
                entry: reading("w1", "73.5"))
            try journal.apply(edit)
            try check(try journal.apply(edit).replay, "Weight correction retry.")
            try rejects {
                try journal.apply(
                    .correct(
                        actionID: "w1-stale", measurementID: "w1", expectedRevision: 1,
                        entry: reading("w1", "70")))
            }
            try rejects {
                try journal.apply(
                    .correct(
                        actionID: "w1-swap", measurementID: "w1", expectedRevision: 2,
                        entry: reading("different", "70")))
            }
            let morning = try SleepEnergyEntry(
                morningDay: journal.day(clock), timeZone: tz.identifier, energy: 3)
            try journal.apply(.record(actionID: "m1-add", entry: morning))
            let detail = try SleepEnergyEntry(
                morningDay: journal.day(clock), timeZone: tz.identifier, energy: 4,
                estimatedBedtime: "2026-03-01T23:00:00-07:00",
                estimatedWakeTime: "2026-03-02T07:30:00-07:00")
            let update = try SleepEnergyCommand.correct(
                actionID: "m1-edit", morningDay: morning.morningDay,
                expectedRevision: 1, entry: detail)
            try journal.apply(update)
            try check(try journal.apply(update).replay, "Morning correction retry.")
            try rejects {
                try journal.apply(
                    .correct(
                        actionID: "m1-stale", morningDay: morning.morningDay, expectedRevision: 1,
                        entry: morning))
            }
            clock = second
            try journal.apply(.record(actionID: "w2-add", entry: reading("w2", "73.2")))
            try journal.apply(
                .record(
                    actionID: "m2-add",
                    entry:
                        SleepEnergyEntry(
                            morningDay: journal.day(clock), timeZone: tz.identifier, energy: 2)))
            // Sunday 23:59 and Monday 00:00 in Mazatlan both have Monday UTC timestamps.
            try journal.apply(
                .saveManual(
                    commandId: "s2-add", sessionId: "s2", activity: .walk,
                    startedAt: "2026-03-09T06:59:59Z", durationMinutes: 15))
            try journal.apply(
                .saveManual(
                    commandId: "s3-add", sessionId: "s3", activity: .run,
                    startedAt: "2026-03-09T07:00:00Z", durationMinutes: 20))
        }
        do {
            let reopened = try open()
            let past = try reopened.week(containing: first)
            try check(
                past.workouts.map(\.id) == ["s1", "s2"],
                "Half-open local week and identity grouping.")
            try check(
                past.workouts[0].revision.durationMinutes == 45
                    && past.workouts[0].revision.version == 2, "Corrected workout.")
            try check(
                past.weights.count == 1 && past.weights.first?.entry.value == "73.5"
                    && past.weights.first?.revision == 2, "Corrected scale reading.")
            try check(
                past.mornings.count == 1
                    && past.mornings.first?.entry.estimatedWindowSeconds == "30600"
                    && past.mornings.first?.entry.energy == 4, "Corrected sleep window and energy.")
            let current = try reopened.week(containing: second)
            try check(
                current.workouts.map(\.id) == ["s3"]
                    && current.weights.map(\.entry.value) == ["73.2"],
                "Second week's workout and weight.")
            try check(
                current.mornings.count == 1 && current.mornings[0].entry.energy == 2
                    && current.mornings[0].entry.estimatedWindowSeconds == nil,
                "Optional sleep remains absent.")
            try check(
                try reopened.history().map(\.id) == ["s3", "s2", "s1"],
                "History retains both weeks.")
            // The same Sunday workout occurs on Monday in UTC. Self-reported civil days stay fixed.
            tz = TimeZone(identifier: "Etc/UTC")!
            let storageZone = PersonalJournal.storedZoneID(tz)
            _ = try BodyWeightEntry(
                measurementID: "utc", measuredAt: "2026-03-09T16:00:00Z", measuredDay: "2026-03-09",
                timeZone: storageZone, value: "70", unit: .kg)
            _ = try SleepEnergyEntry(morningDay: "2026-03-09", timeZone: storageZone, energy: 4)
            let traveling = try reopened.week(containing: second)
            try check(
                traveling.workouts.map(\.id) == ["s2", "s3"], "Workouts follow the viewing zone.")
            try check(
                traveling.weights.map(\.entry.measuredDay) == ["2026-03-09"]
                    && traveling.mornings.map(\.entry.morningDay) == ["2026-03-09"],
                "Recorded civil dates survive travel.")
            let priorMorning = try reopened.week(containing: first).mornings.first?.entry
            try check(
                priorMorning?.timeZone == "America/Mazatlan"
                    && priorMorning?.estimatedWindowSeconds == "30600",
                "The original sleep window retains its named zone after travel.")
            tz = TimeZone(identifier: "America/Los_Angeles")!
            for (instant, hours) in [("2026-03-05T12:00:00Z", 167), ("2026-10-29T12:00:00Z", 169)] {
                let week = try reopened.week(containing: EvidenceInstant(instant).date).window
                try check(
                    week.end.date.timeIntervalSince(week.start.date) == Double(hours * 3600),
                    "Civil DST week.")
            }
        }
        let blockedRoot = root.appendingPathComponent("TestAlias")
        try fm.createDirectory(at: blockedRoot, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: blockedRoot.appendingPathComponent("PulsePersonal"), withDestinationURL: demo)
        try rejects { _ = try PersonalJournal(root: blockedRoot) }
        try check(try Data(contentsOf: sentinel) == sentinelBytes, "Demo bytes unchanged.")
        try check(
            try fm.contentsOfDirectory(atPath: demo.path) == ["workouts.sqlite"],
            "Demo directory unchanged.")
        try workoutReviewBoundary(root: root.appendingPathComponent("ImportReview"))
        try fortnight(root: root.appendingPathComponent("November"))
        let report: [String: Any] = [
            "result": "pass", "civil_dates_checked": 14, "timezone": "America/Mazatlan",
            "period_start": "2026-11-23", "period_end": "2026-12-06",
            "checks": [
                "empty_start", "three_real_stores", "retry", "stale_revision", "immutable_identity",
                "reopen", "local_midnight", "spring_dst", "fall_dst", "demo_isolation",
                "bounded_history_pages", "sparse_fortnight", "cross_week_correction",
                "rewound_clock", "travel_day_grouping", "weekly_workouts_require_confirmation",
            ],
        ]
        let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    }

    private static func workoutReviewBoundary(root: URL) throws {
        let zone = TimeZone(identifier: "America/Mazatlan")!
        let now = try EvidenceInstant("2026-12-07T18:00:00Z").date
        func open() throws -> PersonalJournal {
            try PersonalJournal(root: root, now: { now }, zone: { zone })
        }
        let workoutID = "generated-stair-stepper"
        let receive = try WorkoutCommand.receive(
            commandId: "generated-read", sessionId: workoutID,
            observation: WatchObservation(
                externalId: "generated-watch-object", activity: .stairStepper,
                startedAt: "2026-12-07T16:44:00Z", durationMinutes: 25))
        let journal = try open()
        try journal.apply(receive)
        let pending = try open()
        try check(
            try pending.apply(receive).replay, "Repeat reads retain the original observation.")
        let unconfirmed = try pending.week(containing: now)
        try check(
            unconfirmed.workouts.isEmpty && (try pending.history()).isEmpty,
            "A pending import stays outside the weekly count and history after reopening.")
        let confirm = try WorkoutCommand.review(
            commandId: "generated-confirmation", sessionId: workoutID,
            expectedRevision: 1, exercises: [])
        try pending.apply(confirm)
        let reopened = try open()
        try check(try reopened.apply(confirm).replay, "A repeated confirmation reuses the receipt.")
        let confirmed = try reopened.week(containing: now)
        try check(
            confirmed.workouts.map(\.id) == [workoutID]
                && (try reopened.history()).map(\.id) == [workoutID],
            "A confirmed import appears once under its original identity.")
    }

    private static func fortnight(root: URL) throws {
        let zone = TimeZone(identifier: "America/Mazatlan")!
        var clock = try EvidenceInstant("2026-11-23T15:00:00Z").date
        func open() throws -> PersonalJournal {
            try PersonalJournal(root: root, now: { clock }, zone: { zone })
        }
        let workoutDays = [0, 2, 4, 7, 11, 13]
        let weightDays = [0, 2, 8, 13]
        let morningDays = [0, 1, 2, 4, 7, 9, 11, 12]
        do {
            let journal = try open()
            for index in 0..<14 {
                let day = try SleepEnergyCalendar.nextDay("2026-11-23", adding: index)
                clock = try EvidenceInstant(day + "T15:00:00Z").date
                if workoutDays.contains(index) {
                    try journal.apply(
                        .saveManual(
                            commandId: "add-\(index)", sessionId: "session-\(index)",
                            activity: .walk,
                            startedAt: journal.localTimestamp(clock), durationMinutes: 30))
                }
                if weightDays.contains(index) {
                    let entry = try BodyWeightEntry(
                        measurementID: "weight-\(index)", measuredAt: journal.localTimestamp(clock),
                        measuredDay: day, timeZone: zone.identifier,
                        value: index < 7 ? "73.5" : "73.2", unit: .kg)
                    try journal.apply(.record(actionID: "weigh-\(index)", entry: entry))
                }
                if morningDays.contains(index) {
                    let entry = try SleepEnergyEntry(
                        morningDay: day, timeZone: zone.identifier, energy: 1 + index % 5)
                    try journal.apply(.record(actionID: "morning-\(index)", entry: entry))
                }
                let week = try journal.week(containing: clock)
                let startIndex = index / 7 * 7
                let elapsed = startIndex...index
                try check(
                    week.window.throughDay == day
                        && week.window.startDay == (index < 7 ? "2026-11-23" : "2026-11-30"),
                    "Week elapsed end and Monday on \(day).")
                try check(
                    week.workouts.map(\.id)
                        == workoutDays.filter(elapsed.contains).map { "session-\($0)" },
                    "Only actual workouts on \(day).")
                try check(
                    week.weights.count == weightDays.filter(elapsed.contains).count
                        && week.mornings.count == morningDays.filter(elapsed.contains).count,
                    "Sparse log on \(day).")
                if day == "2026-11-25" {
                    try check(
                        week.window.endDay == "2026-11-29" && week.workouts.count == 2
                            && week.weights.count == 2 && week.mornings.count == 3,
                        "Wednesday Nov 25 current week.")
                }
            }
        }
        do {
            let journal = try open()
            let pages = try [0, 2, 4, 6].map { try journal.history(limit: 2, offset: $0).map(\.id) }
            try check(
                pages == [
                    ["session-13", "session-11"], ["session-7", "session-4"],
                    ["session-2", "session-0"], [],
                ], "Stable non-overlapping complete pages.")
            try journal.apply(
                .correctManual(
                    commandId: "move-4", sessionId: "session-4", expectedRevision: 1,
                    activity: .walk, startedAt: "2026-12-01T08:00:00-07:00", durationMinutes: 35,
                    exercises: []))
        }
        let reopened = try open()
        let previous = try reopened.week(containing: EvidenceInstant("2026-11-25T15:00:00Z").date)
        let current = try reopened.week(containing: clock)
        try check(
            previous.workouts.map(\.id) == ["session-0", "session-2"],
            "Former week loses moved revision.")
        try check(
            current.workouts.map(\.id) == ["session-7", "session-4", "session-11", "session-13"]
                && current.workouts[1].revision.version == 2,
            "Corrected week has one retained identity.")
        clock = try EvidenceInstant("2026-11-25T14:59:59Z").date
        let rewound = try reopened.week(containing: clock)
        try check(
            rewound.workouts.map(\.id) == ["session-0"] && rewound.weights.count == 1
                && rewound.mornings.allSatisfy { $0.entry.morningDay <= "2026-11-25" },
            "Clock rollback excludes later instants and future civil mornings.")
        let future = try reopened.week(containing: EvidenceInstant("2026-12-01T15:00:00Z").date)
        try check(
            future.workouts.isEmpty && future.weights.isEmpty && future.mornings.isEmpty,
            "Future week has no observed entries.")
        try check(
            try reopened.history().count == 6,
            "A clock adjustment leaves saved sessions in history.")

    }
}
