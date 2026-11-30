import Foundation
import Darwin

private func ensure(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw WorkoutError("test-failure", message) }
}
enum SetUpgradeFixture {
    static func row(reordered: Bool = false) throws -> WorkoutExercise {
        let a = try WorkoutSet(id: "set-a", reps: reordered ? 9 : 8, loadKg: 20)
        let b = try WorkoutSet(id: "set-b", reportedRepRange: .init(lower: 7, upper: 9))
        return try WorkoutExercise(
            name: "Goblet Squat", loadKg: nil, reps: nil, catalogID: "goblet-squat",
            exerciseID: "exercise-a", sets: reordered ? [b, a] : [a, b])
    }
    static func save() throws -> WorkoutCommand {
        try .saveManual(
            commandId: LegacyV4Fixture.prefix + "set-save",
            sessionId: LegacyV4Fixture.prefix + "set-session",
            activity: .strength, startedAt: "2035-02-23T07:00:00-07:00", exercises: [row()])
    }
    static func correction() throws -> WorkoutCommand {
        try .correctManual(
            commandId: LegacyV4Fixture.prefix + "set-correct",
            sessionId: LegacyV4Fixture.prefix + "set-session",
            expectedRevision: 1, activity: .strength, startedAt: "2035-02-23T07:00:00-07:00",
            exercises: [row(reordered: true)])
    }
    static func assertCurrent(_ store: WorkoutStore) throws {
        let history = try store.revisions(sessionId: LegacyV4Fixture.prefix + "set-session")
        try ensure(
            history.count == 2 && history[0].version == 1 && history[1].version == 2,
            "Ordered new revision history")
        let row = history[1].exercises[0]
        try ensure(
            row.exerciseID == "exercise-a" && row.sets?.map(\.id) == ["set-b", "set-a"],
            "Actual row/set IDs and order persisted")
        try ensure(
            row.reps == nil && row.loadKg == nil && row.sets?[0].reps == nil
                && row.sets?[0].loadKg == nil, "Optional unknowns retained through reopen")
        try ensure(
            row.sets?[0].reportedRepRange?.lower == 7 && row.sets?[1].reps == 9,
            "Reported range distinct from exact count")
        try LegacyV4Fixture.assertLegacyReplay(store)
        try ensure(
            try store.apply(save()).replay && store.apply(correction()).replay,
            "New receipt retries after correction")
        try store.verifyIntegrity()
    }
}

@main struct UpgradeChecks {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            throw WorkoutError("test-failure", "Missing generated test path.")
        }
        let mode = args[1], file = URL(fileURLWithPath: args[2])
        if mode == "reject-open" {
            do { _ = try WorkoutStore(file: file) } catch let error as WorkoutError {
                print("REJECTED_OPEN=\(error.code)"); return
            } catch { print("REJECTED_OPEN=invalid-payload"); return }
            throw WorkoutError("test-failure", "Invalid legacy store unexpectedly opened.")
        }
        let store = try WorkoutStore(file: file, syntheticMaintenance: .integrationTests)
        if mode == "migrate" {
            try LegacyV4Fixture.assertLegacyReplay(store)
            try store.verifyIntegrity(); print("MIGRATED_LEGACY_REPLAY")
        } else if mode == "flow" {
            try LegacyV4Fixture.assertLegacyReplay(store)
            try ensure(try !store.apply(SetUpgradeFixture.save()).replay, "New save first receipt")
            try ensure(
                try !store.apply(SetUpgradeFixture.correction()).replay,
                "New correction first receipt")
            try SetUpgradeFixture.assertCurrent(store)
            let conflict = try WorkoutCommand.saveManual(
                commandId: LegacyV4Fixture.prefix + "set-save",
                sessionId: LegacyV4Fixture.prefix + "set-session", activity: .strength,
                startedAt: "2035-02-23T07:00:00-07:00",
                exercises: [SetUpgradeFixture.row(reordered: true)])
            do {
                _ = try store.apply(conflict);
                throw WorkoutError("test-failure", "Changed request replay accepted.")
            } catch let error as WorkoutError where error.code == "command-conflict" {}
            let stale = try WorkoutCommand.correctManual(
                commandId: LegacyV4Fixture.prefix + "stale-set",
                sessionId: LegacyV4Fixture.prefix + "set-session", expectedRevision: 1,
                activity: .strength,
                startedAt: "2035-02-23T07:00:00-07:00", exercises: [])
            do {
                _ = try store.apply(stale);
                throw WorkoutError("test-failure", "Stale correction accepted.")
            } catch let error as WorkoutError where error.code == "stale-revision" {}
            try ensure(
                try store.revisions(sessionId: LegacyV4Fixture.prefix + "set-session").count == 2,
                "Rejected actions left no history")
            try store.exportArchive().write(to: URL(fileURLWithPath: args[3]))
            print("SET_SAVE_CORRECT_RETRY_CONFLICT_EXPORT")
        } else if mode == "reopen" {
            try SetUpgradeFixture.assertCurrent(store); print("REOPEN_IDS_NILS_REPLAY")
        } else if mode == "restore-legacy" || mode == "restore-new" {
            try store.restoreArchive(Data(contentsOf: URL(fileURLWithPath: args[3])))
            try LegacyV4Fixture.assertLegacyReplay(store)
            if mode == "restore-new" { try SetUpgradeFixture.assertCurrent(store) }
            try store.verifyIntegrity(); print("RESTORED_ATOMIC_REPLAY")
        } else if mode == "reject-restore" {
            do {
                try store.restoreArchive(Data(contentsOf: URL(fileURLWithPath: args[3])))
            } catch let error as WorkoutError {
                try store.verifyIntegrity(); print("REJECTED_RESTORE=\(error.code)"); return
            } catch {
                try store.verifyIntegrity(); print("REJECTED_RESTORE=invalid-payload"); return
            }
            throw WorkoutError("test-failure", "Invalid archive unexpectedly restored.")
        } else if mode == "crash-before" {
            _ = try store.apply(
                SetUpgradeFixture.save(),
                beforeCommit: {
                    FileHandle.standardOutput.write(Data("SET_BEFORE_COMMIT\n".utf8));
                    kill(getpid(), SIGKILL)
                })
        } else if mode == "crash-after" {
            _ = try store.apply(SetUpgradeFixture.save()); kill(getpid(), SIGKILL)
        } else if mode == "retry-crash" {
            let receipt = try store.apply(SetUpgradeFixture.save())
            try ensure(
                try store.revisions(sessionId: LegacyV4Fixture.prefix + "set-session").count == 1,
                "Crash/retry exactly one set revision")
            try ensure(
                try store.revisions(sessionId: LegacyV4Fixture.prefix + "set-session")[0].exercises[
                    0
                ].sets?[0].id == "set-a", "Crash/retry set identity retained")
            print("SET_REPLAY=\(receipt.replay ? 1 : 0)")
        } else {
            throw WorkoutError("test-failure", "Unknown upgrade test mode.")
        }
    }
}
