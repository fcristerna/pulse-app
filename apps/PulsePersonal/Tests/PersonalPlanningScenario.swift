import Foundation

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw WorkoutError("scenario-failed", message) }
}

private func fails(_ code: String, _ body: () throws -> Void) throws {
    do { try body() } catch let e as WorkoutError where e.code == code { return }
    throw WorkoutError("scenario-failed", "Expected " + code)
}

@main
enum PersonalPlanningScenario {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let zone = TimeZone(identifier: "America/Mazatlan")!
        func date(_ time: String) throws -> Date {
            try EvidenceInstant("2026-12-07T" + time + ":00-07:00").date
        }
        let eight = try date("08:00"), nine = try date("09:00"), ten = try date("10:00"),
            eleven = try date("11:00")
        var clock = eight
        var tz = zone
        func open() throws -> PersonalJournal {
            try PersonalJournal(root: root, now: { clock }, zone: { tz })
        }
        let a = try open(), b = try open()
        try expect(
            try a.propose(on: eight, kind: .walk, minutes: 30) == nil,
            "Unconfirmed day cannot produce a plan")
        try a.saveAvailability(
            on: eight, start: nine, end: eleven, expectedRevision: nil, actionID: "availability-1")
        try a.saveAvailability(
            on: eight, start: nine, end: eleven, expectedRevision: nil, actionID: "availability-1")
        try a.addClass(id: "lecture", start: nine, end: ten)
        try a.addClass(id: "lecture", start: nine, end: ten)
        try fails("class-already-scheduled") {
            try b.addClass(id: "second-tap", start: nine, end: ten)
        }
        try fails("class-identity-conflict") {
            try a.addClass(id: "lecture", start: nine, end: eleven)
        }
        let blocked = try required(a.propose(on: eight, kind: .walk, minutes: 30))
        try expect(
            try EvidenceInstant(blocked.session.start).date == ten,
            "Class shifts proposed start to 10:00")
        try b.cancelClass(id: "lecture")
        try b.cancelClass(id: "lecture")
        try fails("stale-personal-proposal") { try a.accept(blocked, actionID: "old") }
        let free = try required(a.propose(on: eight, kind: .walk, minutes: 30))
        try expect(
            try EvidenceInstant(free.session.start).date == nine,
            "Cancelled class makes 09:00 possible")
        try expect(
            try a.propose(on: eight, kind: .walk, minutes: 30)?.session == free.session,
            "Deterministic candidate")
        try b.saveAvailability(
            on: eight, start: nine, end: ten, expectedRevision: 1, actionID: "availability-2")
        try fails("stale-personal-proposal") { try a.accept(free, actionID: "stale") }
        try fails("stale-availability-revision") {
            try a.saveAvailability(
                on: eight, start: nine, end: eleven, expectedRevision: 1, actionID: "stale-edit")
        }
        let ready = try required(a.propose(on: eight, kind: .walk, minutes: 30))
        tz = TimeZone(identifier: "Europe/Paris")!
        try fails("availability-zone-conflict") { try a.accept(ready, actionID: "travel") }
        tz = zone
        clock = try date("09:01")
        try fails("stale-personal-proposal") { try a.accept(ready, actionID: "expired") }
        clock = try date("08:05")
        try expect(try a.accept(ready, actionID: "accept").version == 1, "Explicit acceptance")
        let reopened = try open()
        try expect(try reopened.accept(ready, actionID: "accept").replay, "Durable accept retry")
        try expect(
            try reopened.history().isEmpty && reopened.week(containing: eight).plans.count == 1,
            "Acceptance is a plan only")
        try fails("plan-item-conflict") { try reopened.accept(ready, actionID: "collision") }
        try fails("class-plan-overlap") {
            try reopened.addClass(id: "overlap", start: nine, end: ten)
        }
        let item = try required(reopened.plan(id: ready.session.id))
        clock = try date("10:15")
        let workout = try WorkoutCommand.saveManual(
            commandId: "workout.once", sessionId: item.session.workoutID,
            activity: .walk, startedAt: "2026-12-07T09:08:00-07:00", durationMinutes: 33)
        let saved = try reopened.complete(item, workout: workout, actionID: "finish")
        try expect(
            saved.workoutReceipt?.sessionId == item.session.workoutID && saved.version == 2,
            "Atomic save + link")
        try expect(
            try a.complete(item, workout: workout, actionID: "finish").replay,
            "Durable completion retry")
        try fails("stale-plan-version") {
            try a.complete(item, workout: workout, actionID: "distinct")
        }
        let done = try required(a.plan(id: item.session.id))
        try fails("plan-already-linked") {
            try a.complete(done, workout: workout, actionID: "again")
        }
        try a.apply(
            .correctManual(
                commandId: "fix", sessionId: item.session.workoutID, expectedRevision: 1,
                activity: .walk, startedAt: "2026-12-07T09:10:00-07:00", durationMinutes: 35,
                exercises: []))
        let final = try open().week(containing: eight)
        try expect(
            final.plans.count == 1 && final.workouts.count == 1
                && final.plans.first?.workout?.revision.version == 2
                && final.workouts.first?.revision.durationMinutes == 35
                && final.plans.first?.workoutID == final.workouts.first?.id,
            "Weekly link projects corrected actual and original planned interval")

        // Two separate clients with the same preview tap different accept actions concurrently.
        let raceRoot = root.appendingPathComponent("race")
        let race = try PersonalJournal(root: raceRoot, now: { eight }, zone: { zone })
        try race.saveAvailability(
            on: eight, start: nine, end: ten, expectedRevision: nil, actionID: "race-avail")
        let raceProposal = try required(race.propose(on: eight, kind: .walk, minutes: 30))
        let successes = try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<2 {
                group.addTask {
                    let client = try PersonalJournal(root: raceRoot, now: { eight }, zone: { zone })
                    do {
                        try client.accept(raceProposal, actionID: "tap-\(i)"); return true
                    } catch let e as WorkoutError where e.code == "plan-item-conflict" {
                        return false
                    }
                }
            }
            var accepted = 0
            for try await success in group where success { accepted += 1 }
            return accepted
        }
        try expect(successes == 1, "Two simultaneous accepts yield one committed plan")
        let evening = try PersonalJournal(
            root: root.appendingPathComponent("evening"), now: { eight }, zone: { zone })
        let five = try date("17:00"), six = try date("18:00"), seven = try date("19:00")
        try evening.saveAvailability(
            on: eight, start: five, end: seven, expectedRevision: nil, actionID: "window")
        try evening.addClass(id: "class", start: five, end: six)
        let afterClass = try required(evening.propose(on: eight, kind: .strength, minutes: 45))
        try expect(
            try EvidenceInstant(afterClass.session.start).date == six,
            "Late strength when class blocks 17:00")
        try evening.cancelClass(id: "class")
        let early = try required(evening.propose(on: eight, kind: .strength, minutes: 45))
        try expect(
            try EvidenceInstant(early.session.start).date == five,
            "Prefer earliest available strength at 17:00")
        try evening.accept(early, actionID: "push")
        try expect(early.session.strengthFocus == "push", "First strength")
        let second = try required(evening.propose(on: eight, kind: .strength, minutes: 45))
        try evening.accept(second, actionID: "pull")
        let third = try required(evening.propose(on: eight, kind: .strength, minutes: 30))
        try expect(
            second.session.strengthFocus == "pull" && third.session.strengthFocus == "legs",
            "Ordered accepted strength rotation")
        clock = try EvidenceInstant("2026-12-14T08:00:00-07:00").date
        try expect(
            try a.week(containing: clock).plans.isEmpty
                && a.week(containing: eight).plans.count == 1, "Civil week rollover")
        let insert = try PersonalJournal(
            root: root.appendingPathComponent("insert"), now: { eight }, zone: { zone })
        let friday = try EvidenceInstant("2026-12-11T09:00:00-07:00").date
        let tuesday = try EvidenceInstant("2026-12-08T09:00:00-07:00").date
        for start in [friday, tuesday] {
            try insert.saveAvailability(
                on: start, start: start, end: start.addingTimeInterval(3600),
                expectedRevision: nil, actionID: insert.day(start))
        }
        let fixed = try required(insert.propose(on: friday, kind: .strength, minutes: 45))
        try insert.accept(fixed, actionID: "fixed-friday")
        try insert.addClass(
            id: "tuesday-class", start: tuesday, end: tuesday.addingTimeInterval(3600))
        try expect(
            try insert.propose(on: tuesday, kind: .strength, minutes: 45) == nil,
            "Tuesday blocked by class")
        try insert.cancelClass(id: "tuesday-class")
        let earlier = try required(insert.propose(on: tuesday, kind: .strength, minutes: 45))
        try expect(
            try EvidenceInstant(earlier.session.start).date == tuesday
                && earlier.session.strengthFocus == nil,
            "Open Tuesday before fixed Friday does not force a speculative focus")
        try insert.accept(earlier, actionID: "new-tuesday")
        let fixedAfter = try required(insert.plan(id: fixed.session.id))
        try expect(
            fixedAfter.version == 1 && fixedAfter.session == fixed.session
                && insert.week(containing: friday).plans.count == 2,
            "Friday unchanged after Tuesday insertion")
        let legacyRoot = root.appendingPathComponent("legacy")
        let legacyDirectory = legacyRoot.appendingPathComponent("PulsePersonal")
        try FileManager.default.createDirectory(
            at: legacyDirectory, withIntermediateDirectories: true)
        do {
            let workouts = try WorkoutStore(
                file: legacyDirectory.appendingPathComponent("workouts.sqlite"))
            let weights = try BodyWeightStore(
                file: legacyDirectory.appendingPathComponent("weight.sqlite"))
            let mornings = try SleepEnergyStore(
                file: legacyDirectory.appendingPathComponent("morning.sqlite"))
            _ = try workouts.apply(
                .saveManual(
                    commandId: "original-workout", sessionId: "legacy-session", activity: .walk,
                    startedAt: "2026-12-07T06:30:00-07:00", durationMinutes: 25))
            _ = try weights.apply(
                .record(
                    actionID: "original-reading",
                    entry: BodyWeightEntry(
                        measurementID: "legacy-weight", measuredAt: "2026-12-07T07:00:00-07:00",
                        measuredDay: "2026-12-07",
                        timeZone: zone.identifier, value: "73.5", unit: .kg)), recordedAt: eight)
            _ = try mornings.apply(
                .record(
                    actionID: "original-morning",
                    entry: SleepEnergyEntry(
                        morningDay: "2026-12-07", timeZone: zone.identifier, energy: 4)),
                recordedAt: eight)
        }
        try expect(
            !FileManager.default.fileExists(
                atPath: legacyDirectory.appendingPathComponent("availability.sqlite").path),
            "Version 0.1 profile begins without planning storage")
        let upgrade = try PersonalJournal(root: legacyRoot, now: { eight }, zone: { zone })
        let legacy = try upgrade.week(containing: eight)
        let originalStart = try EvidenceInstant(required(legacy.workouts.first).revision.startedAt)
        let expectedStart = try EvidenceInstant("2026-12-07T13:30:00Z")
        try expect(
            legacy.plans.isEmpty && legacy.workouts.map(\.id) == ["legacy-session"]
                && legacy.weights.map(\.entry.measurementID) == ["legacy-weight"]
                && legacy.mornings.map(\.entry.morningDay) == ["2026-12-07"]
                && legacy.weights.first?.entry.measuredDay == "2026-12-07"
                && originalStart == expectedStart,
            "Version 0.2 preserves the original identities and local dates")
        let edge = try PersonalJournal(
            root: root.appendingPathComponent("midnight"), now: { eight }, zone: { zone })
        let midnight = try date("00:00")
        try edge.addClass(
            id: "until-midnight", start: midnight.addingTimeInterval(-1800), end: midnight)
        try edge.addClass(
            id: "fraction-past", start: midnight.addingTimeInterval(-10),
            end: midnight.addingTimeInterval(0.001))
        try expect(
            try edge.planning(on: eight).classes.map(\.id) == ["fraction-past"],
            "Half-open fractional midnight boundary")
        print(
            #"{"status":"PASS","class_shift":"10:00->09:00","stale_availability_rejected":true,"concurrent_accept_winners":1,"reopened_plans":1,"linked_workouts_after_correction":1,"travel_and_rollover_checked":true,"legacy_profile_preserved":true,"strength_rotation":"push,pull,legs","fractional_midnight_checked":true,"earlier_insertion_preserves_future_plan":true}"#
        )
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else {
            throw WorkoutError("scenario-failed", "Expected a record or proposal.")
        }
        return value
    }
}
