#if DEBUG
    import Foundation

    /// Generated journal entries for simulator design review of Trends. Debug simulator builds only,
    /// enabled with PULSE_PERSONAL_SEED=trends. Every command has a stable ID, so relaunching replays it.
    enum PersonalDemoSeed {
        static func seedTrends(_ journal: PersonalJournal) throws {
            let now = journal.now()
            let zone = journal.zone()
            let zoneID = PersonalJournal.storedZoneID(zone)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let today = SleepEnergyCalendar.dayString(now, zone: zone)
            let weekday = calendar.component(.weekday, from: now)
            let monday = try SleepEnergyCalendar.nextDay(today, adding: -((weekday + 5) % 7))

            func stamp(_ day: String, _ hour: Int, _ minute: Int = 0) throws -> (String, Date) {
                let start = try SleepEnergyCalendar.start(of: day, timeZone: zoneID).date
                let date = start.addingTimeInterval(TimeInterval(hour * 3_600 + minute * 60))
                let formatter = ISO8601DateFormatter()
                formatter.timeZone = zone
                return (formatter.string(from: date), date)
            }

            // Owner-entered sessions over six weeks: strength, an early hybrid class, a walk and football.
            let pattern: [(Int, Int, Int, WorkoutActivity, Int?)] = [
                (0, 17, 0, .strength, 60), (2, 7, 0, .hybrid, 45), (3, 18, 30, .walk, 30),
                (5, 10, 0, .soccer, 90),
            ]
            for week in 0..<6 {
                let weekStart = try SleepEnergyCalendar.nextDay(monday, adding: -7 * week)
                for (dayOffset, hour, minute, activity, minutes) in pattern {
                    if week == 0 && activity == .strength { continue }  // This week's strength comes from Apple Health.
                    if week % 2 == 1 && activity == .soccer { continue }
                    let day = try SleepEnergyCalendar.nextDay(weekStart, adding: dayOffset)
                    let (start, date) = try stamp(day, hour, minute)
                    guard date.addingTimeInterval(TimeInterval((minutes ?? 60) * 60)) <= now else {
                        continue
                    }
                    let id = "seed-\(day)-\(activity.rawValue)"
                    try journal.apply(
                        WorkoutCommand.saveManual(
                            commandId: id, sessionId: id, activity: activity,
                            startedAt: start, durationMinutes: minutes))
                }
            }

            // This week's plan: an early class already done, one cancelled and one ahead.
            let (classStart, classDate) = try stamp(monday, 6, 45)
            let (classEnd, _) = try stamp(monday, 7, 50)
            if classDate <= now {
                let id = "seed-\(monday)-early-class"
                try journal.apply(
                    WorkoutCommand.saveManual(
                        commandId: id, sessionId: id, activity: .hybrid,
                        startedAt: classStart, durationMinutes: 50))
                let session = try TrainingPlanSession(
                    id: "seed-plan-class-" + monday, activity: .hybrid, start: classStart,
                    end: classEnd)
                _ = try journal.training.applyPlanCommand(
                    .accept(actionID: "seed-accept-class-" + monday, session: session))
                if let item = try plan(journal, session.id, around: classDate, zoneID: zoneID),
                    item.workoutID == nil
                {
                    _ = try journal.training.applyPlanCommand(
                        .linkExisting(
                            actionID: "seed-link-class-" + monday,
                            itemID: item.session.id, expectedVersion: item.version, workoutID: id))
                }
            }
            let cancelledDay = try SleepEnergyCalendar.nextDay(monday, adding: 2)
            let (cancelStart, cancelDate) = try stamp(cancelledDay, 17, 0)
            let (cancelEnd, _) = try stamp(cancelledDay, 18, 0)
            let cancelled = try TrainingPlanSession(
                id: "seed-plan-cancelled-" + monday, activity: .strength, start: cancelStart,
                end: cancelEnd)
            _ = try journal.training.applyPlanCommand(
                .accept(actionID: "seed-accept-cancelled-" + monday, session: cancelled))
            if let item = try plan(journal, cancelled.id, around: cancelDate, zoneID: zoneID),
                !item.isCancelled
            {
                _ = try journal.training.applyPlanCommand(
                    .cancel(
                        actionID: "seed-cancel-" + monday, itemID: item.session.id,
                        expectedVersion: item.version))
            }
            let aheadDay = try SleepEnergyCalendar.nextDay(monday, adding: 3)
            let (aheadStart, _) = try stamp(aheadDay, 17, 0)
            let (aheadEnd, _) = try stamp(aheadDay, 18, 30)
            _ = try journal.training.applyPlanCommand(
                .accept(
                    actionID: "seed-accept-ahead-" + monday,
                    session: TrainingPlanSession(
                        id: "seed-plan-ahead-" + monday, activity: .strength, start: aheadStart,
                        end: aheadEnd)))

            // Morning check-ins on most of the last four weeks.
            for offset in 0..<28 where offset % 6 != 5 {
                let day = try SleepEnergyCalendar.nextDay(today, adding: -offset)
                let energy = [3, 4, 3, 2, 4, 5, 3][offset % 7]
                try journal.apply(
                    SleepEnergyCommand.record(
                        actionID: "seed-morning-" + day,
                        entry: SleepEnergyEntry(morningDay: day, timeZone: zoneID, energy: energy)))
            }
        }

        private static func plan(
            _ journal: PersonalJournal, _ id: String, around date: Date, zoneID: String
        ) throws -> TrainingPlanItem? {
            let window = try EvidenceWindow(
                start: EvidenceInstant(date: date.addingTimeInterval(-86_400)).original,
                end: EvidenceInstant(date: date.addingTimeInterval(86_400)).original,
                timeZone: zoneID)
            return try journal.training.trainingPlan(in: window).items.first { $0.session.id == id }
        }
    }
#endif
