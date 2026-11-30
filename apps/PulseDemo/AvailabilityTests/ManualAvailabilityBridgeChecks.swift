import Foundation
import Darwin

private let bridgeProfile = "pulse-synthetic-test.bridge"
private let bridgeClock = "2035-02-18T12:00:00Z"
private func verifyBridge(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw WorkoutError("test-failure", message) }
}
private func bridgeWeek() throws -> RollingTrainingWeek {
    try .init(anchor: EvidenceInstant("2035-02-22T12:00:00-07:00"), timeZone: "America/Mazatlan")
}
private func bridgeReport(empty: Bool = false) throws -> ManualAvailabilityDay {
    try .init(
        day: "2035-02-22", timeZone: "America/Mazatlan",
        windows: empty
            ? []
            : [
                .init(
                    id: "raw-window", start: "2035-02-22T09:00:00-07:00",
                    end: "2035-02-22T11:00:00-07:00", kinds: [.strength, .walk])
            ])
}

private actor BridgeFaultPort: ManualAvailabilityBridgePort {
    enum Fault: Sendable {
        case none, beforeWrite, lostAcknowledgement, definiteRejection, refreshFailure,
            refreshBehind
    }
    let base: ManualAvailabilityRepository
    var next: Fault = .none
    var failLoad = false
    var behindLoad = false
    var actions: [String] = []
    init(file: URL) { base = ManualAvailabilityRepository(file: file, profileID: bridgeProfile) }
    func set(_ fault: Fault) { next = fault }
    func actionIDs() -> [String] { actions }
    func load(_ week: RollingTrainingWeek) async throws -> ManualAvailabilityWeek {
        if failLoad {
            failLoad = false;
            throw WorkoutError("storage-error", "Generated post-commit read failure")
        }
        if behindLoad { behindLoad = false; return ManualAvailabilityRead.unknown(week) }
        return try await base.load(week)
    }
    func apply(_ command: ManualAvailabilityCommand, recordedAt: String) async throws
        -> ManualAvailabilityReceipt
    {
        actions.append(command.actionID)
        let fault = next; next = .none
        if fault == .beforeWrite {
            throw WorkoutError("storage-busy", "Generated uncertain write result")
        }
        if fault == .definiteRejection {
            throw WorkoutError("availability-week-limit", "Generated definite rejected decision")
        }
        let receipt = try await base.apply(command, recordedAt: recordedAt)
        if fault == .lostAcknowledgement {
            throw WorkoutError("storage-error", "Generated committed-but-lost acknowledgement")
        }
        if fault == .refreshFailure { failLoad = true }
        if fault == .refreshBehind { behindLoad = true }
        return receipt
    }
}

/// A synchronous Sendable injected clock; only the test controls this locked sequence.
private final class BridgeRetryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func now() throws -> String {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        if calls == 2 {
            throw WorkoutError("clock-unavailable", "Generated clock failure before retry dispatch")
        }
        return calls == 1 ? bridgeClock : "2035-02-18T12:00:01Z"
    }
}

private actor BridgeDelayedReadPort: ManualAvailabilityBridgePort {
    private var first = true
    private var blocked: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func waitForFirst() async {
        if blocked != nil { return }; await withCheckedContinuation { started = $0 }
    }
    func releaseFirst() { blocked?.resume(); blocked = nil }
    func load(_ week: RollingTrainingWeek) async throws -> ManualAvailabilityWeek {
        if first {
            first = false
            await withCheckedContinuation { continuation in
                blocked = continuation; started?.resume(); started = nil
            }
        }
        return ManualAvailabilityRead.unknown(week)
    }
    func apply(_ command: ManualAvailabilityCommand, recordedAt: String) throws
        -> ManualAvailabilityReceipt
    {
        throw WorkoutError("test-failure", "A browse-only fake must never receive a write.")
    }
}

@main struct ManualAvailabilityBridgeChecks {
    @MainActor static func main() async throws {
        if CommandLine.arguments.count > 1 { try process(CommandLine.arguments); return }
        // The frozen reader excludes the macOS /var <-> /private/var alias pair.
        // Generated DBs stay in an auto-cleaned, uniquely named child of this authorized test folder.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent(".generated-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func file(_ name: String) -> URL {
            root.appendingPathComponent(name).appendingPathComponent("availability.sqlite")
        }
        func model(_ url: URL) -> ManualAvailabilityModel {
            ManualAvailabilityModel(file: url, profileID: bridgeProfile, clock: { bridgeClock })
        }
        let week = try bridgeWeek()
        var groups = 0
        func passed(_ name: String) {
            groups += 1; FileHandle.standardOutput.write(Data("PASS \(name)\n".utf8))
        }

        do {
            let path = file("never-created/nested"), m = model(path)
            let draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let noLoadReceipt = await m.save(draft)
            try verifyBridge(
                noLoadReceipt == nil
                    && !FileManager.default.fileExists(
                        atPath: path.deletingLastPathComponent().path),
                "Saving without a loaded source cannot initialize storage")
            await m.load(week); await m.load(week)
            try verifyBridge(
                m.week?.days.count == 7 && m.week?.days.allSatisfy({ !$0.isConfirmed }) == true
                    && m.loadError == nil, "Absent source is seven unknown dates")
            try verifyBridge(
                !FileManager.default.fileExists(
                    atPath: root.appendingPathComponent("never-created").path),
                "Browsing created no directory or SQLite file")
            passed("missing week browse and unready actions create no file or directory")
        }
        do {
            let port = BridgeDelayedReadPort()
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.read-race.",
                clock: { bridgeClock })
            let old = Task { @MainActor in await m.load(week) }
            await port.waitForFirst()
            let next = try RollingTrainingWeek(
                anchor: EvidenceInstant("2035-02-26T12:00:00-07:00"), timeZone: week.timeZone)
            await m.load(next)
            await port.releaseFirst(); await old.value
            try verifyBridge(
                m.week?.week.firstDay == next.firstDay && !m.isLoading,
                "An older slow browse cannot replace the latest selected week")
            passed("overlapping week loads retain the latest selection without writes")
        }
        do {
            let path = file("explicit"), port = BridgeFaultPort(file: path)
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.explicit.",
                clock: { bridgeClock })
            await m.load(week)
            var draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let first = await m.save(draft), repeated = await m.save(draft)
            let actions = await port.actionIDs()
            try verifyBridge(
                first?.revision == 1 && repeated == first && actions.count == 1,
                "Committed draft returns cached receipt without another write")
            try verifyBridge(
                m.week?.days[3].isConfirmed == true && m.week?.confirmations.count == 1,
                "Positive current report refreshed")
            draft.report = try bridgeReport(empty: true)
            let changed = await m.save(draft)
            try verifyBridge(
                changed == nil && m.saveError != nil,
                "A committed editor cannot silently become another action")
            try verifyBridge(
                FileManager.default.fileExists(atPath: path.path),
                "Only explicit action creates dedicated file")
            passed("explicit confirmation creates storage once and committed retries do not write")
        }
        do {
            let m = model(file("empty")); await m.load(week)
            let first = await m.save(.confirm(report: try bridgeReport(empty: true)))
            try verifyBridge(
                first?.revision == 1 && m.week?.days[3].isExplicitlyEmpty == true,
                "Explicit empty distinct from unknown")
            let removed = await m.save(.remove(day: "2035-02-22", expectedRevision: 1))
            try verifyBridge(
                removed?.revision == 2 && m.week?.days[3].report == nil
                    && m.week?.days[3].latestRevision?.revision == 2, "Tombstone retained")
            let again = await m.save(.confirm(report: try bridgeReport(), expectedRevision: 2))
            try verifyBridge(
                again?.revision == 3 && m.week?.days[3].report?.windows[0].id == "raw-window",
                "Explicit expected tombstone, raw IDs retained")
            passed("empty remove and reconfirm use exact date revisions and raw window IDs")
        }
        do {
            let path = file("stale"), m = model(path); await m.load(week)
            _ = await m.save(.confirm(report: try bridgeReport()))
            let stale = ManualAvailabilityDraft.correct(
                report: try bridgeReport(), expectedRevision: 1)
            let external = try ManualAvailabilityStore(file: path, profileID: bridgeProfile)
            _ = try external.apply(
                .correct(
                    actionID: "pulse-synthetic-test.external", report: bridgeReport(empty: true),
                    expectedRevision: 1), recordedAt: bridgeClock)
            let result = await m.save(stale)
            try verifyBridge(
                result == nil && m.requiresReload && m.week == nil
                    && m.draftStatus(stale.id) == .rejected,
                "Stale source is explicit typed rejection")
            await m.load(week)
            try verifyBridge(
                m.week?.days[3].isExplicitlyEmpty == true && !m.requiresReload,
                "Reload shows actual newer source")
            let corrected = await m.save(.correct(report: try bridgeReport(), expectedRevision: 2))
            try verifyBridge(
                corrected?.revision == 3, "Fresh expected version, no silent stale rebase")
            passed("concurrent source correction requires reload and fresh expected revision")
        }
        do {
            let path = file("uncertain"), port = BridgeFaultPort(file: path)
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.uncertain.",
                clock: { bridgeClock })
            await m.load(week); await port.set(.beforeWrite)
            var draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let first = await m.save(draft)
            try verifyBridge(
                first == nil && m.draftStatus(draft.id) == .unconfirmed,
                "No acknowledgement for uncertain result")
            draft.report = try bridgeReport(empty: true)
            let changed = await m.save(draft)
            try verifyBridge(
                changed == nil && !FileManager.default.fileExists(atPath: path.path),
                "Changed uncertain retry cannot write")
            draft.report = try bridgeReport()
            let retry = await m.save(draft), ids = await port.actionIDs()
            try verifyBridge(
                retry?.revision == 1 && ids.count == 2 && ids[0] == ids[1],
                "Same action on unchanged retry")
            passed("unconfirmed draft is typed locked and unchanged retry keeps action ID")
        }
        do {
            let path = file("lost-ack"), port = BridgeFaultPort(file: path)
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.lost.", clock: { bridgeClock }
            )
            await m.load(week); await port.set(.lostAcknowledgement)
            let draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let first = await m.save(draft), recovered = await m.save(draft),
                ids = await port.actionIDs()
            let store = try ManualAvailabilityStore(file: path, profileID: bridgeProfile)
            try verifyBridge(
                first == nil && recovered?.replay == true && ids.count == 2 && ids[0] == ids[1],
                "Lost acknowledgement recovers original receipt")
            try verifyBridge(
                try store.history(for: "2035-02-22").count == 1, "Exactly one durable report")
            passed("real committed lost acknowledgement recovers by same command without duplicate")
        }
        do {
            let path = file("lost-ack-clock"), port = BridgeFaultPort(file: path),
                clock = BridgeRetryClock()
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.clock-retry.",
                clock: { try clock.now() })
            await m.load(week); await port.set(.lostAcknowledgement)
            var draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let lost = await m.save(draft)
            try verifyBridge(
                lost == nil && m.draftStatus(draft.id) == .unconfirmed,
                "Real commit with lost acknowledgement starts unconfirmed")
            let clockFailed = await m.save(draft)
            try verifyBridge(
                clockFailed == nil && m.draftStatus(draft.id) == .unconfirmed,
                "Pre-dispatch clock failure cannot reclassify the earlier unconfirmed operation as rejected"
            )
            draft.report = try bridgeReport(empty: true)
            let changed = await m.save(draft), beforeRecovery = await port.actionIDs()
            try verifyBridge(
                changed == nil && beforeRecovery.count == 1
                    && m.draftStatus(draft.id) == .unconfirmed,
                "Changed payload stays blocked after the retry clock failure")
            draft.report = try bridgeReport()
            let recovered = await m.save(draft), dispatched = await port.actionIDs()
            let store = try ManualAvailabilityStore(file: path, profileID: bridgeProfile)
            try verifyBridge(
                recovered?.replay == true && recovered?.recordedAt.original == bridgeClock
                    && dispatched.count == 2 && dispatched[0] == dispatched[1],
                "Recovered receipt keeps original action and learned clock despite later attempt time"
            )
            try verifyBridge(
                try store.history(for: "2035-02-22").count == 1,
                "Clock/retry sequence commits exactly one revision")
            passed(
                "lost acknowledgement then retry clock failure remains locked and recovers original action receipt"
            )
        }
        do {
            let port = BridgeFaultPort(file: file("rejected"))
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.rejected.",
                clock: { bridgeClock })
            await m.load(week); await port.set(.definiteRejection)
            var draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let first = await m.save(draft)
            try verifyBridge(
                first == nil && m.draftStatus(draft.id) == .rejected,
                "Definite rejected form editable")
            draft.report = try bridgeReport(empty: true)
            let second = await m.save(draft), ids = await port.actionIDs()
            try verifyBridge(
                second?.revision == 1 && ids.count == 2 && ids[0] != ids[1]
                    && m.week?.days[3].isExplicitlyEmpty == true,
                "Changed definite rejection gets fresh action only")
            passed("changed definitely rejected draft gets a fresh independent action ID")
        }
        for (name, fault) in [
            ("refresh-failure", BridgeFaultPort.Fault.refreshFailure),
            ("refresh-behind", .refreshBehind),
        ] {
            let port = BridgeFaultPort(file: file(name))
            let m = ManualAvailabilityModel(
                repository: port, actionPrefix: "pulse-synthetic-test.refresh.",
                clock: { bridgeClock })
            await m.load(week); await port.set(fault)
            let draft = ManualAvailabilityDraft.confirm(report: try bridgeReport())
            let receipt = await m.save(draft)
            try verifyBridge(
                receipt?.revision == 1 && m.saveError == nil && m.committedRefreshError != nil
                    && m.requiresReload && m.week == nil,
                "Committed but stale source is never presented as unsaved")
            if case .committed = m.draftStatus(draft.id) {
            } else {
                throw WorkoutError("test-failure", "Missing typed committed state")
            }
            let repeated = await m.save(draft), ids = await port.actionIDs()
            try verifyBridge(
                repeated == receipt && ids.count == 1,
                "Refresh failure cannot encourage another write")
            await m.load(week)
            try verifyBridge(
                m.week?.days[3].isConfirmed == true && m.committedRefreshError == nil
                    && !m.requiresReload, "Reload recovers committed source")
            passed("\(name) returns committed receipt and requires read refresh without duplicate")
        }
        do {
            let path = file("invalid-clock")
            let m = ManualAvailabilityModel(
                file: path, profileID: bridgeProfile, clock: { "invalid" })
            await m.load(week); let result = await m.save(.confirm(report: try bridgeReport()))
            try verifyBridge(
                result == nil && m.saveError != nil
                    && !FileManager.default.fileExists(
                        atPath: path.deletingLastPathComponent().path),
                "Invalid operation clock cannot initialize storage")
            let longProfile = "pulse-synthetic-test." + String(repeating: "x", count: 235)
            let long = ManualAvailabilityModel(
                file: file("long-profile"), profileID: longProfile, clock: { bridgeClock })
            await long.load(week); let saved = await long.save(.confirm(report: try bridgeReport()))
            try verifyBridge(
                longProfile.utf8.count == 256 && saved?.revision == 1,
                "Action IDs remain bounded even for longest profile")
            passed("invalid clock does no IO and maximum profile does not overflow action IDs")
        }
        do {
            let empty = root.appendingPathComponent("empty.sqlite"); try Data().write(to: empty)
            let directory = root.appendingPathComponent("directory.sqlite");
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let parentFile = root.appendingPathComponent("parent-file");
            try Data("generated".utf8).write(to: parentFile)
            let link = root.appendingPathComponent("link.sqlite");
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: empty)
            let foreign = root.appendingPathComponent("foreign.sqlite")
            do {
                let db = try SQLiteDatabase(file: foreign);
                try db.execute(
                    "CREATE TABLE sentinel(x); PRAGMA application_id=123; PRAGMA user_version=1;")
            }
            let own = file("wrong-profile");
            try FileManager.default.createDirectory(
                at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try ManualAvailabilityStore(file: own, profileID: "pulse-synthetic-test.other")
            let future = root.appendingPathComponent("future.sqlite")
            _ = try ManualAvailabilityStore(file: future, profileID: bridgeProfile)
            do {
                let db = try SQLiteDatabase(file: future); try db.execute("PRAGMA user_version=2;")
            }
            let linkedParent = root.appendingPathComponent("linked-parent")
            try FileManager.default.createSymbolicLink(
                at: linkedParent, withDestinationURL: own.deletingLastPathComponent())
            let sidecar = root.appendingPathComponent("sidecar.sqlite")
            _ = try ManualAvailabilityStore(file: sidecar, profileID: bridgeProfile)
            try Data("generated journal fixture".utf8).write(
                to: URL(fileURLWithPath: sidecar.path + "-journal"))
            let paths = [
                empty, directory, parentFile.appendingPathComponent("child.sqlite"), link, foreign,
                own, future, sidecar,
                linkedParent.appendingPathComponent("new.sqlite"),
                URL(string: "https://example.invalid/not-local.sqlite")!,
            ]
            let emptyBefore = try Data(contentsOf: empty),
                foreignBefore = try Data(contentsOf: foreign), ownBefore = try Data(contentsOf: own)
            for path in paths {
                let m = model(path); await m.load(week)
                try verifyBridge(
                    m.week == nil && m.loadError != nil && m.requiresReload,
                    "Unexpected source remains unavailable: \(path)")
                let result = await m.save(.confirm(report: try bridgeReport()))
                try verifyBridge(result == nil, "Unavailable source cannot become a new writer")
            }
            try verifyBridge(
                try Data(contentsOf: empty) == emptyBefore
                    && Data(contentsOf: foreign) == foreignBefore
                    && Data(contentsOf: own) == ownBefore, "Rejected files unchanged")
            passed(
                "empty directory parent-file symlink foreign-profile and nonfile sources fail closed"
            )
        }
        do {
            let path = file("read-equivalence");
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            let store = try ManualAvailabilityStore(file: path, profileID: bridgeProfile)
            _ = try store.apply(
                .confirm(actionID: "pulse-synthetic-test.raw", report: bridgeReport()),
                recordedAt: bridgeClock)
            _ = try store.apply(
                .confirm(
                    actionID: "pulse-synthetic-test.empty",
                    report: .init(day: "2035-02-23", timeZone: week.timeZone, windows: [])),
                recordedAt: bridgeClock)
            let expected = try store.week(week), bytes = try Data(contentsOf: path),
                actual = try ManualAvailabilityRead.load(
                    file: path, profileID: bridgeProfile, week: week)
            try verifyBridge(
                actual == expected && Data(contentsOf: path) == bytes,
                "Read-only source equals authoritative core projection, including sourceIDs and rawreports"
            )
            let db = try SQLiteDatabase(file: path);
            try db.execute(
                "UPDATE availability_receipts SET command_hash=zeroblob(32) WHERE action_id='pulse-synthetic-test.raw';"
            )
            let corruptBytes = try Data(contentsOf: path), m = model(path); await m.load(week)
            try verifyBridge(
                m.week == nil && m.loadError != nil && Data(contentsOf: path) == corruptBytes,
                "Corrupt current receipt never becomes an unknown/empty success")
            passed(
                "readonly projection matches exact core and rejects corrupt current receipts without repair"
            )
        }
        print("NATIVE_GROUPS=\(groups)")
    }
    private static func process(_ args: [String]) throws {
        let file = URL(fileURLWithPath: args[2]), week = try bridgeWeek()
        if args[1] == "seed" {
            let store = try ManualAvailabilityStore(file: file, profileID: bridgeProfile)
            _ = try store.apply(
                .confirm(actionID: "pulse-synthetic-test.seed", report: bridgeReport()),
                recordedAt: bridgeClock)
            print("SEEDED")
        } else if args[1] == "deny-writes-read" || args[1] == "deny-writes-missing" {
            let canary = URL(fileURLWithPath: args[3]); var denied = false
            do { try Data("must be denied".utf8).write(to: canary) } catch { denied = true }
            try verifyBridge(denied, "OS sandbox must deny the write canary")
            let source = try ManualAvailabilityRead.load(
                file: file, profileID: bridgeProfile, week: week)
            try verifyBridge(
                source.confirmations.count == (args[1] == "deny-writes-read" ? 1 : 0),
                "Read succeeds with actual write denial")
            print("OS_WRITE_DENIED_READ_OK")
        } else {
            throw WorkoutError("test-failure", "Unknown bridge process mode")
        }
    }
}
