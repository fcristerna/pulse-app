import CryptoKit
import Foundation
import Darwin

private let profile = "pulse-synthetic-test.availability"
private let clock = "2035-02-18T12:00:00Z"
private func assertion(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw WorkoutError("test-failure", message) }
}
private func rejection(_ code: String? = nil, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError {
        if let code { try assertion(error.code == code, "Expected \(code), got \(error.code)") };
        return
    } catch { if code == nil { return }; throw error }
    throw WorkoutError("test-failure", "Expected a rejected availability request.")
}
private func window(_ id: String = "window-a", day: String = "2035-02-22") throws
    -> ManualAvailabilityWindow
{
    try .init(
        id: id, start: day + "T09:00:00-07:00", end: day + "T11:00:00-07:00",
        kinds: [.strength, .walk])
}
private func report(_ day: String = "2035-02-22", windows: [ManualAvailabilityWindow]? = nil) throws
    -> ManualAvailabilityDay
{
    try .init(day: day, timeZone: "America/Mazatlan", windows: windows ?? [window(day: day)])
}
private func command(_ action: String = "confirm-a", entry: ManualAvailabilityDay? = nil) throws
    -> ManualAvailabilityCommand
{
    try .confirm(actionID: "pulse-synthetic-test." + action, report: entry ?? report())
}
private func newStore() throws -> ManualAvailabilityStore {
    try .init(inMemory: (), profileID: profile, syntheticMaintenance: true)
}
private func week(_ at: String = "2035-02-22T12:00:00-07:00") throws -> RollingTrainingWeek {
    try .init(anchor: EvidenceInstant(at), timeZone: "America/Mazatlan")
}

@main struct ManualAvailabilityChecks {
    static func main() throws {
        if CommandLine.arguments.count > 1 { try process(CommandLine.arguments); return }
        var groups = 0
        func group(_ name: String, _ body: () throws -> Void) throws {
            try body(); groups += 1; print("PASS \(name)")
        }
        try group("unknown confirmed-empty removal and explicit optimistic reconfirm") {
            let store = try newStore()
            try assertion(
                try !store.day("2035-02-22", timeZone: "America/Mazatlan").isConfirmed,
                "Unknown initially")
            _ = try store.apply(command(entry: report(windows: [])), recordedAt: clock)
            let empty = try store.day("2035-02-22", timeZone: "America/Mazatlan")
            try assertion(
                empty.isConfirmed && empty.isExplicitlyEmpty,
                "Explicit no-time is known, not missing")
            _ = try store.apply(
                .remove(
                    actionID: "pulse-synthetic-test.remove", day: "2035-02-22", expectedRevision: 1),
                recordedAt: clock)
            let removed = try store.day("2035-02-22", timeZone: "America/Mazatlan")
            try assertion(
                !removed.isConfirmed && !removed.isExplicitlyEmpty
                    && removed.latestRevision?.revision == 2,
                "Removal returns unknown and retains audit")
            try rejection("stale-availability-revision") {
                _ = try store.apply(command("blind-reconfirm"), recordedAt: clock)
            }
            _ = try store.apply(
                .confirm(
                    actionID: "pulse-synthetic-test.reconfirm", report: report(),
                    expectedRevision: 2), recordedAt: clock)
            try assertion(
                try store.history(for: "2035-02-22").count == 3, "Complete reconfirm chain")
            try store.verifyIntegrity()
        }
        try group("correction to empty is explicit no-time, removing last report is unknown") {
            let store = try newStore(); _ = try store.apply(command(), recordedAt: clock)
            _ = try store.apply(
                .correct(
                    actionID: "pulse-synthetic-test.no-time", report: report(windows: []),
                    expectedRevision: 1), recordedAt: clock)
            try assertion(
                try store.day("2035-02-22", timeZone: "America/Mazatlan").isExplicitlyEmpty,
                "No-time action is explicit")
            _ = try store.apply(
                .remove(
                    actionID: "pulse-synthetic-test.unknown", day: "2035-02-22", expectedRevision: 2
                ), recordedAt: clock)
            try assertion(
                try store.week(week()).confirmations.isEmpty
                    && store.week(week()).days[3].report == nil,
                "Removal never fabricates an empty confirmation")
        }
        try group(
            "canonical replay retains original raw offsets order and receipt before stale/time checks"
        ) {
            let store = try newStore()
            let a = try window("a"),
                b = try ManualAvailabilityWindow(
                    id: "b", start: "2035-02-22T12:00:00-07:00", end: "2035-02-22T13:00:00-07:00",
                    kinds: [.walk, .strength])
            let first = try command(entry: report(windows: [b, a]))
            let receipt = try store.apply(first, recordedAt: clock)
            _ = try store.apply(
                .remove(
                    actionID: "pulse-synthetic-test.delete", day: "2035-02-22", expectedRevision: 1),
                recordedAt: clock)
            let a2 = try ManualAvailabilityWindow(
                id: "a", start: "2035-02-22T16:00:00.000Z", end: "2035-02-22T18:00:00Z",
                kinds: [.walk, .strength])
            let equivalent = try command(entry: report(windows: [a2, b]))
            let replay = try store.apply(equivalent, recordedAt: "2030-01-01T00:00:00Z")
            try assertion(
                replay.replay && replay.sequence == receipt.sequence
                    && replay.recordedAt.original == clock, "Original receipt survives removal")
            let saved = try store.history(for: "2035-02-22")[0].report
            try assertion(
                saved.windows.map(\.id) == ["b", "a"] && saved.windows[1].start.hasSuffix("-07:00"),
                "First raw report retained")
            try rejection("availability-action-conflict") {
                _ = try store.apply(command(entry: report(windows: [])), recordedAt: clock)
            }
        }
        try group("stale phase zone and backdated nonreplay operations fail atomically") {
            let store = try newStore(); _ = try store.apply(command(), recordedAt: clock)
            try rejection("stale-availability-revision") {
                _ = try store.apply(
                    .correct(
                        actionID: "pulse-synthetic-test.stale", report: report(),
                        expectedRevision: 2), recordedAt: clock)
            }
            let foreign = try ManualAvailabilityDay(day: "2035-02-22", timeZone: "UTC", windows: [])
            try rejection("availability-zone-conflict") {
                _ = try store.apply(
                    .correct(
                        actionID: "pulse-synthetic-test.zone", report: foreign, expectedRevision: 1),
                    recordedAt: clock)
            }
            try rejection("availability-backdated-clock") {
                _ = try store.apply(
                    .correct(
                        actionID: "pulse-synthetic-test.backdate", report: report(),
                        expectedRevision: 1), recordedAt: "2035-02-18T11:59:59.999999999999999999Z")
            }
            try assertion(try store.history(for: "2035-02-22").count == 1, "No partial writes")
        }
        try group("exact availability time and stable sequence cutoffs hide future corrections") {
            let store = try newStore()
            _ = try store.apply(command(), recordedAt: "2035-02-18T12:00:00.000000000000000001Z")
            _ = try store.apply(
                .correct(
                    actionID: "pulse-synthetic-test.later", report: report(windows: []),
                    expectedRevision: 1), recordedAt: "2035-02-18T12:00:00.000000000000000002Z")
            let old = try store.day(
                "2035-02-22", timeZone: "America/Mazatlan",
                asOf: "2035-02-18T12:00:00.000000000000000001Z")
            try assertion(
                old.report?.windows.count == 1 && old.latestRevision?.revision == 1,
                "Attosecond cutoff")
            try assertion(
                try store.week(week(), asOfSequence: 1).confirmations.count == 1, "Sequence ceiling"
            )
            try rejection { _ = try store.week(week(), asOfSequence: 3) }
        }
        try group("exact midnight cross-week attribution and overnight rejection") {
            let store = try newStore()
            let sunday = try ManualAvailabilityWindow(
                id: "night", start: "2035-02-25T23:00:00-07:00", end: "2035-02-26T00:00:00-07:00",
                kinds: [.walk])
            _ = try store.apply(
                command("sunday", entry: report("2035-02-25", windows: [sunday])), recordedAt: clock
            )
            let monday = try ManualAvailabilityWindow(
                id: "night", start: "2035-02-26T00:00:00-07:00", end: "2035-02-26T01:00:00-07:00",
                kinds: [.walk])
            _ = try store.apply(
                command("monday", entry: report("2035-02-26", windows: [monday])), recordedAt: clock
            )
            let first = try store.week(week()),
                next = try store.week(week("2035-02-26T12:00:00-07:00"))
            try assertion(
                first.confirmations.count == 1 && next.confirmations.count == 1
                    && first.confirmations[0].id != next.confirmations[0].id,
                "Distinct explicit dates, no recurrence or alias")
            try assertion(
                first.confirmations[0].end == first.week.interval.end,
                "Midnight not changed to23:59")
            let overnight = try ManualAvailabilityWindow(
                id: "overnight", start: sunday.start, end: monday.end, kinds: [.walk])
            try rejection("availability-crosses-date") {
                _ = try report("2035-02-25", windows: [overnight])
            }
            let context = try RollingPlanningContext.build(
                week: first.week, asOf: EvidenceInstant(clock), confirmed: first.confirmations)
            try rejection {
                _ = try context.makePlannerInput(requests: [
                    .init(id: "walk", kind: .walk, minutes: 30, requiredStart: nil)
                ])
            }
        }
        try group(
            "DST local ambiguity fails, explicit fold branch remains exact and bridge refuses loss"
        ) {
            try rejection {
                _ = try ManualAvailabilityWindow.local(
                    id: "gap", start: "2024-03-10T02:30", end: "2024-03-10T03:30",
                    timeZone: "America/Los_Angeles", kinds: [.walk])
            }
            try rejection {
                _ = try ManualAvailabilityWindow.local(
                    id: "fold", start: "2024-11-03T01:15", end: "2024-11-03T02:30",
                    timeZone: "America/Los_Angeles", kinds: [.walk])
            }
            let fold = try ManualAvailabilityWindow(
                id: "explicit", start: "2024-11-03T01:15:00-07:00",
                end: "2024-11-03T01:45:00-08:00", kinds: [.walk])
            let entry = try ManualAvailabilityDay(
                day: "2024-11-03", timeZone: "America/Los_Angeles", windows: [fold])
            let store = try newStore();
            _ = try store.apply(command(entry: entry), recordedAt: "2024-11-01T00:00:00Z")
            let w = try RollingTrainingWeek(
                anchor: EvidenceInstant("2024-11-03T00:00:00-07:00"), timeZone: entry.timeZone)
            let projected = try store.week(w)
            try assertion(
                projected.confirmations[0].start == EvidenceInstant(fold.start)
                    && projected.confirmations[0].end == EvidenceInstant(fold.end),
                "Both physical branches retained")
            let context = try RollingPlanningContext.build(
                week: w, asOf: EvidenceInstant("2024-11-01T00:00:00Z"),
                confirmed: projected.confirmations)
            try rejection {
                _ = try context.makePlannerInput(requests: [
                    .init(id: "walk", kind: .walk, minutes: 30, requiredStart: nil)
                ])
            }
        }
        try group("weekly bound and source-zone conflicts reject instead of truncating") {
            let store = try newStore()
            let many = try (0..<18).map { try window("window-\($0)") }
            _ = try store.apply(command(entry: report(windows: many)), recordedAt: clock)
            try rejection("availability-week-limit") {
                _ = try store.apply(
                    command("nineteenth", entry: report("2035-02-23")), recordedAt: clock)
            }
            let foreign = try ManualAvailabilityDay(day: "2035-02-23", timeZone: "UTC", windows: [])
            try rejection("availability-week-zone-conflict") {
                _ = try store.apply(command("mixed-zone", entry: foreign), recordedAt: clock)
            }
            try assertion(
                try store.week(week()).confirmations.count == 18
                    && store.history(for: "2035-02-23").isEmpty, "No partial new day or truncation")
        }
        try group("byte-distinct window identities and cross-date source namespacing") {
            let store = try newStore()
            let a = try window("caf\u{e9}"), b = try window("cafe\u{301}")
            _ = try store.apply(command(entry: report(windows: [a, b])), recordedAt: clock)
            let sources = try store.week(week()).confirmations
            try assertion(
                sources.count == 2 && sources[0].id != sources[1].id,
                "No Swift Unicode identity merge")
            try assertion(
                store.sourceID(day: "2035-02-22", timeZone: "America/Mazatlan", windowID: "same")
                    != store.sourceID(
                        day: "2035-02-23", timeZone: "America/Mazatlan", windowID: "same"),
                "Parent date included in source identity")
        }
        try group("strict shapes include null report and unsupported recurrence rejection") {
            for json in [
                #"{"actionID":"x","kind":"confirm","report":null}"#,
                #"{"actionID":"x","kind":"remove","day":"2035-02-22","expectedRevision":true}"#,
                #"{"actionID":"x","kind":"confirm","report":{"day":"2035-02-22","timeZone":"UTC","windows":[],"repeat":"weekly"}}"#,
            ] {
                try rejection {
                    _ = try JSONDecoder().decode(
                        ManualAvailabilityCommand.self, from: Data(json.utf8))
                }
            }
            try rejection {
                _ = try ManualAvailabilityDay(day: "2035-02-30", timeZone: "UTC", windows: [])
            }
        }
        try group(
            "archive preserves raw reports receipts unknown and confirmed-empty after reopen recovery"
        ) {
            let source = try newStore(); _ = try source.apply(command(), recordedAt: clock)
            _ = try source.apply(
                .remove(
                    actionID: "pulse-synthetic-test.remove", day: "2035-02-22", expectedRevision: 1),
                recordedAt: clock)
            _ = try source.apply(
                command("empty", entry: report("2035-02-23", windows: [])), recordedAt: clock)
            let archive = try source.exportArchive(), restored = try newStore()
            try restored.restoreArchive(archive)
            try assertion(
                try restored.exportArchive() == archive,
                "Exact raw command/report bytes plus sequence metadata")
            try assertion(
                try !restored.day("2035-02-22", timeZone: "America/Mazatlan").isConfirmed
                    && restored.day("2035-02-23", timeZone: "America/Mazatlan").isExplicitlyEmpty,
                "Unknown versus no-time survives recovery")
            try assertion(
                try restored.apply(command(), recordedAt: "2030-01-01T00:00:00Z").replay,
                "Original old operation retries after restore")
            try restored.verifyIntegrity()
        }
        try group("checksummed late archive failure rolls back all restored operations") {
            let source = try newStore(); _ = try source.apply(command(), recordedAt: clock)
            _ = try source.apply(
                command("empty", entry: report("2035-02-23", windows: [])), recordedAt: clock)
            let archive = try source.exportArchive()
            var envelope = try JSONSerialization.jsonObject(with: archive) as! [String: Any]
            var body =
                try JSONSerialization.jsonObject(
                    with: Data(base64Encoded: envelope["payload"] as! String)!) as! [String: Any]
            var records = body["records"] as! [[String: Any]]; records[1]["sequence"] = 3;
            body["records"] = records
            let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            envelope["payload"] = payload.base64EncodedString();
            envelope["sha256"] = availabilityDigest(payload).base64EncodedString()
            let corrupt = try JSONSerialization.data(withJSONObject: envelope),
                target = try newStore()
            try rejection { try target.restoreArchive(corrupt) }
            try assertion(
                try target.history(for: "2035-02-22").isEmpty
                    && target.week(week()).asOfSequence == 0,
                "Even first inserted operation rolled back")
            try target.restoreArchive(archive)
            try assertion(
                try target.exportArchive() == archive, "Clean retry works after failed restore")
        }
        try group(
            "maintenance requires explicit sample scope and nonempty/profile/version boundaries"
        ) {
            let source = try newStore(); _ = try source.apply(command(), recordedAt: clock);
            let bytes = try source.exportArchive()
            try rejection("availability-restore-not-empty") { try source.restoreArchive(bytes) }
            let ordinary = try ManualAvailabilityStore(inMemory: (), profileID: profile)
            try rejection("availability-maintenance-not-authorized") {
                _ = try ordinary.exportArchive()
            }
            let foreign = try ManualAvailabilityStore(
                inMemory: (), profileID: "pulse-synthetic-test.other", syntheticMaintenance: true)
            try rejection("availability-profile-conflict") { try foreign.restoreArchive(bytes) }
            var future = try JSONSerialization.jsonObject(with: bytes) as! [String: Any];
            future["archiveVersion"] = 2
            try rejection("unsupported-availability-archive") {
                try newStore().restoreArchive(JSONSerialization.data(withJSONObject: future))
            }
        }
        try group("dedicated schema profile future headers and failed transaction isolation") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true);
            defer { try? FileManager.default.removeItem(at: directory) }
            for identity in [0, 0x50554c53, ManualAvailabilityStore.applicationID] {
                let file = directory.appendingPathComponent("\(identity).sqlite")
                do {
                    let db = try SQLiteDatabase(file: file);
                    try db.execute(
                        "CREATE TABLE sentinel(x); PRAGMA application_id=\(identity); PRAGMA user_version=99;"
                    )
                }
                let bytes = try Data(contentsOf: file)
                try rejection("unsupported-availability-schema") {
                    _ = try ManualAvailabilityStore(file: file, profileID: profile)
                }
                try assertion(try Data(contentsOf: file) == bytes, "Foreign/future DB unchanged")
            }
            let ownFile = directory.appendingPathComponent("own.sqlite")
            let store = try ManualAvailabilityStore(file: ownFile, profileID: profile)
            try rejection("availability-profile-conflict") {
                _ = try ManualAvailabilityStore(
                    file: ownFile, profileID: "pulse-synthetic-test.other")
            }
            try rejection {
                _ = try store.apply(
                    command(), recordedAt: EvidenceInstant(clock),
                    beforeCommit: {
                        throw WorkoutError("synthetic-abort", "Generated transaction failure")
                    })
            }
            try assertion(
                try store.history(for: "2035-02-22").isEmpty
                    && !store.apply(command(), recordedAt: clock).replay,
                "No orphaned date, sequence or receipt")
            try store.verifyIntegrity()
        }
        try group("coexists with actual schema5 archive4 and never mutates accepted workout links")
        {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true);
            defer { try? FileManager.default.removeItem(at: directory) }
            let workoutFile = directory.appendingPathComponent("workouts.sqlite")
            let workouts = try WorkoutStore(
                file: workoutFile, syntheticMaintenance: .integrationTests)
            let session = try TrainingPlanSession(
                id: "pulse-synthetic-test.accepted", activity: .strength,
                start: "2035-02-22T16:00:00Z", end: "2035-02-22T17:00:00Z", strengthFocus: "push")
            _ = try workouts.applyPlanCommand(
                .accept(actionID: "pulse-synthetic-test.accept", session: session))
            let actual = try WorkoutCommand.saveManual(
                commandId: "pulse-synthetic-test.actual", sessionId: session.workoutID,
                activity: .strength,
                startedAt: session.start,
                exercises: [
                    .init(
                        name: "Goblet Squat", loadKg: nil, reps: nil, exerciseID: "exercise",
                        sets: [.init(id: "set", reps: 8)])
                ])
            _ = try workouts.applyPlanCommand(
                .saveAndLink(
                    actionID: actual.commandId, itemID: session.id, expectedVersion: 1,
                    workout: actual))
            let archiveBefore = try workouts.exportArchive(),
                bytesBefore = try Data(contentsOf: workoutFile)
            let store = try ManualAvailabilityStore(
                file: directory.appendingPathComponent("availability.sqlite"), profileID: profile,
                syntheticMaintenance: true)
            _ = try store.apply(command(), recordedAt: clock)
            _ = try store.apply(
                .remove(
                    actionID: "pulse-synthetic-test.remove", day: "2035-02-22", expectedRevision: 1),
                recordedAt: clock)
            let restored = try newStore(); try restored.restoreArchive(store.exportArchive())
            try assertion(
                try workouts.exportArchive() == archiveBefore
                    && Data(contentsOf: workoutFile) == bytesBefore,
                "Availability lifecycle cannot change workout/accepted authority")
            let plans = try workouts.trainingPlan(in: week().interval)
            try assertion(
                plans.items.count == 1 && plans.items[0].isCompleted
                    && plans.items[0].workoutID == session.workoutID,
                "Accepted completion unchanged")
            try rejection("unsupported-availability-schema") {
                _ = try ManualAvailabilityStore(file: workoutFile, profileID: profile)
            }
            try assertion(
                try Data(contentsOf: workoutFile) == bytesBefore, "Wrong-store attempt unchanged")
        }
        print("NATIVE_GROUPS=\(groups)")
    }
    private static func process(_ args: [String]) throws {
        guard args.count >= 3 else {
            throw WorkoutError("test-failure", "Missing generated process-test path.")
        }
        let mode = args[1],
            store = try ManualAvailabilityStore(
                file: URL(fileURLWithPath: args[2]), profileID: profile, syntheticMaintenance: true)
        if mode == "crash-before" {
            _ = try store.apply(
                command(), recordedAt: EvidenceInstant(clock),
                beforeCommit: {
                    FileHandle.standardOutput.write(Data("BEFORE_COMMIT\n".utf8));
                    kill(getpid(), SIGKILL)
                })
        } else if mode == "crash-after" || mode == "crash-after-ack" {
            _ = try store.apply(command(), recordedAt: clock)
            if mode == "crash-after-ack" {
                FileHandle.standardOutput.write(Data("ACK_COMMITTED\n".utf8))
            }
            kill(getpid(), SIGKILL)
        } else if mode == "retry" {
            let receipt = try store.apply(command(), recordedAt: clock)
            try assertion(try store.history(for: "2035-02-22").count == 1, "One durable operation")
            try store.verifyIntegrity(); print("REPLAY=\(receipt.replay ? 1 : 0) VERSION=1")
        } else if mode == "race-seed" {
            _ = try store.apply(command(entry: report(windows: [])), recordedAt: clock)
        } else if mode == "race" {
            let id = args[3]
            do {
                _ = try store.apply(
                    .correct(
                        actionID: "pulse-synthetic-test." + id,
                        report: report(windows: [window(id)]), expectedRevision: 1),
                    recordedAt: clock)
                print("WINNER")
            } catch let error as WorkoutError where error.code == "stale-availability-revision" {
                print("STALE_REJECTED")
            }
        } else if mode == "race-probe" {
            try assertion(
                try store.history(for: "2035-02-22").count == 2
                    && store.day("2035-02-22", timeZone: "America/Mazatlan").latestRevision?
                        .revision == 2,
                "One correction winner")
            try store.verifyIntegrity(); print("ONE_DURABLE_CORRECTION")
        } else {
            throw WorkoutError("test-failure", "Unknown process-test mode.")
        }
    }
}
