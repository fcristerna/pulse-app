import Foundation

@main
struct SoccerMigrationChecks {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard directory.lastPathComponent.hasPrefix("pulse-soccer-check-") else {
            throw WorkoutError("test-scope", "Use a generated disposable directory.")
        }
        let file = directory.appendingPathComponent("workout.sqlite")
        let session = "pulse-synthetic-test.soccer.acceptance"
        let command = try WorkoutCommand.saveManual(
            commandId: "pulse-synthetic-test.soccer.record", sessionId: session,
            activity: .soccer, startedAt: "2035-02-22T17:30:00-07:00", exercises: []
        )
        let archive: Data
        do {
            let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
            let receipt = try store.apply(command)
            guard !receipt.replay, receipt.sessionId == session else {
                throw WorkoutError("test-save", "A new soccer session gets its own receipt.")
            }
            archive = try store.exportArchive()
        }
        let reopened = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
        let history = try reopened.revisions(sessionId: session)
        guard history.count == 1, let first = history.first, first.activity == .soccer,
            try reopened.apply(command).replay
        else {
            throw WorkoutError(
                "test-reopen", "The soccer activity or receipt changed during reopen.")
        }
        do {
            try requireLegacyWorkoutPayload(JSONEncoder().encode(first))
            throw WorkoutError("test-legacy", "A soccer revision was allowed as a legacy payload.")
        } catch let problem as WorkoutError where problem.code == "unsupported-payload-capability" {
        }
        let restored = try WorkoutStore(
            file: directory.appendingPathComponent("restored.sqlite"),
            syntheticMaintenance: .integrationTests)
        try restored.restoreArchive(archive)
        guard try restored.revisions(sessionId: session).first?.activity == .soccer,
            try restored.apply(command).replay,
            WorkoutImportKind.soccer.activity == .soccer
        else {
            throw WorkoutError(
                "test-archive", "The archive or source mapping changed the recorded activity.")
        }
        try restored.verifyIntegrity()
        print(
            "PASS: an explicit soccer session survives reopen, replay and archive recovery; legacy claims are rejected."
        )
    }
}
