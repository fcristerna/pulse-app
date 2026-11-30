import Foundation

enum LegacyV4Fixture {
    static let prefix = "pulse-synthetic-test."
    static func manual() throws -> WorkoutCommand {
        try .saveManual(
            commandId: prefix + "legacy-save", sessionId: prefix + "manual-a", activity: .strength,
            startedAt: "2035-02-22T07:00:00-07:00", durationMinutes: 45,
            exercises: [.init(name: "Goblet squat", loadKg: 20, reps: 12)], feeling: nil)
    }
    static func correction() throws -> WorkoutCommand {
        try .correctManual(
            commandId: prefix + "legacy-correct", sessionId: prefix + "manual-a",
            expectedRevision: 1,
            activity: .strength, startedAt: "2035-02-22T07:00:00-07:00", durationMinutes: 45,
            exercises: [
                .init(name: "Goblet squat", loadKg: 22.5, reps: 10, catalogID: "goblet-squat")
            ], feeling: .steady)
    }
    static func watch() throws -> WorkoutCommand {
        try .receive(
            commandId: prefix + "legacy-receive", sessionId: prefix + "watch-a",
            observation: .init(
                source: "apple-watch", externalId: "generated-fixture-watch-a", activity: .strength,
                startedAt: "2035-02-20T17:20:00-07:00", durationMinutes: 65))
    }
    static func review() throws -> WorkoutCommand {
        try .review(
            commandId: prefix + "legacy-review", sessionId: prefix + "watch-a", expectedRevision: 1,
            exercises: [.init(name: "Seated row", loadKg: nil, reps: 8)], feeling: nil)
    }
    static func generate(file: URL, archive: URL) throws {
        let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
        let clock = try EvidenceInstant("2035-02-22T17:00:00Z").date
        for command in [try manual(), try correction(), try watch(), try review()] {
            _ = try store.database.transaction {
                try store.applyWithinTransaction(command, recordedAt: clock.timeIntervalSince1970)
            }
        }
        let session = try TrainingPlanSession(
            id: prefix + "plan-a", activity: .strength,
            start: "2035-02-22T14:00:00Z", end: "2035-02-22T15:00:00Z", strengthFocus: "push")
        _ = try store.applyPlanCommand(
            .accept(actionID: prefix + "plan-accept", session: session), recordedAt: clock)
        _ = try store.applyPlanCommand(
            .linkExisting(
                actionID: prefix + "plan-link", itemID: session.id, expectedVersion: 1,
                workoutID: prefix + "manual-a"), recordedAt: clock)
        for page in try SampleHealthEvidence.initialPages() {
            _ = try store.applyEvidencePage(page, acceptedAt: SampleHealthEvidence.initialNow)
        }
        try store.verifyIntegrity()
        try store.exportArchive().write(to: archive)
    }
    static func assertLegacyReplay(_ store: WorkoutStore) throws {
        for (command, expected) in [
            (try manual(), 1), (try correction(), 2), (try watch(), 1), (try review(), 2),
        ] {
            let receipt = try store.apply(command)
            guard receipt.replay, receipt.revision == expected else {
                throw WorkoutError(
                    "test-failure", "Authentic old command failed to replay its original receipt.")
            }
        }
    }
}

#if LEGACY
    @main struct LegacyV4Driver {
        static func main() throws {
            let args = CommandLine.arguments
            guard args.count >= 3 else {
                throw WorkoutError("test-failure", "Missing generated fixture path.")
            }
            let file = URL(fileURLWithPath: args[2])
            if args[1] == "generate" {
                guard args.count == 4 else {
                    throw WorkoutError("test-failure", "Missing archive path.")
                }
                try LegacyV4Fixture.generate(file: file, archive: URL(fileURLWithPath: args[3]))
                print("AUTHENTIC_V4_FORMAT3_GENERATED")
            } else if args[1] == "reject-db" {
                do { _ = try WorkoutStore(file: file) } catch let error as WorkoutError
                    where error.code == "unsupported-schema"
                { print("OLD_READER_UNSUPPORTED_SCHEMA"); return }
                throw WorkoutError(
                    "test-failure", "Old reader unexpectedly opened a new capability store.")
            } else if args[1] == "reject-archive" {
                let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
                do {
                    try store.restoreArchive(Data(contentsOf: URL(fileURLWithPath: args[3])))
                } catch let error as WorkoutError where error.code == "unsupported-archive" {
                    guard try store.log().history.isEmpty, try store.log().inbox.isEmpty else {
                        throw WorkoutError(
                            "test-failure", "Rejected archive changed the old store.")
                    }
                    print("OLD_READER_UNSUPPORTED_ARCHIVE"); return
                }
                throw WorkoutError(
                    "test-failure", "Old reader unexpectedly imported the new archive.")
            } else if args[1] == "replay" {
                let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
                try LegacyV4Fixture.assertLegacyReplay(store)
                print("OLD_READER_PREUPGRADE_BACKUP_REPLAY")
            } else {
                throw WorkoutError("test-failure", "Unknown legacy mode.")
            }
        }
    }
#endif
