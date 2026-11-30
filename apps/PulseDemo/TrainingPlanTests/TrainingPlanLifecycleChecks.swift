import CryptoKit
import Darwin
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw CheckFailure(description: message) }
}

private func reject(_ code: String, _ run: () throws -> Void) throws {
    do { try run() } catch let error as WorkoutError {
        try require(error.code == code, "Expected \(code), got \(error.code)")
        return
    }
    throw CheckFailure(description: "Expected rejection \(code)")
}

private let start = "2035-02-20T09:00:00-07:00"
private let end = "2035-02-20T10:30:00-07:00"
private let movedStart = "2035-02-21T09:00:00-07:00"
private let movedEnd = "2035-02-21T10:30:00-07:00"
private let window = try! EvidenceWindow(
    start: "2035-02-19T00:00:00-07:00",
    end: "2035-02-26T00:00:00-07:00", timeZone: "America/Mazatlan")
private let clock = try! EvidenceInstant("2035-02-19T15:00:00Z").date
private let prefix = "pulse-synthetic-test.plan."

private func accepted(
    id: String, startAt: String = start, endAt: String = end,
    activity: WorkoutActivity = .strength, focus: String? = "push"
) throws -> TrainingPlanCommand {
    try TrainingPlanCommand.accept(
        actionID: prefix + "accept." + id,
        session: TrainingPlanSession(
            id: id, activity: activity, start: startAt, end: endAt, strengthFocus: focus))
}

private func save(
    id: String, planVersion: Int, actualStart: String = movedStart,
    activity: WorkoutActivity = .strength
) throws -> TrainingPlanCommand {
    let exercise = try WorkoutExercise(
        name: "Seated Cable Row", loadKg: nil, reps: nil, catalogID: "seated-cable-row")
    let command = try WorkoutCommand.saveManual(
        commandId: prefix + "workout." + id,
        sessionId: TrainingPlanSession.workoutID(for: id), activity: activity,
        startedAt: actualStart,
        exercises: [exercise], feeling: .steady)
    return try .saveAndLink(
        actionID: prefix + "log." + id, itemID: id, expectedVersion: planVersion, workout: command)
}

private func count(_ file: URL, table: String) throws -> Int {
    try SQLiteDatabase(file: file).rows("SELECT count(*) FROM \(table)") { $0.integer(0) }.first!
}

private func child(_ mode: String, file: URL, argument: String) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [mode, file.path, argument]
    return process
}

private func removingPlanReceipt(from archive: Data) throws -> Data {
    guard var envelope = try JSONSerialization.jsonObject(with: archive) as? [String: Any],
        let encoded = envelope["payload"] as? String, let data = Data(base64Encoded: encoded),
        var body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        var plans = body["plans"] as? [String: Any],
        var tables = plans["tables"] as? [String: Any],
        var rows = tables["training_plan_receipts"] as? [[Any]], !rows.isEmpty
    else {
        throw CheckFailure(description: "No planning receipt to remove from current format")
    }
    rows.removeLast()
    tables["training_plan_receipts"] = rows
    plans["tables"] = tables
    body["plans"] = plans
    let changed = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    envelope["payload"] = changed.base64EncodedString()
    envelope["sha256"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
    return try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
}

@main
private struct TrainingPlanLifecycleChecks {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else {
            throw CheckFailure(description: "Provide a command and two synthetic paths")
        }
        if args[1] == "interrupt" {
            let phase = args[3]
            let store = try WorkoutStore(file: URL(fileURLWithPath: args[2]))
            _ = try store.applyPlanCommand(
                save(id: "interrupted", planVersion: 1), recordedAt: clock,
                afterWorkout: { if phase == "after-workout" { _exit(81) } },
                beforeCommit: { if phase == "before-commit" { _exit(81) } })
            if phase == "after-commit" { _exit(81) }
            throw CheckFailure(description: "Interruption phase was not reached")
        }
        if args[1] == "race" {
            let store = try WorkoutStore(file: URL(fileURLWithPath: args[2]))
            do {
                _ = try store.applyPlanCommand(accepted(id: args[3]), recordedAt: clock)
                _exit(82)
            } catch let error as WorkoutError where error.code == "plan-overlap" {
                _exit(83)
            }
        }
        guard args[1] == "suite" else {
            throw CheckFailure(description: "Unknown runner invocation")
        }
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let oldArchive = URL(fileURLWithPath: args[3])
        try checkTransitions(root)
        try checkRecovery(root)
        try checkRace(root)
        try checkArchive(root, oldArchive: oldArchive)
        try checkSourceTiming(root)
        print(
            #"{"status":"PASS","groups":["explicit-idempotent-accept","overlap-and-expected-version","move-retains-other-commitments","link-save-and-workout-correction","actual-strength-focus-chronology","cancel-history-and-replacement","three-process-interruptions","separate-writer-race","authentic-v3-and-format2","format3-roundtrip-and-clear","exact-sourced-workout-planning-clock"]}"#
        )
    }

    static func checkTransitions(_ root: URL) throws {
        let file = root.appendingPathComponent("workouts.sqlite")
        let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
        let plan = try accepted(id: "push")
        let first = try store.applyPlanCommand(plan, recordedAt: clock)
        try require(first.version == 1 && !first.replay, "Accept writes first revision")
        try require(
            store.applyPlanCommand(plan, recordedAt: clock).replay, "Identical acceptance replays")
        let conflict = try TrainingPlanCommand.accept(
            actionID: prefix + "accept.push",
            session: TrainingPlanSession(
                id: "push", activity: .strength, start: movedStart, end: movedEnd))
        try reject("plan-action-conflict") { _ = try store.applyPlanCommand(conflict) }
        try reject("plan-overlap") { _ = try store.applyPlanCommand(accepted(id: "overlap")) }
        let hybrid = try accepted(
            id: "hybrid", startAt: "2035-02-20T17:00:00-07:00",
            endAt: "2035-02-20T18:00:00-07:00", activity: .hybrid, focus: nil)
        _ = try store.applyPlanCommand(hybrid, recordedAt: clock)

        let move = try TrainingPlanCommand.move(
            actionID: prefix + "move.push", itemID: "push",
            expectedVersion: 1, start: movedStart, end: movedEnd)
        let moved = try store.applyPlanCommand(move, recordedAt: clock)
        try require(moved.version == 2, "Move appends a revision")
        try require(store.applyPlanCommand(move, recordedAt: clock).replay, "Move replays")
        try reject("stale-plan-version") {
            _ = try store.applyPlanCommand(
                .cancel(actionID: prefix + "stale.push", itemID: "push", expectedVersion: 1))
        }
        let firstReopen = try WorkoutStore(file: file)
        let acceptedWeek = try firstReopen.trainingPlan(in: window)
        try require(
            acceptedWeek.items.count == 2 && acceptedWeek.items.first?.session == hybrid.session,
            "Changing strength must leave other accepted sessions intact")

        let completedPush = try save(
            id: "push", planVersion: 2, actualStart: "2035-02-21T10:00:00-08:00")
        let completion = try firstReopen.applyPlanCommand(completedPush, recordedAt: clock)
        let loggedID = TrainingPlanSession.workoutID(for: "push")
        try require(
            completion.version == 3 && completion.workoutReceipt?.sessionId == loggedID,
            "Plan records an ordinary saved workout receipt")
        try require(
            firstReopen.applyPlanCommand(completedPush).replay
                && firstReopen.log().history.count == 1,
            "Retry writes no second linked workout")

        let push = try firstReopen.trainingPlan(in: window).items.first { $0.session.id == "push" }!
        try require(
            push.isCompleted
                && push.workout?.revision.exercises.first?.catalogID == "seated-cable-row",
            "Plan completion is derived from actual exercise data")
        let edit = try WorkoutCommand.correctManual(
            commandId: prefix + "correct.push", sessionId: loggedID,
            expectedRevision: 1, activity: .strength, startedAt: "2035-02-21T10:00:00-08:00",
            durationMinutes: 85, exercises: push.workout!.revision.exercises, feeling: .hard)
        _ = try firstReopen.apply(edit)
        let updated = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
        let corrected = try updated.trainingPlan(in: window).items.first {
            $0.session.id == "push"
        }!
        try require(
            corrected.workout?.revision.version == 2 && corrected.workout?.revision.feeling == .hard
                && corrected.session == push.session,
            "Correcting History keeps the plan and its link")
        try reject("plan-already-linked") {
            _ = try updated.applyPlanCommand(
                .move(
                    actionID: prefix + "completed.move", itemID: "push",
                    expectedVersion: 3, start: start, end: end))
        }

        let logHybrid = try save(
            id: "hybrid", planVersion: 1, actualStart: "2035-02-22T10:00:00Z", activity: .hybrid)
        _ = try updated.applyPlanCommand(logHybrid, recordedAt: clock)
        _ = try updated.applyPlanCommand(
            accepted(
                id: "pull", startAt: "2035-02-22T12:00:00Z",
                endAt: "2035-02-22T13:30:00Z", focus: "pull"), recordedAt: clock)
        _ = try updated.applyPlanCommand(
            save(
                id: "pull", planVersion: 1,
                actualStart: "2035-02-21T11:00:00-06:00"), recordedAt: clock)
        try require(
            updated.lastCompletedStrengthPlan()?.session.id == "push",
            "Later wall clock in another time zone must not advance rotation out of order")
        try require(
            updated.lastCompletedStrengthPlan(before: "2035-02-21T17:30:00Z")?.session.id == "pull",
            "Rotation cutoff reads completed strength before the requested instant")

        _ = try updated.applyPlanCommand(accepted(id: "cancelled"), recordedAt: clock)
        let cancel = try TrainingPlanCommand.cancel(
            actionID: prefix + "cancel.once", itemID: "cancelled", expectedVersion: 1)
        _ = try updated.applyPlanCommand(cancel, recordedAt: clock)
        try require(updated.applyPlanCommand(cancel, recordedAt: clock).replay, "Cancel replays")
        try reject("plan-cancelled") {
            _ = try updated.applyPlanCommand(save(id: "cancelled", planVersion: 2))
        }
        _ = try updated.applyPlanCommand(accepted(id: "replacement"), recordedAt: clock)
        let week = try updated.trainingPlan(in: window)
        try require(
            week.items.first(where: { $0.session.id == "cancelled" })?.isCancelled == true,
            "Cancelled session keeps its durable record and frees the interval")
        try updated.verifyIntegrity()
    }

    static func checkRecovery(_ root: URL) throws {
        for phase in ["after-workout", "before-commit", "after-commit"] {
            let file = root.appendingPathComponent("interrupt-\(phase).sqlite")
            _ = try WorkoutStore(file: file).applyPlanCommand(
                accepted(id: "interrupted"), recordedAt: clock)
            let process = child("interrupt", file: file, argument: phase)
            try process.run()
            process.waitUntilExit()
            try require(process.terminationStatus == 81, "Child must reach interruption point")
            let reopened = try WorkoutStore(file: file)
            let committed = phase == "after-commit"
            let beforeRetry = try reopened.trainingPlan(in: window).items.first!
            try require(
                beforeRetry.isCompleted == committed && beforeRetry.version == (committed ? 2 : 1),
                "Plan completion must agree with transaction outcome")
            try require(
                reopened.log().history.count == (committed ? 1 : 0),
                "Workout save leaked ahead of plan commit")
            try require(
                count(file, table: "training_plan_links") == (committed ? 1 : 0),
                "Link not atomic with workout")
            let receipt = try reopened.applyPlanCommand(
                save(id: "interrupted", planVersion: 1), recordedAt: clock)
            try require(
                receipt.replay == committed && reopened.log().history.count == 1,
                "Exactly one linked workout exists after retry")
            try require(
                count(file, table: "training_plan_receipts") == 2
                    && count(file, table: "training_plan_links") == 1,
                "Acceptance and completion receipts must commit once each")
            try reopened.verifyIntegrity()
        }
    }

    static func checkRace(_ root: URL) throws {
        let file = root.appendingPathComponent("race.sqlite")
        _ = try WorkoutStore(file: file)
        let children = ["competing-a", "competing-b"].map {
            child("race", file: file, argument: $0)
        }
        for process in children { try process.run() }
        for process in children { process.waitUntilExit() }
        try require(
            children.map(\.terminationStatus).sorted() == [82, 83],
            "Only one competing acceptance should commit")
        let reopened = try WorkoutStore(file: file)
        try require(
            reopened.trainingPlan(in: window).items.count == 1,
            "Competing writer left an extra plan")
    }

    static func checkSourceTiming(_ root: URL) throws {
        let store = try WorkoutStore(file: root.appendingPathComponent("sourced.sqlite"))
        let source = try SampleHealthEvidence.initialPages().first { $0.feed.id == "workouts-1" }!
        guard case .upsert(let observation) = source.operations[0] else {
            throw CheckFailure(description: "Missing exact timing fixture")
        }
        _ = try store.applyEvidencePage(source, acceptedAt: clock)
        let pending = try store.log().inbox.first!
        _ = try store.applyPlanCommand(
            accepted(
                id: "sourced", startAt: "2035-02-21T10:00:00Z",
                endAt: "2035-02-21T11:00:00Z"), recordedAt: clock)
        let review = try WorkoutCommand.review(
            commandId: prefix + "source.review", sessionId: pending.id,
            expectedRevision: pending.revision.version, exercises: [], feeling: .steady)
        _ = try store.applyPlanCommand(
            .saveAndLink(
                actionID: prefix + "source.link", itemID: "sourced",
                expectedVersion: 1, workout: review), recordedAt: clock)
        let items = try store.trainingPlan(in: window).items
        try require(
            items.first?.workout?.revision.durationMinutes == nil,
            "Fixture should have only exact timing")
        let end = try EvidenceInstant("2035-02-21T11:06:00.125Z").date
        try require(
            SyntheticTrainingWeek.clock(for: items) == end,
            "Planning must start after the exact workout end when it is known")
        let delete = try EvidencePage(
            feed: source.feed, pageID: "test-withdraw-workout",
            expectedCheckpoint: source.nextCheckpoint, nextCheckpoint: "withdrawn",
            operations: [.remove(observation.key)])
        _ = try store.applyEvidencePage(delete, acceptedAt: clock)
        let withdrawn = try store.trainingPlan(in: window).items
        try require(
            withdrawn.first?.isCompleted == true && withdrawn.first?.workout?.sourceRemoved == true,
            "Owner-confirmed activity remains completed after source removal")
        try require(
            SyntheticTrainingWeek.clock(for: withdrawn) < end,
            "A withdrawn exact source end must not persist as an active planning input")
    }

    static func checkArchive(_ root: URL, oldArchive: URL) throws {
        let migratedFile = root.appendingPathComponent("migrate.sqlite")
        let migrated = try WorkoutStore(file: migratedFile, syntheticMaintenance: .integrationTests)
        try require(
            migrated.trainingPlan(in: window).items.isEmpty,
            "Migrating the v3 store must keep the plan empty")
        let fromArchiveFile = root.appendingPathComponent("restored-v3.sqlite")
        let fromArchive = try WorkoutStore(
            file: fromArchiveFile, syntheticMaintenance: .integrationTests)
        try fromArchive.restoreArchive(Data(contentsOf: oldArchive))
        let evidence = try migrated.evidenceSnapshot(in: SampleHealthEvidence.window)
        try require(
            fromArchive.evidenceSnapshot(in: SampleHealthEvidence.window) == evidence,
            "Restored format 2 and migrated v3 evidence must match")
        try require(
            fromArchive.trainingPlan(in: window).items.isEmpty, "Format 2 has no plan history")

        let sourceFile = root.appendingPathComponent("workouts.sqlite")
        let source = try WorkoutStore(file: sourceFile, syntheticMaintenance: .integrationTests)
        let archive = try source.exportArchive()
        let archiveFile = root.appendingPathComponent("independent.pulsearchive")
        try archive.write(to: archiveFile)
        let invalidFile = root.appendingPathComponent("invalid-format3.sqlite")
        let invalid = try WorkoutStore(file: invalidFile, syntheticMaintenance: .integrationTests)
        try reject("invalid-archive") {
            try invalid.restoreArchive(removingPlanReceipt(from: archive))
        }
        let afterRejection = try WorkoutStore(file: invalidFile)
        try require(
            afterRejection.trainingPlan(in: window).items.isEmpty
                && afterRejection.log().history.isEmpty,
            "Checksummed archive with a missing action must leave the destination empty")
        try afterRejection.verifyIntegrity()
        let restoredFile = root.appendingPathComponent("restored-plan.sqlite")
        let restored = try WorkoutStore(file: restoredFile, syntheticMaintenance: .integrationTests)
        try restored.restoreArchive(archive)
        let reopened = try WorkoutStore(file: restoredFile, syntheticMaintenance: .integrationTests)
        try require(
            reopened.exportArchive() == archive, "New archive should round-trip byte-for-byte")
        try require(
            reopened.applyPlanCommand(accepted(id: "push")).replay,
            "Accepted plan replay survives archive restore")
        let linked = try reopened.trainingPlan(in: window).items.first { $0.session.id == "push" }!
        try require(
            linked.workout?.revision.feeling == .hard,
            "The archive retains current corrected actual results")
        try reject("restore-destination-not-empty") { try reopened.restoreArchive(archive) }
        try reopened.clearSyntheticData()
        try require(
            WorkoutStore(file: restoredFile).trainingPlan(in: window).items.isEmpty,
            "All-data clear removes plan rows and associations")
        try require(
            Data(contentsOf: archiveFile) == archive, "Clear must preserve an independent export")
        try reopened.verifyIntegrity()
    }
}
