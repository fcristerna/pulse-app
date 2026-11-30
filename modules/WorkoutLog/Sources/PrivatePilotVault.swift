import CryptoKit
import Foundation

private struct PilotKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func pilotObject(_ decoder: Decoder, keys: Set<String>) throws -> KeyedDecodingContainer<
    PilotKey
> {
    let c = try decoder.container(keyedBy: PilotKey.self)
    guard Set(c.allKeys.map(\.stringValue)) == keys else {
        throw WorkoutError("pilot-format", "The encrypted pilot has unsupported or missing fields.")
    }
    return c
}

/// Fixed synthetic rehearsal scope. It is not authorization to collect personal data.
public struct PilotWindow: Codable, Equatable, Sendable {
    public let version: Int
    public let mode: String
    public let days: Int
    public let startDay: String
    public let timeZone: String
    /// Inclusive seventh morning and exclusive calendar boundary.
    public var endDay: String { try! SleepEnergyCalendar.nextDay(startDay, adding: 6) }
    public var endExclusiveDay: String { try! SleepEnergyCalendar.nextDay(startDay, adding: 7) }

    public init(startDay: String, timeZone: String) throws {
        _ = try SleepEnergyCalendar.zone(timeZone)
        // Every morning must actually exist in the declared calendar/zone.
        for offset in 0...7 {
            let day = try SleepEnergyCalendar.nextDay(startDay, adding: offset)
            _ = try SleepEnergyCalendar.start(of: day, timeZone: timeZone)
        }
        self.version = 1; self.mode = "synthetic"; self.days = 7
        self.startDay = startDay; self.timeZone = timeZone
    }
    public init(from decoder: Decoder) throws {
        let c = try pilotObject(decoder, keys: ["version", "mode", "days", "startDay", "timeZone"])
        guard try c.decode(Int.self, forKey: PilotKey("version")) == 1,
            try c.decode(String.self, forKey: PilotKey("mode")) == "synthetic",
            try c.decode(Int.self, forKey: PilotKey("days")) == 7
        else {
            throw WorkoutError(
                "pilot-window", "Only the fixed seven-day synthetic pilot window is supported.")
        }
        try self.init(
            startDay: c.decode(String.self, forKey: PilotKey("startDay")),
            timeZone: c.decode(String.self, forKey: PilotKey("timeZone")))
    }
    func validate(_ command: SleepEnergyCommand) throws {
        guard command.entry.morningDay >= startDay, command.entry.morningDay < endExclusiveDay,
            command.entry.timeZone == timeZone
        else {
            throw WorkoutError(
                "pilot-window",
                "The check-in does not belong to this pilot's seven mornings and timezone.")
        }
    }
}

public struct PilotCommandRecord: Codable, Sendable {
    public let command: SleepEnergyCommand
    public let recordedAt: EvidenceInstant
    public init(command: SleepEnergyCommand, recordedAt: EvidenceInstant) {
        self.command = command; self.recordedAt = recordedAt
    }
    public init(from decoder: Decoder) throws {
        let c = try pilotObject(decoder, keys: ["command", "recordedAt"])
        command = try c.decode(SleepEnergyCommand.self, forKey: PilotKey("command"))
        recordedAt = try c.decode(EvidenceInstant.self, forKey: PilotKey("recordedAt"))
    }
}

public enum PilotRecoveryState: String, Codable, Sendable { case missing, ready, unreadable }
public struct PilotVaultState: Encodable, Sendable {
    public let week: SleepEnergyWeek
    public let checkInCount: Int
    public let revisionCount: Int
    public let hasActivePayload: Bool
    public let recoveryState: PilotRecoveryState
    public let recoveryCheckInCount: Int?
    public var recoveryAvailable: Bool { recoveryState == .ready }
    /// Empty approved payload slots; the fixed lock file is not trial data.
    public var isCompletelyEmpty: Bool { !hasActivePayload && recoveryState == .missing }
}

private enum PilotLimit {
    static let records = 256
    static let plaintext = 512 * 1024
    static let file = 768 * 1024
}
private struct PilotBody: Codable {
    let version: Int
    let window: PilotWindow
    let records: [PilotCommandRecord]
    init(window: PilotWindow, records: [PilotCommandRecord]) {
        version = 1; self.window = window; self.records = records
    }
    init(from decoder: Decoder) throws {
        let c = try pilotObject(decoder, keys: ["version", "window", "records"])
        guard try c.decode(Int.self, forKey: PilotKey("version")) == 1 else {
            throw WorkoutError(
                "pilot-format", "The encrypted pilot payload version is unsupported.")
        }
        version = 1; window = try c.decode(PilotWindow.self, forKey: PilotKey("window"))
        var list = try c.nestedUnkeyedContainer(forKey: PilotKey("records"))
        if let count = list.count, count > PilotLimit.records { throw Self.tooLarge }
        var records: [PilotCommandRecord] = []
        while !list.isAtEnd {
            guard records.count < PilotLimit.records else { throw Self.tooLarge }
            records.append(try list.decode(PilotCommandRecord.self))
        }
        self.records = records
    }
    static var tooLarge: WorkoutError {
        WorkoutError("pilot-too-large", "This pilot exceeds its supported check-in history bound.")
    }
}
private struct PilotEnvelope: Codable {
    let format: String
    let version: Int
    let algorithm: String
    let sealed: Data
    init(sealed: Data) {
        format = "pulse-pilot-vault"; version = 1; algorithm = "AES-256-GCM"; self.sealed = sealed
    }
    init(from decoder: Decoder) throws {
        let c = try pilotObject(decoder, keys: ["format", "version", "algorithm", "sealed"])
        format = try c.decode(String.self, forKey: PilotKey("format"))
        version = try c.decode(Int.self, forKey: PilotKey("version"))
        algorithm = try c.decode(String.self, forKey: PilotKey("algorithm"))
        sealed = try c.decode(Data.self, forKey: PilotKey("sealed"))
        guard format == "pulse-pilot-vault", version == 1, algorithm == "AES-256-GCM" else {
            throw WorkoutError("pilot-format", "The encrypted pilot format is unsupported.")
        }
    }
}
private struct PilotAuthentication: Encodable {
    let format = "pulse-pilot-vault"
    let version = 1
    let algorithm = "AES-256-GCM"
    let slot: String
    let window: PilotWindow
}
private struct LoadedPilot {
    let records: [PilotCommandRecord]
    let store: SleepEnergyStore
    let present: Bool
}

/// Encrypted synthetic readiness rehearsal. SQLite is used only in memory.
/// The app supplies a key; this core never reads Keychain or opens an ordinary diary file.
/// One serial owner per instance; the supplied file adapter locks independent processes.
public final class PrivatePilotVault {
    public let window: PilotWindow
    private let key: SymmetricKey
    private let files: PilotVaultFiles
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()
    private var closed = false

    public init(directory: URL, key: SymmetricKey, window: PilotWindow) throws {
        guard key.bitCount == 256 else {
            throw WorkoutError("pilot-key", "The pilot requires a 256-bit local key.")
        }
        self.key = key; self.window = window
        encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        files = try PilotVaultFiles(directory: directory)
    }

    public func state() throws -> PilotVaultState {
        try requireOpen()
        return try files.withLock {
            let active = try load(.active)
            let week = try active.store.week(starting: window.startDay)
            let recovery: PilotRecoveryState
            let recoveryCount: Int?
            do {
                let saved = try load(.recovery)
                if saved.present {
                    let count = try saved.store.week(starting: window.startDay).rows.compactMap(
                        \.record
                    ).count
                    recovery = .ready
                    recoveryCount = count
                } else {
                    recovery = .missing; recoveryCount = nil
                }
            } catch { recovery = .unreadable; recoveryCount = nil }
            return PilotVaultState(
                week: week, checkInCount: week.rows.compactMap(\.record).count,
                revisionCount: active.records.count, hasActivePayload: active.present,
                recoveryState: recovery, recoveryCheckInCount: recoveryCount)
        }
    }

    public func apply(_ command: SleepEnergyCommand, recordedAt: String) throws
        -> SleepEnergyReceipt
    {
        try apply(command, recordedAt: recordedAt, beforeCommit: {})
    }
    func apply(
        _ command: SleepEnergyCommand, recordedAt: String,
        beforeCommit: () throws -> Void
    ) throws -> SleepEnergyReceipt {
        try requireOpen(); try window.validate(command)
        return try files.withLock {
            let active = try load(.active)
            // An existing recovery copy binds the key epoch even when active was erased.
            // A corrupt/foreign copy requires explicit erasure before a new active log.
            if !active.present { _ = try load(.recovery) }
            let receipt = try active.store.apply(command, recordedAt: recordedAt)
            // Idempotent retry leaves the original ciphertext and original availability intact.
            if receipt.replay { return receipt }
            guard active.records.count < PilotLimit.records else { throw PilotBody.tooLarge }
            let records =
                active.records + [
                    PilotCommandRecord(command: command, recordedAt: receipt.recordedAt)
                ]
            let bytes = try seal(records, for: .active)
            try files.publish(bytes, to: .active, beforeCommit: beforeCommit)
            return receipt
        }
    }

    public func makeRecovery() throws { try makeRecovery(beforeCommit: {}) }
    func makeRecovery(beforeCommit: () throws -> Void) throws {
        try requireOpen()
        try files.withLock {
            let active = try load(.active)
            guard !active.records.isEmpty else {
                throw WorkoutError("pilot-empty", "There are no active check-ins to recover.")
            }
            try files.publish(
                seal(active.records, for: .recovery), to: .recovery, beforeCommit: beforeCommit)
        }
    }

    public func restoreRecovery() throws { try restoreRecovery(beforeCommit: {}) }
    func restoreRecovery(beforeCommit: () throws -> Void) throws {
        try requireOpen()
        try files.withLock {
            // An invalid active file must fail here. Explicit erase is the repair action.
            let active = try load(.active)
            guard active.records.isEmpty else {
                throw WorkoutError(
                    "pilot-restore-nonempty",
                    "Erase active check-ins explicitly before restoring the recovery copy.")
            }
            let recovery = try load(.recovery)
            guard recovery.present else {
                throw WorkoutError("pilot-recovery-missing", "There is no local recovery copy.")
            }
            try files.publish(
                seal(recovery.records, for: .active), to: .active, beforeCommit: beforeCommit)
        }
    }

    /// Removes only the active encrypted slot; the independently controlled recovery copy remains.
    public func eraseCheckIns() throws { try eraseCheckIns(beforeCommit: {}) }
    func eraseCheckIns(beforeCommit: () throws -> Void) throws {
        try requireOpen()
        try files.withLock { try files.remove(.active, beforeCommit: beforeCommit) }
    }
    public func eraseRecovery() throws { try eraseRecovery(beforeCommit: {}) }
    func eraseRecovery(beforeCommit: () throws -> Void) throws {
        try requireOpen()
        try files.withLock { try files.remove(.recovery, beforeCommit: beforeCommit) }
    }
    public func close() { closed = true }

    private func requireOpen() throws {
        guard !closed else {
            throw WorkoutError(
                "pilot-closed", "This pilot session is closed. Reopen it before continuing.")
        }
    }
    private func authentication(_ slot: PilotVaultFiles.Slot) throws -> Data {
        try encoder.encode(
            PilotAuthentication(slot: slot == .active ? "active" : "recovery", window: window))
    }
    private func seal(_ records: [PilotCommandRecord], for slot: PilotVaultFiles.Slot) throws
        -> Data
    {
        guard records.count <= PilotLimit.records else { throw PilotBody.tooLarge }
        let plaintext = try encoder.encode(PilotBody(window: window, records: records))
        guard plaintext.count <= PilotLimit.plaintext else { throw PilotBody.tooLarge }
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: authentication(slot))
        guard let combined = sealed.combined else {
            throw WorkoutError("pilot-crypto", "The encrypted pilot could not be prepared.")
        }
        let bytes = try encoder.encode(PilotEnvelope(sealed: combined))
        guard bytes.count <= PilotLimit.file else { throw PilotBody.tooLarge }
        return bytes
    }
    private func load(_ slot: PilotVaultFiles.Slot) throws -> LoadedPilot {
        let store = try SleepEnergyStore(inMemory: ())
        guard let bytes = try files.read(slot, maxBytes: PilotLimit.file) else {
            return LoadedPilot(records: [], store: store, present: false)
        }
        let body: PilotBody
        do {
            let envelope = try decoder.decode(PilotEnvelope.self, from: bytes)
            guard envelope.sealed.count <= PilotLimit.plaintext + 28 else {
                throw PilotBody.tooLarge
            }
            let box = try AES.GCM.SealedBox(combined: envelope.sealed)
            let plaintext = try AES.GCM.open(box, using: key, authenticating: authentication(slot))
            guard plaintext.count <= PilotLimit.plaintext else { throw PilotBody.tooLarge }
            body = try decoder.decode(PilotBody.self, from: plaintext)
        } catch let error as WorkoutError { throw error } catch {
            throw WorkoutError(
                "pilot-authentication",
                "The pilot could not be authenticated for this local key and window. Its contents were left in place."
            )
        }
        guard body.window == window else {
            throw WorkoutError("pilot-window", "The encrypted pilot belongs to another window.")
        }
        for (offset, record) in body.records.enumerated() {
            try window.validate(record.command)
            let receipt = try store.apply(record.command, recordedAt: record.recordedAt)
            guard !receipt.replay, receipt.sequence == offset + 1 else {
                throw WorkoutError(
                    "pilot-history",
                    "The encrypted pilot contains duplicate or invalid action history.")
            }
        }
        try store.verifyIntegrity()
        return LoadedPilot(records: body.records, store: store, present: true)
    }
}
