import CryptoKit
import Foundation

private struct VaultFailure: Error { let message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw VaultFailure(message: message) }
}
private func reject(_ code: String? = nil, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError {
        if let code { try check(error.code == code, "Expected \(code), received \(error.code)") };
        return
    } catch { if code == nil { return }; throw error }
    throw VaultFailure(message: "An invalid operation succeeded")
}
private let fixtureKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
private func window() throws -> PilotWindow {
    try PilotWindow(startDay: "2035-02-19", timeZone: "America/Mazatlan")
}
private func command(_ id: String = "synthetic.unique-energy-marker.record", energy: Int = 3) throws
    -> SleepEnergyCommand
{
    try .record(
        actionID: id,
        entry: SleepEnergyEntry(
            morningDay: "2035-02-22", timeZone: "America/Mazatlan", energy: energy))
}
private func emit(_ value: [String: Any]) throws {
    try FileHandle.standardOutput.write(
        contentsOf: JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            + Data([10]))
}
private func rawWrite(_ bytes: Data, to file: URL) throws {
    try bytes.write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}
// Independent fixture framing: use the declared format/AAD literals, not the vault encoder.
private func sealedFixture(records: [Any], in window: PilotWindow, slot: String = "active") throws
    -> Data
{
    let scope: [String: Any] = [
        "version": 1, "mode": "synthetic", "days": 7, "startDay": window.startDay,
        "timeZone": window.timeZone,
    ]
    let body = try JSONSerialization.data(
        withJSONObject: ["version": 1, "window": scope, "records": records], options: [.sortedKeys])
    let aad = try JSONSerialization.data(
        withJSONObject: [
            "format": "pulse-pilot-vault", "version": 1, "algorithm": "AES-256-GCM", "slot": slot,
            "window": scope,
        ], options: [.sortedKeys])
    let ciphertext = try AES.GCM.seal(body, using: fixtureKey, authenticating: aad).combined!
    return try JSONSerialization.data(
        withJSONObject: [
            "format": "pulse-pilot-vault", "version": 1, "algorithm": "AES-256-GCM",
            "sealed": ciphertext.base64EncodedString(),
        ], options: [.sortedKeys])
}

@main struct PrivatePilotVaultChecks {
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            throw VaultFailure(message: "Supply mode and scratch directory")
        }
        let mode = CommandLine.arguments[1],
            root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        if mode == "worker" {
            let boundary = CommandLine.arguments[3]
            let vault = try PrivatePilotVault(
                directory: root.appendingPathComponent("vault"), key: fixtureKey, window: window())
            func stop() throws {
                try Data(boundary.utf8).write(to: root.appendingPathComponent("boundary"))
                while true { Thread.sleep(forTimeInterval: 0.05) }
            }
            let receipt = try vault.apply(
                command(), recordedAt: "2035-02-22T18:00:00Z",
                beforeCommit: {
                    if boundary == "before-publish" { try stop() }
                })
            if boundary == "after-publish-before-ack" { try stop() }
            try emit(["acknowledged": true, "sequence": receipt.sequence])
            try stop()
        }
        if mode == "verify-crash" {
            let present = CommandLine.arguments[3] == "present"
            let vault = try PrivatePilotVault(
                directory: root.appendingPathComponent("vault"), key: fixtureKey, window: window())
            try check(
                try vault.state().checkInCount == (present ? 1 : 0),
                "Interrupted publication exposed wrong state")
            let receipt = try vault.apply(command(), recordedAt: "2035-02-22T18:01:00Z")
            try check(receipt.replay == present, "Lost acknowledgement failed to reconcile")
            try check(try vault.state().revisionCount == 1, "Retry duplicated the command log")
            try emit(["status": "PASS", "replay": receipt.replay, "revisions": 1])
            return
        }
        if mode == "race-worker" {
            let label = CommandLine.arguments[3], value = Int(CommandLine.arguments[4])!
            let vault = try PrivatePilotVault(
                directory: root.appendingPathComponent("vault"), key: fixtureKey, window: window())
            try Data().write(to: root.appendingPathComponent("ready-" + label))
            while !FileManager.default.fileExists(atPath: root.appendingPathComponent("go").path) {
                Thread.sleep(forTimeInterval: 0.01)
            }
            do {
                _ = try vault.apply(
                    command("synthetic.race." + label, energy: value),
                    recordedAt: "2035-02-22T18:00:00Z")
                try emit(["outcome": "accepted", "label": label, "energy": value])
            } catch let error as WorkoutError {
                try emit(["outcome": "rejected", "code": error.code])
            }
            return
        }
        if mode == "verify-race" {
            let vault = try PrivatePilotVault(
                directory: root.appendingPathComponent("vault"), key: fixtureKey, window: window())
            let state = try vault.state()
            try check(
                state.checkInCount == 1 && state.revisionCount == 1,
                "Concurrent writers lost or duplicated a command")
            try emit(["status": "PASS", "check_ins": 1, "revisions": 1])
            return
        }
        guard mode == "checks" else { throw VaultFailure(message: "Unknown test mode") }
        let scope = try window(), directory = root.appendingPathComponent("lifecycle"),
            active = directory.appendingPathComponent("active.pulsevault"),
            recovery = directory.appendingPathComponent("recovery.pulsevault")
        let vault = try PrivatePilotVault(directory: directory, key: fixtureKey, window: scope)
        var groups: [String] = []
        let empty = try vault.state()
        try check(
            empty.isCompletelyEmpty && empty.checkInCount == 0 && empty.recoveryState == .missing,
            "Fresh vault must have no seed or hidden payload")
        try reject("pilot-empty") { try vault.makeRecovery() }
        try reject("pilot-key") {
            _ = try PrivatePilotVault(
                directory: root.appendingPathComponent("bad-key"),
                key: SymmetricKey(size: .bits128), window: scope)
        }
        try check(
            scope.endDay == "2035-02-25" && scope.endExclusiveDay == "2035-02-26",
            "Seven-day scope is wrong")
        groups.append("empty-no-seed-and-fixed-window")

        let initial = try command()
        let first = try vault.apply(initial, recordedAt: "2035-02-22T18:00:00.000000000000000001Z")
        let firstBytes = try Data(contentsOf: active)
        let retry = try vault.apply(initial, recordedAt: "2035-02-01T00:00:00Z")
        try check(
            retry.replay && retry.sequence == first.sequence
                && retry.recordedAt == first.recordedAt,
            "Retry changed original sequence or availability")
        try check(try Data(contentsOf: active) == firstBytes, "Retry republished ciphertext")
        let corrected = try SleepEnergyCommand.correct(
            actionID: "synthetic.correct", morningDay: "2035-02-22", expectedRevision: 1,
            entry: SleepEnergyEntry(
                morningDay: "2035-02-22", timeZone: scope.timeZone, energy: 4,
                estimatedWakeTime: "2035-02-22T06:45:00.123456789012345678-07:00"))
        _ = try vault.apply(corrected, recordedAt: "2035-02-22T18:00:00.000000000000000002Z")
        let reopened = try PrivatePilotVault(directory: directory, key: fixtureKey, window: scope)
        let current = try reopened.state()
        try check(
            current.checkInCount == 1 && current.revisionCount == 2
                && current.week.rows[3].record?.entry.energy == 4,
            "Replayed projection does not match accepted corrections")
        try check(
            current.week.rows[3].record?.entry.estimatedBedtime == nil
                && current.week.rows[3].record?.entry.estimatedWakeTime
                    == "2035-02-22T06:45:00.123456789012345678-07:00",
            "Coverage or raw precision changed")
        let encrypted = try Data(contentsOf: active)
        for marker in [
            "synthetic.unique-energy-marker", "2035-02-22T06:45", "America/Mazatlan",
            "SQLite format 3",
        ] {
            try check(
                encrypted.range(of: Data(marker.utf8)) == nil,
                "Plain diary content was written to a slot")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try check(
            Set(names) == [".vault.lock", "active.pulsevault"], "Unexpected private vault files")
        groups.append("memory-projection-exact-replay-and-ciphertext-only-slots")

        let before = try Data(contentsOf: active)
        try reject("pilot-window") {
            _ = try vault.apply(
                .record(
                    actionID: "synthetic.outside",
                    entry: SleepEnergyEntry(
                        morningDay: "2035-02-26", timeZone: scope.timeZone, energy: 3)),
                recordedAt: "2035-02-26T18:00:00Z")
        }
        try reject("pilot-window") {
            _ = try vault.apply(
                .record(
                    actionID: "synthetic.zone",
                    entry: SleepEnergyEntry(morningDay: "2035-02-22", timeZone: "UTC", energy: 3)),
                recordedAt: "2035-02-22T18:01:00Z")
        }
        try reject("diary-action-conflict") {
            _ = try vault.apply(command(energy: 5), recordedAt: "2035-02-22T18:01:00Z")
        }
        try reject("stale-diary-revision") {
            _ = try vault.apply(
                .correct(
                    actionID: "synthetic.stale", morningDay: "2035-02-22", expectedRevision: 1,
                    entry: SleepEnergyEntry(
                        morningDay: "2035-02-22", timeZone: scope.timeZone, energy: 2)),
                recordedAt: "2035-02-22T18:01:00Z")
        }
        try check(try Data(contentsOf: active) == before, "Rejected input changed a slot")
        groups.append("scope-stale-and-conflict-atomicity")

        try vault.makeRecovery()
        let saved = try Data(contentsOf: recovery)
        try check(
            saved != Data(contentsOf: active),
            "Recovery must be independently sealed for its purpose")
        try check(try vault.state().recoveryCheckInCount == 1, "Recovery count is missing")
        try reject("pilot-restore-nonempty") { try vault.restoreRecovery() }
        try vault.eraseCheckIns()
        try check(
            try vault.state().checkInCount == 0 && vault.state().recoveryAvailable,
            "Erase active unexpectedly removed recovery")
        let wrongKey = try PrivatePilotVault(
            directory: directory, key: SymmetricKey(data: Data(repeating: 0x43, count: 32)),
            window: scope)
        try check(
            try wrongKey.state().recoveryState == .unreadable,
            "Wrong-key recovery status looked ready")
        try reject("pilot-authentication") {
            _ = try wrongKey.apply(initial, recordedAt: "2035-02-22T18:02:00Z")
        }
        try check(
            !FileManager.default.fileExists(atPath: active.path)
                && (try Data(contentsOf: recovery)) == saved,
            "Wrong-key recovery-only write changed key epoch")
        try vault.restoreRecovery()
        let restored = try vault.state()
        try check(
            restored.revisionCount == 2 && restored.week == current.week,
            "Recovery did not preserve logical history")
        try check(
            try vault.apply(initial, recordedAt: "2035-02-22T18:02:00Z").replay,
            "Recovered command receipt no longer replays")
        groups.append("independent-recovery-restore-and-wrong-key-only-state")

        let stableActive = try Data(contentsOf: active),
            stableRecovery = try Data(contentsOf: recovery)
        let next = try SleepEnergyCommand.record(
            actionID: "synthetic.next-day",
            entry: SleepEnergyEntry(morningDay: "2035-02-23", timeZone: scope.timeZone, energy: 3))
        func fault() throws { throw WorkoutError("injected-publish", "Synthetic atomic boundary") }
        try reject("injected-publish") {
            _ = try vault.apply(next, recordedAt: "2035-02-23T18:00:00Z", beforeCommit: fault)
        }
        try reject("injected-publish") { try vault.makeRecovery(beforeCommit: fault) }
        try reject("injected-publish") { try vault.eraseCheckIns(beforeCommit: fault) }
        try reject("injected-publish") { try vault.eraseRecovery(beforeCommit: fault) }
        try check(
            try Data(contentsOf: active) == stableActive
                && Data(contentsOf: recovery) == stableRecovery,
            "A failed publication/unlink changed prior slots")
        try vault.eraseCheckIns()
        try reject("injected-publish") { try vault.restoreRecovery(beforeCommit: fault) }
        try check(
            !FileManager.default.fileExists(atPath: active.path)
                && (try Data(contentsOf: recovery)) == stableRecovery,
            "A failed restore partially published")
        try vault.restoreRecovery()
        groups.append("faults-before-publication-and-unlink-preserve-state")

        let corruptionDir = root.appendingPathComponent("corruption")
        let corruption = try PrivatePilotVault(
            directory: corruptionDir, key: fixtureKey, window: scope)
        _ = try corruption.apply(initial, recordedAt: "2035-02-22T18:00:00Z")
        try corruption.makeRecovery()
        let ca = corruptionDir.appendingPathComponent("active.pulsevault"),
            cr = corruptionDir.appendingPathComponent("recovery.pulsevault")
        let good = try Data(contentsOf: ca), goodRecovery = try Data(contentsOf: cr)
        // A valid envelope with one changed authentication-tag bit must fail closed.
        var tampered = try JSONSerialization.jsonObject(with: good) as! [String: Any]
        var sealed = Data(base64Encoded: tampered["sealed"] as! String)!
        sealed[sealed.count - 1] ^= 1
        tampered["sealed"] = sealed.base64EncodedString()
        try rawWrite(JSONSerialization.data(withJSONObject: tampered), to: ca)
        try reject("pilot-authentication") { _ = try corruption.state() }
        // Cross-purpose substitution must not authenticate.
        try rawWrite(goodRecovery, to: ca)
        try reject("pilot-authentication") { _ = try corruption.state() }
        try reject("pilot-authentication") { try corruption.restoreRecovery() }
        try corruption.eraseCheckIns(); try corruption.restoreRecovery()
        try rawWrite(Data("corrupt".utf8), to: cr)
        try check(
            try corruption.state().recoveryState == .unreadable
                && corruption.state().checkInCount == 1, "Corrupt recovery hid a valid active diary"
        )
        try corruption.eraseRecovery()
        let otherWindow = try PrivatePilotVault(
            directory: corruptionDir, key: fixtureKey,
            window: PilotWindow(startDay: "2035-02-20", timeZone: scope.timeZone))
        try reject("pilot-authentication") { _ = try otherWindow.state() }
        try rawWrite(good, to: ca)
        var object = try JSONSerialization.jsonObject(with: good) as! [String: Any];
        object["unexpected"] = true
        try rawWrite(JSONSerialization.data(withJSONObject: object), to: ca)
        try reject("pilot-format") { _ = try corruption.state() }
        try corruption.eraseCheckIns()
        groups.append("authentication-slot-window-and-corrupt-active-fail-closed")

        let record = PilotCommandRecord(
            command: initial, recordedAt: try EvidenceInstant("2035-02-22T18:00:00Z"))
        let encodedRecord = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record))
        try rawWrite(sealedFixture(records: [encodedRecord, encodedRecord], in: scope), to: ca)
        try reject("pilot-history") { _ = try corruption.state() }
        try rawWrite(
            sealedFixture(records: Array(repeating: encodedRecord, count: 257), in: scope), to: ca)
        try reject("pilot-too-large") { _ = try corruption.state() }
        try corruption.eraseCheckIns()
        try vault.eraseCheckIns(); try vault.eraseRecovery()
        try vault.eraseCheckIns(); try vault.eraseRecovery()
        try check(
            try vault.state().isCompletelyEmpty, "Both explicit erases must leave no trial payload")
        try check(
            Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == [".vault.lock"],
            "Unexpected retained trial files")
        vault.close(); try reject("pilot-closed") { _ = try vault.state() }
        groups.append("authenticated-invalid-history-bounds-independent-erase-and-close")
        try emit([
            "status": "PASS", "groups": groups,
            "limitations": [
                "synthetic generated keys and records only",
                "process interruption is not power loss",
                "no real collection, export, Keychain or privacy certification",
            ],
        ])
    }
}
