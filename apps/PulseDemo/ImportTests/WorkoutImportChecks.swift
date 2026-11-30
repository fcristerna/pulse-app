import Foundation

private struct CheckFailure: Error { let message: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw CheckFailure(message: message) }
}

private actor StoreOwner {
    private var store: WorkoutStore
    private let file: URL
    private var calls = 0

    init(file: URL) throws { self.file = file; store = try WorkoutStore(file: file) }
    func apply(_ command: WorkoutCommand) throws -> WorkoutReceipt { try store.apply(command) }
    func log() throws -> WorkoutLog { try store.log(limit: 200) }
    func revisions(_ id: String) throws -> [WorkoutRevision] { try store.revisions(sessionId: id) }
    func reopen() throws { store = try WorkoutStore(file: file) }
    func verify() throws { try store.verifyIntegrity() }

    func failSecondSave(_ command: WorkoutCommand) throws -> WorkoutReceipt {
        calls += 1
        if calls == 2 { throw WorkoutError("storage-error", "Synthetic interrupted save.") }
        return try store.apply(command)
    }

    func loseSecondAcknowledgement(_ command: WorkoutCommand) throws -> WorkoutReceipt {
        calls += 1
        let receipt = try store.apply(command)
        if calls == 2 { throw CancellationError() }
        return receipt
    }
}

private struct FixedReader: WorkoutImportReading {
    let samples: [WorkoutImportSample]
    func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample] {
        samples
    }
}

private struct FailedReader: WorkoutImportReading {
    func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample] {
        throw WorkoutError("synthetic-read-failure", "Synthetic read failure.")
    }
}

private struct CancelledReader: WorkoutImportReading {
    func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample] {
        throw CancellationError()
    }
}

private struct CancellationIgnoringReader: WorkoutImportReading {
    func findWorkouts(in window: WorkoutReadWindow) async throws -> [WorkoutImportSample] {
        withUnsafeCurrentTask { $0?.cancel() }
        return []
    }
}

@main
private struct WorkoutImportChecks {
    static let window = SyntheticWorkoutReader.defaultWindow
    static let clock = Date(timeIntervalSince1970: 2_054_340_000)

    static func run(_ scenario: WorkoutImportScenario, owner: StoreOwner) async
        -> WorkoutImportReport
    {
        await WorkoutImportService(reader: scenario.makeReader(), now: { clock })
            .run(window: scenario.window, apply: { try await owner.apply($0) })
    }

    static func sample(
        id: UUID, start: Date, duration: TimeInterval? = 600,
        source: String = "Synthetic Apple Watch fixture",
        origin: WorkoutImportOrigin = .syntheticAppleWatch,
        kind: WorkoutImportKind = .walking
    ) -> WorkoutImportSample {
        WorkoutImportSample(
            id: id, kind: kind, start: start,
            end: start.addingTimeInterval(1_200), duration: duration, source: source, origin: origin
        )
    }

    static func importSamples(_ samples: [WorkoutImportSample], owner: StoreOwner) async
        -> WorkoutImportReport
    {
        await WorkoutImportService(reader: FixedReader(samples: samples), now: { clock })
            .run(window: window, apply: { try await owner.apply($0) })
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw CheckFailure(message: "Pass a temporary test directory.")
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var passed: [String] = []

        let owner = try StoreOwner(file: folder.appendingPathComponent("workout-import.sqlite"))
        let first = await run(.stairsAndWalking, owner: owner)
        try check(
            first.added == 2 && first.repeated == 0 && first.rejected == 0
                && first.unprocessed == 0 && first.outcome == .completed,
            "Initial two-sample import")
        try check(
            first.lastSuccessfulRead == clock, "Successful read has its own injected timestamp")
        var log = try await owner.log()
        try check(
            log.history.isEmpty && log.inbox.count == 2, "Imported observations require review")
        try check(
            Set(log.inbox.map(\.revision.activity)) == Set([WorkoutActivity.stairStepper, .walk]),
            "Stair climbing and walking are mapped explicitly")
        for entry in log.inbox {
            try check(
                entry.origin == "apple-watch" && entry.observation?.source == "apple-watch",
                "Observation source is explicit")
            try check(
                entry.observation!.externalId.hasPrefix("pulse-demo.synthetic.apple-watch."),
                "Fixture identities cannot masquerade as future real sample UUIDs")
            try check(
                entry.revision.exercises.isEmpty && entry.revision.feeling == nil,
                "Import invents no exercise details or feelings")
            try check(
                entry.observation!.startedAt.hasSuffix(".000000000Z"),
                "Dates have canonical UTC spelling")
        }
        let repeated = await run(.stairsAndWalking, owner: owner)
        try check(
            repeated.added == 0 && repeated.repeated == 2 && repeated.rejected == 0,
            "Stable UUIDs replay instead of appending")
        passed.append("explicit-source-no-fake-details-stable-receipts")

        let late = await run(.delayed, owner: owner)
        try check(
            late.added == 1 && late.repeated == 2, "Delayed reader adds only the distinct late UUID"
        )
        log = try await owner.log()
        try check(log.inbox.count == 3, "Distinct overlapping workouts remain separate")
        let delayedID = SyntheticWorkoutReader.sessionID(for: SyntheticWorkoutReader.delayedID)
        try check(log.inbox.contains { $0.id == delayedID }, "Late workout was actually stored")
        passed.append("late-arrival-and-distinct-overlap")

        let stairsID = SyntheticWorkoutReader.sessionID(for: SyntheticWorkoutReader.stairsID)
        let exercise = try WorkoutExercise(name: "User-confirmed movement", loadKg: nil, reps: nil)
        _ = try await owner.apply(
            WorkoutCommand.review(
                commandId: "synthetic-import-review", sessionId: stairsID,
                expectedRevision: 1, exercises: [exercise], feeling: .steady))
        try await owner.reopen()
        let reopened = await run(.stairsAndWalking, owner: owner)
        try check(
            reopened.repeated == 2 && reopened.added == 0, "Reopen retains durable receipt identity"
        )
        log = try await owner.log()
        try check(
            log.history.first { $0.id == stairsID }?.revision.exercises == [exercise],
            "Import replay preserves reviewed details")
        let reviewedRevisions = try await owner.revisions(stairsID)
        try check(reviewedRevisions.count == 2, "Replay never resets review or appends a revision")
        passed.append("replay-after-reopen-and-user-review")

        let uppercase = UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE")!
        let lowercase = UUID(uuidString: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")!
        let formatter = ISO8601DateFormatter()
        let offsetStart = formatter.date(from: "2035-02-05T17:20:00-07:00")!
        let utcStart = formatter.date(from: "2035-02-06T00:20:00Z")!
        let normalized = await importSamples(
            [sample(id: uppercase, start: offsetStart)], owner: owner)
        let equivalent = await importSamples([sample(id: lowercase, start: utcStart)], owner: owner)
        try check(
            normalized.added == 1 && equivalent.repeated == 1,
            "UUID casing and equivalent offsets normalize")
        let conflict = await importSamples(
            [sample(id: lowercase, start: utcStart.addingTimeInterval(0.5))], owner: owner)
        try check(
            conflict.rejected == 1 && conflict.added == 0 && conflict.outcome == .failed,
            "Changed source facts under a stable identity are rejected")
        try check(
            conflict.issues.first?.code == "command-conflict",
            "Existing command conflict policy governs")
        let normalizedID = SyntheticWorkoutReader.sessionID(for: uppercase)
        let original = try await owner.revisions(normalizedID)
        try check(
            original.count == 1 && original[0].startedAt == "2035-02-06T00:20:00.000Z",
            "Conflict preserves the original observation")
        let precisionID = UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEF")!
        let fine = await importSamples(
            [sample(id: precisionID, start: utcStart.addingTimeInterval(0.000125))], owner: owner)
        try check(fine.added == 1, "Sub-millisecond source time can be represented")
        let changedFine = await importSamples(
            [sample(id: precisionID, start: utcStart.addingTimeInterval(0.000250))], owner: owner)
        try check(
            changedFine.rejected == 1,
            "Canonicalization does not collapse distinct sub-millisecond starts")
        passed.append("normalized-identity-canonical-precision-and-conflicts")

        let partial = await run(.partial, owner: owner)
        try check(
            partial.added == 2 && partial.rejected == 1 && partial.unprocessed == 0
                && partial.outcome == .failed && partial.lastSuccessfulRead == clock,
            "Partial report separates acknowledged additions, rejection and read success")
        try check(
            partial.issues.filter { $0.code == "duration-precision-omitted" }.count == 1,
            "Nonintegral-minute duration creates a non-rejecting omission issue")
        try check(
            partial.issues.filter { $0.code == "unsupported-source" }.count == 1,
            "Unsupported source is isolated")
        for id in [
            SyntheticWorkoutReader.missingDurationID, SyntheticWorkoutReader.preciseDurationID,
        ] {
            let entry = try await owner.revisions(SyntheticWorkoutReader.sessionID(for: id))
            try check(
                entry.count == 1 && entry[0].durationMinutes == nil
                    && entry[0].exercises.isEmpty && entry[0].feeling == nil,
                "Unknown duration is saved without fabricated values")
        }
        let strength = await run(.strength, owner: owner)
        let strengthEntry = try await owner.revisions(
            SyntheticWorkoutReader.sessionID(for: SyntheticWorkoutReader.strengthID))
        try check(
            strength.added == 1 && strengthEntry[0].durationMinutes == 65
                && strengthEntry[0].activity == .strength,
            "Exact positive whole minutes are preserved")
        passed.append("partial-save-unknown-duration-and-lossless-whole-minutes")

        let before = try await owner.log()
        let empty = await run(.empty, owner: owner)
        let unavailable = await run(.unavailable, owner: owner)
        let failed = await WorkoutImportService(reader: FailedReader()).run(
            window: window, apply: { try await owner.apply($0) })
        let cancelled = await WorkoutImportService(reader: CancelledReader()).run(
            window: window, apply: { try await owner.apply($0) })
        try check(
            empty.outcome == .noResults && empty.lastSuccessfulRead == clock && empty.added == 0,
            "Empty read advances only read status, not authorization or activity")
        try check(
            empty.message
                == "No workouts were returned for this window. You can try again or log a workout manually.",
            "Empty state is neutral and offers another attempt or manual recording")
        try check(
            unavailable.outcome == .unavailable && unavailable.lastSuccessfulRead == nil,
            "Unavailable read cannot replace the preceding successful timestamp")
        try check(
            failed.outcome == .failed && failed.lastSuccessfulRead == nil,
            "Failed read has no successful-read timestamp")
        try check(
            cancelled.isCancelled && cancelled.lastSuccessfulRead == nil && cancelled.added == 0,
            "Cancelled read acknowledges no writes")
        let cancelledAfterRead = await Task {
            await WorkoutImportService(reader: CancellationIgnoringReader(), now: { clock })
                .run(window: window, apply: { try await owner.apply($0) })
        }.value
        try check(
            cancelledAfterRead.isCancelled && cancelledAfterRead.outcome == .failed
                && cancelledAfterRead.added == 0 && cancelledAfterRead.lastSuccessfulRead == clock,
            "A non-cooperative empty read cannot hide cancellation or claim a completed import")
        let after = try await owner.log()
        try check(
            before.inbox.count == after.inbox.count && before.history.count == after.history.count,
            "Non-result reads leave existing data intact")
        passed.append("empty-unavailable-failed-and-cancelled-read-states")

        let interruptedOwner = try StoreOwner(
            file: folder.appendingPathComponent("interrupted.sqlite"))
        let interrupted = await WorkoutImportService(
            reader: WorkoutImportScenario.stairsAndWalking.makeReader()
        )
        .run(window: window, apply: { try await interruptedOwner.failSecondSave($0) })
        try check(
            interrupted.added == 1 && interrupted.rejected == 0 && interrupted.unprocessed == 1
                && interrupted.outcome == .failed,
            "Save failure retains precise partial acknowledgement counts")
        try await interruptedOwner.reopen()
        let retry = await run(.stairsAndWalking, owner: interruptedOwner)
        try check(
            retry.added == 1 && retry.repeated == 1,
            "Retry after interrupted save recovers without duplication")
        passed.append("partial-acknowledgement-and-retry-after-reopen")

        let lostOwner = try StoreOwner(file: folder.appendingPathComponent("lost-ack.sqlite"))
        let lost = await WorkoutImportService(
            reader: WorkoutImportScenario.stairsAndWalking.makeReader()
        )
        .run(window: window, apply: { try await lostOwner.loseSecondAcknowledgement($0) })
        try check(
            lost.isCancelled && lost.added == 1 && lost.unprocessed == 1,
            "Cancellation after commit never invents an acknowledgement")
        try await lostOwner.reopen()
        let reconcile = await run(.stairsAndWalking, owner: lostOwner)
        try check(
            reconcile.added == 0 && reconcile.repeated == 2,
            "Retry reconciles a committed write with a lost acknowledgement")
        passed.append("cancellation-after-commit-reconciles-by-receipt")

        for code in ["invalid-state", "invalid-input"] {
            let unreadable = await WorkoutImportService(
                reader: WorkoutImportScenario.stairsAndWalking.makeReader()
            )
            .run(
                window: window,
                apply: { _ in throw WorkoutError(code, "Synthetic unreadable stored payload.") })
            try check(
                unreadable.added == 0 && unreadable.rejected == 0 && unreadable.unprocessed == 2
                    && unreadable.outcome == .failed
                    && unreadable.issues.first?.code == "save-failed",
                "Stored-payload failures stop as unacknowledged writes, not sample rejections")
        }
        passed.append("unreadable-stored-payload-is-not-a-sample-rejection")

        let stairsKindID = UUID(uuidString: "10000000-0000-4000-8000-000000000080")!
        let ambiguous = await importSamples(
            [sample(id: stairsKindID, start: utcStart, kind: .stairs)], owner: owner)
        let ambiguousEntry = try await owner.revisions(
            SyntheticWorkoutReader.sessionID(for: stairsKindID))
        try check(
            ambiguous.added == 1 && ambiguousEntry[0].activity == .other,
            "Plain stairs do not imply the stair-stepper machine")
        let tinyID = UUID(uuidString: "10000000-0000-4000-8000-000000000081")!
        let tiny = await importSamples(
            [sample(id: tinyID, start: utcStart, duration: .leastNonzeroMagnitude)], owner: owner)
        let tinyEntry = try await owner.revisions(SyntheticWorkoutReader.sessionID(for: tinyID))
        try check(
            tiny.added == 1 && tiny.rejected == 0 && tinyEntry[0].durationMinutes == nil
                && tiny.issues.first?.code == "duration-precision-omitted",
            "Tiny positive durations cannot underflow into an invented zero-minute duration")
        passed.append("ambiguous-stairs-and-positive-duration-underflow")

        let invalidID = UUID(uuidString: "10000000-0000-4000-8000-000000000099")!
        let invalids = [
            sample(id: invalidID, start: window.end),
            sample(id: invalidID, start: utcStart, duration: 0),
            sample(id: invalidID, start: utcStart, duration: .nan),
            sample(id: invalidID, start: utcStart, source: "Apple Watch", origin: .unsupported),
        ]
        let invalid = await importSamples(invalids, owner: owner)
        try check(
            invalid.added == 0 && invalid.rejected == 4 && invalid.unprocessed == 0,
            "Reader output is independently validated; names never prove source attribution")
        do {
            _ = try WorkoutReadWindow(start: utcStart, end: utcStart.addingTimeInterval(1_201))
            throw CheckFailure(message: "Overbroad read window accepted")
        } catch let error as WorkoutError {
            try check(error.code == "invalid-read-window", "Window error is explicit")
        }
        try await owner.verify()
        try await interruptedOwner.verify()
        try await lostOwner.verify()
        passed.append("bounded-window-invalid-values-and-store-integrity")

        let output: [String: Any] = [
            "status": "PASS", "environment": "macOS-native-synthetic-only",
            "checks": passed, "healthkit_authorization": false, "network": false,
            "device_test": false,
        ]
        print(
            String(
                decoding: try JSONSerialization.data(
                    withJSONObject: output, options: [.sortedKeys]), as: UTF8.self))
    }
}
