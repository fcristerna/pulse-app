import Foundation

private struct DiaryCheckFailure: Error { let message: String }
private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw DiaryCheckFailure(message: message) }
}
private func rejects(_ code: String? = nil, _ operation: () throws -> Void) throws {
    do { try operation() } catch let error as WorkoutError {
        if let code {
            try expect(
                error.code == code, "Expected \(code), received \(error.code): \(error.message)")
        }
        return
    } catch { if code == nil { return }; throw error }
    throw DiaryCheckFailure(message: "An invalid operation was accepted")
}
private func report(_ value: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
}
private func energy(
    _ day: String, _ value: Int, zone: String = "America/Mazatlan", bed: String? = nil,
    wake: String? = nil
) throws -> SleepEnergyEntry {
    try SleepEnergyEntry(
        morningDay: day, timeZone: zone, energy: value, estimatedBedtime: bed,
        estimatedWakeTime: wake)
}
private func crashCommand() throws -> SleepEnergyCommand {
    try .record(actionID: "diary.synthetic.process.record", entry: energy("2035-02-22", 3))
}

@main struct SleepEnergyStorageChecks {
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            throw DiaryCheckFailure(message: "Supply mode and a generated scratch directory")
        }
        let mode = CommandLine.arguments[1], root = URL(fileURLWithPath: CommandLine.arguments[2])
        if mode == "race-worker" {
            let label = CommandLine.arguments[3], value = Int(CommandLine.arguments[4])!
            let identity = CommandLine.arguments[5]
            let actionID = "diary.synthetic.race." + (identity == "same-action" ? "shared" : label)
            let store = try SleepEnergyStore(file: root.appendingPathComponent("diary.sqlite"))
            try Data().write(to: root.appendingPathComponent("ready-" + label))
            while !FileManager.default.fileExists(atPath: root.appendingPathComponent("go").path) {
                Thread.sleep(forTimeInterval: 0.01)
            }
            do {
                let receipt = try store.apply(
                    .record(actionID: actionID, entry: energy("2035-02-22", value)),
                    recordedAt: "2035-02-22T18:00:00Z")
                try report([
                    "outcome": "accepted", "energy": value, "action_id": actionID,
                    "sequence": receipt.sequence,
                ])
            } catch let error as WorkoutError {
                try report([
                    "outcome": "rejected", "energy": value, "action_id": actionID,
                    "code": error.code,
                ])
            }
            return
        }
        if mode == "verify-race" {
            let value = Int(CommandLine.arguments[3])!, actionID = CommandLine.arguments[4]
            let store = try SleepEnergyStore(file: root.appendingPathComponent("diary.sqlite"))
            let history = try store.history(for: "2035-02-22")
            try expect(
                history.count == 1 && history[0].entry.energy == value && history[0].revision == 1,
                "The race did not leave exactly one valid winner")
            let receipts = try SQLiteDatabase(file: root.appendingPathComponent("diary.sqlite"))
                .rows("SELECT COUNT(*) FROM diary_receipts") { $0.integer(0) }.first!
            try expect(receipts == 1, "The race stored an extra receipt")
            let retry = try store.apply(
                .record(actionID: actionID, entry: energy("2035-02-22", value)),
                recordedAt: "2035-02-22T18:01:00Z")
            try expect(
                retry.replay && retry.revision == 1 && retry.sequence == 1,
                "The race winner did not replay")
            try store.verifyIntegrity()
            try report([
                "status": "PASS", "revision_count": 1, "receipt_count": 1, "winner_replay": true,
            ])
            return
        }
        if mode == "worker" {
            guard CommandLine.arguments.count == 4 else {
                throw DiaryCheckFailure(message: "Supply worker boundary")
            }
            let boundary = CommandLine.arguments[3]
            let store = try SleepEnergyStore(file: root.appendingPathComponent("diary.sqlite"))
            func stop() throws {
                try Data(boundary.utf8).write(to: root.appendingPathComponent("boundary"))
                while true { Thread.sleep(forTimeInterval: 0.05) }
            }
            let receipt = try store.apply(
                crashCommand(), recordedAt: EvidenceInstant("2035-02-22T18:00:00Z"),
                beforeCommit: {
                    if boundary == "before-commit" { try stop() }
                })
            if boundary == "after-commit-before-ack" { try stop() }
            try report([
                "acknowledged": true, "revision": receipt.revision, "sequence": receipt.sequence,
            ])
            try stop()
        }
        if mode == "verify-crash" {
            let shouldExist = CommandLine.arguments[3] == "present"
            let store = try SleepEnergyStore(file: root.appendingPathComponent("diary.sqlite"))
            let previous = try store.history(for: "2035-02-22")
            try expect(
                previous.count == (shouldExist ? 1 : 0),
                "Process loss left the wrong committed state")
            let retry = try store.apply(crashCommand(), recordedAt: "2035-02-22T18:01:00Z")
            try expect(
                retry.replay == shouldExist, "Retry did not reconcile the actual committed receipt")
            try expect(
                try store.history(for: "2035-02-22").count == 1, "Retry created duplicate revisions"
            )
            try store.verifyIntegrity()
            try report(["status": "PASS", "replay": retry.replay, "revision_count": 1])
            return
        }
        guard mode == "checks" else { throw DiaryCheckFailure(message: "Unknown check mode") }
        var groups: [String] = []

        let none = try energy("2035-02-22", 3)
        let bedOnly = try energy("2035-02-22", 3, bed: "2035-02-21T22:30:00-07:00")
        let wakeOnly = try energy("2035-02-22", 3, wake: "2035-02-22T06:45:00-07:00")
        try expect(
            none.estimatedWindowSeconds == nil && bedOnly.estimatedWakeTime == nil
                && wakeOnly.estimatedBedtime == nil,
            "Missing endpoint coverage must remain independent")
        let exact = try energy(
            "2035-02-22", 4, bed: "2035-02-21T22:30:00.123456789012345678-07:00",
            wake: "2035-02-22T06:45:00.223456789012345678-07:00")
        try expect(
            exact.estimatedWindowSeconds == "29700.1",
            "Exact estimated interval lost represented fractional seconds")
        try expect(
            exact.estimatedBedtime == "2035-02-21T22:30:00.123456789012345678-07:00",
            "Raw endpoint text changed")
        groups.append("independent-unknown-endpoints-and-exact-estimated-window")

        let spring = try energy(
            "2024-03-10", 3, zone: "America/Los_Angeles", bed: "2024-03-09T22:00:00-08:00",
            wake: "2024-03-10T07:00:00-07:00")
        let fall = try energy(
            "2024-11-03", 3, zone: "America/Los_Angeles", bed: "2024-11-02T22:00:00-07:00",
            wake: "2024-11-03T07:00:00-08:00")
        let fold = try energy(
            "2024-11-03", 3, zone: "America/Los_Angeles", bed: "2024-11-03T01:30:00-07:00",
            wake: "2024-11-03T01:45:00-08:00")
        try expect(
            spring.estimatedWindowSeconds == "28800" && fall.estimatedWindowSeconds == "36000"
                && fold.estimatedWindowSeconds == "4500",
            "DST windows must use physical elapsed instants")
        try rejects("invalid-diary-offset") {
            _ = try energy(
                "2024-03-10", 3, zone: "America/Los_Angeles", wake: "2024-03-10T02:30:00-08:00")
        }
        try rejects("invalid-diary-order") {
            _ = try energy(
                "2024-11-03", 3, zone: "America/Los_Angeles", bed: "2024-11-03T01:30:00-08:00",
                wake: "2024-11-03T01:45:00-07:00")
        }
        // A fraction immediately before the DST jump must not round into the new offset.
        _ = try energy(
            "2024-03-10", 3, zone: "America/Los_Angeles",
            wake: "2024-03-10T01:59:59.999999999999999999-08:00")
        groups.append("dst-gap-fold-and-subsecond-boundary")

        try rejects { _ = try energy("2035-02-30", 3) }
        try rejects("invalid-diary-zone") { _ = try energy("2035-02-22", 3, zone: "-07:00") }
        try rejects("invalid-diary-energy") { _ = try energy("2035-02-22", 0) }
        try rejects("invalid-diary-energy") { _ = try energy("2035-02-22", 6) }
        try rejects("invalid-diary-wake") {
            _ = try energy("2035-02-22", 3, wake: "2035-02-21T07:00:00-07:00")
        }
        try rejects("invalid-diary-bedtime") {
            _ = try energy("2035-02-22", 3, bed: "2035-02-20T22:30:00-07:00")
        }
        try rejects { _ = try energy("2035-02-22", 3, bed: "2035-02-21T22:00:00") }
        try rejects("invalid-diary-offset") {
            _ = try energy("2035-02-22", 3, wake: "2035-02-22T07:00:00Z")
        }
        try rejects("invalid-diary-day") { _ = try energy("2011-12-30", 3, zone: "Pacific/Apia") }
        try rejects {
            _ = try JSONDecoder().decode(
                SleepEnergyEntry.self,
                from: Data(
                    #"{"morningDay":"2035-02-22","timeZone":"America/Mazatlan","energy":2.5}"#.utf8)
            )
        }
        try rejects {
            _ = try JSONDecoder().decode(
                SleepEnergyEntry.self,
                from: Data(
                    #"{"morningDay":"2035-02-22","timeZone":"America/Mazatlan","energy":3,"observedSleep":8}"#
                        .utf8))
        }
        groups.append("invalid-dates-ratings-offsets-and-shapes-rejected")

        let file = root.appendingPathComponent("ledger.sqlite")
        let store = try SleepEnergyStore(file: file)
        let first = try SleepEnergyCommand.record(
            actionID: "diary.synthetic.first", entry: energy("2035-02-19", 2))
        let firstTime = "2035-02-22T18:00:00.000000000000000001Z"
        let secondTime = "2035-02-22T18:00:00.000000000000000002Z"
        let initial = try store.apply(first, recordedAt: firstTime)
        let correction = try SleepEnergyCommand.correct(
            actionID: "diary.synthetic.correct", morningDay: "2035-02-19", expectedRevision: 1,
            entry: energy("2035-02-19", 4, bed: "2035-02-18T23:00:00-07:00"))
        let corrected = try store.apply(correction, recordedAt: secondTime)
        try expect(
            initial.sequence == 1 && corrected.sequence == 2 && corrected.revision == 2,
            "Durable revision order is wrong")
        try expect(
            try store.record(for: "2035-02-19", asOf: firstTime)?.entry.energy == 2,
            "A later correction leaked into an earlier exact cutoff")
        try expect(
            try store.record(for: "2035-02-19", asOf: "2035-02-22T17:59:59Z") == nil,
            "A past-day backfill appeared before availability")
        let other = try SleepEnergyCommand.record(
            actionID: "diary.synthetic.other", entry: energy("2035-02-20", 3))
        _ = try store.apply(other, recordedAt: secondTime)
        try expect(
            try store.record(for: "2035-02-20", asOf: secondTime, asOfSequence: corrected.sequence)
                == nil, "Tied availability ignored the sequence ceiling")
        let earlierWeek = try store.week(starting: "2035-02-19", asOf: firstTime)
        let week = try store.week(starting: "2035-02-19")
        try expect(
            earlierWeek.rows.count == 7 && earlierWeek.rows.compactMap(\.record).count == 1
                && earlierWeek.asOfSequence == 1,
            "Earlier week projection includes future data")
        try expect(
            week.rows.count == 7 && week.rows.compactMap(\.record).count == 2
                && week.rows[3].record == nil,
            "Weekly gaps were filled or hidden")
        groups.append("availability-exact-text-sequence-ties-and-honest-week-gaps")

        let replay = try store.apply(first, recordedAt: "2035-02-01T00:00:00Z")
        try expect(
            replay.replay && replay.sequence == initial.sequence
                && replay.recordedAt.original == firstTime,
            "Exact retry must retain its original availability before new validation")
        let orderChanged = Data(
            #"{"entry":{"energy":2,"timeZone":"America/Mazatlan","morningDay":"2035-02-19"},"morningDay":"2035-02-19","kind":"record","actionID":"diary.synthetic.first"}"#
                .utf8)
        let decoded = try JSONDecoder().decode(SleepEnergyCommand.self, from: orderChanged)
        try expect(
            try store.apply(decoded, recordedAt: secondTime).replay,
            "JSON object-key ordering changed receipt identity")
        try rejects("diary-action-conflict") {
            _ = try store.apply(
                .record(actionID: first.actionID, entry: energy("2035-02-19", 5)),
                recordedAt: secondTime)
        }
        try rejects("stale-diary-revision") {
            _ = try store.apply(
                .correct(
                    actionID: "diary.synthetic.stale", morningDay: "2035-02-19",
                    expectedRevision: 1, entry: energy("2035-02-19", 5)), recordedAt: secondTime)
        }
        try rejects("diary-day-exists") {
            _ = try store.apply(
                .record(actionID: "diary.synthetic.duplicate-day", entry: energy("2035-02-19", 3)),
                recordedAt: secondTime)
        }
        try rejects("diary-identity-conflict") {
            _ = try store.apply(
                .correct(
                    actionID: "diary.synthetic.zone-change", morningDay: "2035-02-19",
                    expectedRevision: 2, entry: energy("2035-02-19", 3, zone: "UTC")),
                recordedAt: secondTime)
        }
        try rejects("invalid-diary-command") {
            _ = try SleepEnergyCommand.correct(
                actionID: "diary.synthetic.day-change", morningDay: "2035-02-19",
                expectedRevision: 2, entry: energy("2035-02-20", 3))
        }
        groups.append("stable-receipts-and-optimistic-immutable-day-zone-corrections")

        try rejects("diary-backdated-availability") {
            _ = try store.apply(
                .record(actionID: "diary.synthetic.backdate", entry: energy("2035-02-21", 3)),
                recordedAt: firstTime)
        }
        try rejects("diary-before-morning") {
            _ = try store.apply(
                .record(actionID: "diary.synthetic.before-day", entry: energy("2035-02-23", 3)),
                recordedAt: "2035-02-23T06:59:59Z")
        }
        try rejects("diary-future-endpoint") {
            _ = try store.apply(
                .record(
                    actionID: "diary.synthetic.future-wake",
                    entry: energy("2035-02-23", 3, wake: "2035-02-23T12:00:00-07:00")),
                recordedAt: "2035-02-23T18:00:00Z")
        }
        try rejects("invalid-diary-cutoff") {
            _ = try store.week(starting: "2035-02-19", asOfSequence: 100)
        }
        let pending = try SleepEnergyCommand.record(
            actionID: "diary.synthetic.rollback", entry: energy("2035-02-21", 3))
        try rejects("injected-diary-failure") {
            _ = try store.apply(
                pending, recordedAt: EvidenceInstant("2035-02-22T18:01:00Z"),
                beforeCommit: {
                    throw WorkoutError("injected-diary-failure", "Synthetic commit boundary")
                })
        }
        let reopened = try SleepEnergyStore(file: file)
        try expect(
            try reopened.record(for: "2035-02-21") == nil,
            "Failed transaction stored a partial morning")
        let retried = try reopened.apply(pending, recordedAt: "2035-02-22T18:01:00Z")
        try expect(
            !retried.replay && retried.sequence == 4,
            "Failed transaction reserved a receipt or sequence")
        try expect(
            try reopened.history(for: "2035-02-19").count == 2, "Corrections rewrote prior history")
        _ = try reopened.apply(
            .record(actionID: "diary.synthetic.wake-only", entry: wakeOnly),
            recordedAt: "2035-02-22T18:02:00Z")
        let wakeReopen = try SleepEnergyStore(file: file).record(for: "2035-02-22")
        try expect(
            wakeReopen?.entry.estimatedBedtime == nil
                && wakeReopen?.entry.estimatedWakeTime == "2035-02-22T06:45:00-07:00"
                && wakeReopen?.entry.estimatedWindowSeconds == nil,
            "SQLite persistence invented a missing bedtime or interval")
        try reopened.verifyIntegrity()
        groups.append("future-and-backdated-availability-and-failed-commit-recovery")

        let workoutFile = root.appendingPathComponent("workout.sqlite")
        try WorkoutStore(file: workoutFile).verifyIntegrity()
        try rejects("unsupported-diary-schema") { _ = try SleepEnergyStore(file: workoutFile) }
        try rejects("unsupported-schema") { _ = try WorkoutStore(file: file) }
        let foreignFile = root.appendingPathComponent("foreign.sqlite")
        try SQLiteDatabase(file: foreignFile).execute("CREATE TABLE unique_record(value TEXT)")
        try rejects("unsupported-diary-schema") { _ = try SleepEnergyStore(file: foreignFile) }
        let futureFile = root.appendingPathComponent("future.sqlite")
        _ = try SleepEnergyStore(file: futureFile)
        let future = try SQLiteDatabase(file: futureFile)
        try future.execute("PRAGMA user_version = 2")
        try rejects("unsupported-diary-schema") { _ = try SleepEnergyStore(file: futureFile) }
        try expect(
            try future.rows("PRAGMA user_version") { $0.integer(0) }.first == 2,
            "A future diary schema was downgraded")
        groups.append("separate-schema-and-foreign-store-refusal")
        try report([
            "status": "PASS", "groups": groups, "diary_schema": 1, "week_rows": 7,
            "limitations": [
                "synthetic scratch records only", "no power-loss or privacy certification",
                "no real collection or export",
            ],
        ])
    }
}
