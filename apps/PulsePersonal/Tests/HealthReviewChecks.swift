import Foundation
import HealthKit

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

private func rejects(_ code: String, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError where error.code == code { return }
    throw WorkoutError("scenario-failed", "Expected the operation to fail with \(code).")
}

/// Review of imported workouts, record mapping, HealthKit units and signing expiry. Generated inputs only.
enum HealthReviewChecks {
    @MainActor
    static func run(root: URL) async throws -> [String] {
        var passed: [String] = []
        let clock = try EvidenceInstant("2026-03-12T20:00:00-07:00").date
        let zone = TimeZone(identifier: "America/Mazatlan")!
        let journal = try PersonalJournal(root: root, now: { clock }, zone: { zone })

        // An owner-entered walk and an accepted strength plan without a workout yet.
        let manual = try WorkoutCommand.saveManual(
            commandId: "manual-walk", sessionId: "manual-walk", activity: .walk,
            startedAt: "2026-03-10T18:00:00-07:00", durationMinutes: 30)
        try journal.apply(manual)
        let session = try TrainingPlanSession(
            id: "plan-strength", activity: .strength,
            start: "2026-03-11T17:00:00-07:00", end: "2026-03-11T18:30:00-07:00")
        _ = try journal.training.applyPlanCommand(
            .accept(actionID: "accept-strength", session: session))

        // Apple Health reports the same walk, the planned strength session, an unrelated run and a
        // second, distinct walk that overlaps the first import.
        let source = SyntheticHealthChanges(initial: [
            try SyntheticHealthChanges.workout(
                "hk-walk", code: "walking", activity: .walk,
                start: "2026-03-10T18:05:00-07:00", end: "2026-03-10T18:32:00-07:00",
                activeSeconds: "1620"),
            try SyntheticHealthChanges.workout(
                "hk-strength", code: "traditionalStrengthTraining", activity: .strength,
                start: "2026-03-11T17:10:00-07:00", end: "2026-03-11T18:15:00-07:00",
                activeSeconds: "3900"),
            try SyntheticHealthChanges.workout(
                "hk-run", code: "running", activity: .run,
                start: "2026-03-12T07:00:00-07:00", end: "2026-03-12T07:30:00-07:00",
                activeSeconds: "1800"),
            try SyntheticHealthChanges.workout(
                "hk-walk-2", code: "walking", activity: .walk,
                start: "2026-03-10T18:20:00-07:00", end: "2026-03-10T18:40:00-07:00",
                activeSeconds: "1200"),
        ])
        let engine = journal.healthSyncEngine(source: source)
        _ = await engine.sync([.workout], trigger: .test)
        var queue = try journal.healthReviewQueue()
        func pending(_ start: String) throws -> WorkoutHistoryEntry {
            let target = try EvidenceInstant(start)
            return queue.first { (try? EvidenceInstant($0.revision.startedAt)) == target }!
        }
        try check(queue.count == 4, "All four imported workouts wait for review.")
        let walk = try pending("2026-03-10T18:05:00-07:00")
        let strength = try pending("2026-03-11T17:10:00-07:00")
        let run = try pending("2026-03-12T07:00:00-07:00")
        let walk2 = try pending("2026-03-10T18:20:00-07:00")

        // Matching proposes owner entries and open plans, never another imported workout.
        let walkMatches = try journal.healthMatches(for: walk)
        let walk2Matches = try journal.healthMatches(for: walk2)
        let strengthMatches = try journal.healthMatches(for: strength)
        try check(
            walkMatches.map(\.id) == ["entry-manual-walk"]
                && walk2Matches.map(\.id) == ["entry-manual-walk"],
            "Imported walks match the owner's walk and not each other.")
        try check(
            strengthMatches.map(\.id) == ["plan-plan-strength"],
            "The imported strength session matches its open plan.")
        try check(
            (try journal.healthMatches(for: run)).isEmpty,
            "A workout without a similar entry has no match.")
        passed.append("review_match_candidates")

        // Marking a duplicate keeps the owner's entry and hides the import, across later reads.
        let manualEntry = try journal.history().first { $0.id == "manual-walk" }!
        try journal.markHealthDuplicate(walk, of: manualEntry)
        try journal.markHealthDuplicate(walk, of: manualEntry)
        try rejects("review-decision-conflict") {
            try journal.healthSync.recordDuplicate(
                sessionID: walk.id, of: "another-entry", at: clock)
        }
        try rejects("review-decision-conflict") {
            _ = try journal.confirmHealthWorkout(
                walk, exercises: [], feeling: nil, plan: nil, actionID: "confirm-dup")
        }
        _ = await engine.sync([.workout], trigger: .test)
        queue = try journal.healthReviewQueue()
        try check(
            queue.count == 3 && !queue.contains { $0.id == walk.id }
                && (try journal.healthDuplicates()).count == 1
                && (try journal.week(containing: clock)).workouts.count == 1,
            "A duplicate leaves the queue, stays hidden after another read and is not counted twice."
        )
        try journal.undoHealthDuplicate(sessionID: walk.id)
        try check(
            (try journal.healthReviewQueue()).count == 4, "Undo returns the workout to the queue.")
        try journal.markHealthDuplicate(walk, of: manualEntry)
        passed.append("review_duplicate_decision")

        // A confirmed import that overlaps is a distinct workout, never a match for another import.
        try journal.confirmHealthWorkout(
            walk2, exercises: [], feeling: nil, plan: nil, actionID: "confirm-walk-2")
        try check(
            (try journal.healthMatches(for: walk)).map(\.id) == ["entry-manual-walk"],
            "A confirmed overlapping import is not proposed as a match for another import.")
        passed.append("review_imports_stay_distinct")

        // Confirming against the plan links them in one commit; a retry is a replay.
        let squat = try WorkoutExercise(name: "Back squat", loadKg: 60, reps: 5)
        try journal.confirmHealthWorkout(
            strength, exercises: [squat], feeling: .hard,
            plan: try plan(journal, "plan-strength"), actionID: "confirm-strength")
        let window = try EvidenceWindow(
            start: "2026-03-09T00:00:00-07:00", end: "2026-03-16T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        let linked = try journal.training.trainingPlan(in: window).items.first {
            $0.session.id == "plan-strength"
        }!
        try check(
            linked.workoutID == strength.id && linked.isCompleted,
            "The plan is completed by the imported workout.")
        let saved = try journal.history().first { $0.id == strength.id }!
        try check(
            saved.revision.exercises == [squat] && saved.revision.feeling == .hard
                && saved.evidenceTiming?.durationSeconds == "3900",
            "The confirmed workout keeps source timing and owner details.")
        try rejects("plan-already-linked") {
            _ = try journal.confirmHealthWorkout(
                run, exercises: [], feeling: nil, plan: linked, actionID: "confirm-run-plan")
        }
        passed.append("review_confirm_with_plan")

        // Confirming without a plan, then correcting details only.
        try journal.confirmHealthWorkout(
            run, exercises: [], feeling: .easy, plan: nil, actionID: "confirm-run")
        let receipt = try journal.confirmHealthWorkout(
            run, exercises: [], feeling: .easy, plan: nil, actionID: "confirm-run")
        try check(receipt?.replay == true, "A repeated confirmation replays its receipt.")
        let lunge = try WorkoutExercise(name: "Walking lunge", loadKg: nil, reps: 12)
        try journal.apply(
            WorkoutCommand.correctWatch(
                commandId: "correct-strength", sessionId: strength.id,
                expectedRevision: 2, exercises: [squat, lunge], feeling: .hard))
        let corrected = try journal.history().first { $0.id == strength.id }!
        try check(
            corrected.revision.version == 3 && corrected.revision.exercises.count == 2
                && corrected.evidenceTiming?.durationSeconds == "3900"
                && (try journal.week(containing: clock)).workouts.count == 4,
            "Details can be corrected; the Health summary and the weekly count stay consistent.")
        try rejects("invalid-input") {
            try journal.apply(
                WorkoutCommand.correctManual(
                    commandId: "rewrite-strength", sessionId: strength.id,
                    expectedRevision: 3, activity: .run, startedAt: "2026-03-11T17:10:00-07:00",
                    exercises: []))
        }
        passed.append("review_confirm_and_correct")

        // Record mapping: exact values, unknown durations and a stable identity.
        let id = UUID(uuidString: "20000000-0000-4000-8000-000000000001")!
        let start = try EvidenceInstant("2026-03-03T07:00:00.250-07:00").date
        let facts = HealthWorkoutFacts(
            id: id, activityCode: "stairClimbing", start: start,
            end: start.addingTimeInterval(901.5), duration: 901.5)
        let first = try HealthRecordMapping.observation(
            facts, namespace: HealthKitChangeSource.liveNamespace)
        let again = try HealthRecordMapping.observation(
            facts, namespace: HealthKitChangeSource.liveNamespace)
        guard case .workout(let mapped) = first.payload else {
            throw WorkoutError("scenario-failed", "Expected a workout payload.")
        }
        try check(
            first.canonicalFingerprint == again.canonicalFingerprint
                && first.key.sourceID == id.uuidString.lowercased()
                && mapped.mappedActivity == .stairStepper
                && mapped.activeDurationSeconds?.canonical == "901.5"
                && mapped.elapsedSeconds == "901.5",
            "A workout maps to the same exact evidence every time.")
        for duration in [nil, 0, -5] as [TimeInterval?] {
            let unknown = try HealthRecordMapping.observation(
                HealthWorkoutFacts(
                    id: id, activityCode: "walking", start: start,
                    end: start.addingTimeInterval(60), duration: duration), namespace: "n")
            guard case .workout(let value) = unknown.payload else {
                throw WorkoutError("scenario-failed", "Expected a workout.")
            }
            try check(
                value.activeDurationSeconds == nil,
                "A missing or nonpositive duration stays unknown.")
        }
        let codes: [(String, WorkoutActivity)] = [
            ("traditionalStrengthTraining", .strength), ("functionalStrengthTraining", .strength),
            ("highIntensityIntervalTraining", .hybrid), ("walking", .walk), ("hiking", .walk),
            ("running", .run),
            ("soccer", .soccer), ("stairClimbing", .stairStepper), ("stairs", .other),
            ("hk-1", .other),
        ]
        try check(
            codes.allSatisfy { HealthRecordMapping.activity(forCode: $0.0) == $0.1 },
            "Activity codes map as documented.")
        let hrv = try HealthRecordMapping.observation(
            HealthQuantityFacts(id: id, family: .hrvSDNN, value: 42.123456, start: start),
            namespace: "n")
        guard case .quantity(let quantity) = hrv.payload else {
            throw WorkoutError("scenario-failed", "Expected a quantity.")
        }
        try check(
            quantity.value.canonical == "42.123" && quantity.unit == "ms",
            "Quantities keep millisecond precision in the canonical unit.")
        try rejects("invalid-health-value") {
            _ = try HealthRecordMapping.observation(
                HealthQuantityFacts(id: id, family: .restingHeartRate, value: .nan, start: start),
                namespace: "n")
        }
        try rejects("health-family-unsupported") {
            _ = try HealthRecordMapping.observation(
                HealthQuantityFacts(id: id, family: .workout, value: 1, start: start),
                namespace: "n")
        }
        passed.append("record_mapping")

        // HealthKit units, activity codes, errors and anchors, checked against the installed framework.
        func converted(_ value: Double, _ unit: HKUnit, _ family: EvidenceFamily) -> Double {
            HKQuantity(unit: unit, doubleValue: value).doubleValue(
                for: HealthKitChangeSource.unit(family))
        }
        try check(
            abs(converted(1, .count().unitDivided(by: .second()), .restingHeartRate) - 60) < 1e-9
                && abs(converted(0.0425, .second(), .hrvSDNN) - 42.5) < 1e-9
                && abs(converted(2.472, HKUnit(from: "L/(kg*hr)"), .vo2Max) - 41.2) < 1e-9,
            "HealthKit values convert to beats per minute, milliseconds and mL/kg/min.")
        try check(
            HealthKitChangeSource.code(.stairClimbing) == "stairClimbing"
                && HealthKitChangeSource.code(.functionalStrengthTraining)
                    == "functionalStrengthTraining"
                && HealthKitChangeSource.code(.archery)
                    == "hk-\(HKWorkoutActivityType.archery.rawValue)",
            "Workout activity types map to stable codes.")
        try check(
            HealthKitChangeSource.mapped(HKError(.errorDatabaseInaccessible)) == .unavailable
                && HealthKitChangeSource.mapped(HKError(.errorAuthorizationNotDetermined))
                    == .failed("health-authorization-needed"),
            "A locked database is unavailable; missing authorization asks the owner to connect.")
        var invalidAnchor = false
        do {
            _ = try HealthKitChangeSource.decodeAnchor(Data("not an anchor".utf8))
        } catch HealthSourceError.invalidAnchor { invalidAnchor = true }
        try check(invalidAnchor, "An unreadable anchor restarts the reader.")
        if !HealthKitChangeSource.isAvailable {
            var unavailable = false
            do {
                _ = try await HealthKitChangeSource().changes(for: .workout, since: nil, limit: 10)
            } catch HealthSourceError.unavailable { unavailable = true }
            try check(
                unavailable, "Without Health data on this device, the reader reports unavailable.")
        }
        passed.append("healthkit_adapter")

        // Signing expiry from an embedded profile.
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>ExpirationDate</key><date>2026-12-15T10:00:00Z</date>
            <key>Name</key><string>Generated profile</string></dict></plist>
            """
        let profile = Data([0x30, 0x82, 0x00, 0xFF]) + Data(plist.utf8) + Data([0xA0, 0x00])
        try check(
            SigningInfo.expiry(fromProfile: profile)
                == (try EvidenceInstant("2026-12-15T10:00:00Z").date)
                && SigningInfo.expiry(fromProfile: Data("no profile".utf8)) == nil,
            "The signing expiry is read from an embedded profile and missing profiles give nil.")
        passed.append("signing_expiry")
        return passed
    }

    private static func plan(_ journal: PersonalJournal, _ id: String) throws -> TrainingPlanItem {
        let window = try EvidenceWindow(
            start: "2026-03-09T00:00:00-07:00", end: "2026-03-16T00:00:00-07:00",
            timeZone: "America/Mazatlan")
        return try journal.training.trainingPlan(in: window).items.first { $0.session.id == id }!
    }
}
