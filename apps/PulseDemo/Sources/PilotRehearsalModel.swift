import Combine
import CryptoKit
import Foundation

enum PilotDataAction: Sendable, Equatable {
    case makeRecovery, restoreRecovery, eraseCheckIns, eraseRecovery
}

private enum PilotRehearsalCalendar {
    static let start = "2035-02-19"
    static let end = "2035-02-25"
    static let zone = "America/Mazatlan"
    // Generated submissions are simulated after the full seven-morning window has elapsed.
    static let recordedAt = "2035-02-25T23:59:59-07:00"
}

private actor RehearsalVaultAccess {
    private let directory: URL?
    private let keyStore: PilotDeviceKey

    init(directory: URL?, keyAccount: String) {
        self.directory = directory
        keyStore = PilotDeviceKey(account: keyAccount)
    }

    func state() throws -> PilotVaultState {
        try openedVault(allowCreate: false).state()
    }

    func save(_ command: SleepEnergyCommand) throws -> SleepEnergyReceipt {
        try openedVault(allowCreate: true).apply(
            command, recordedAt: PilotRehearsalCalendar.recordedAt)
    }

    func perform(_ action: PilotDataAction) throws {
        switch action {
        case .makeRecovery:
            try openedVault(allowCreate: false).makeRecovery()
        case .restoreRecovery:
            try openedVault(allowCreate: false).restoreRecovery()
        case .eraseCheckIns, .eraseRecovery:
            let files = try PilotVaultFiles(directory: location())
            try files.withLock {
                let slot: PilotVaultFiles.Slot = action == .eraseCheckIns ? .active : .recovery
                try files.remove(slot)
                if try !files.hasPayloads() {
                    do { try keyStore.remove() } catch {
                        throw WorkoutError(
                            "pilot-key-cleanup",
                            "The files were removed. Pulse could not confirm key removal. It must replace that key before the next save."
                        )
                    }
                }
            }
        }
    }

    private func openedVault(allowCreate: Bool) throws -> PrivatePilotVault {
        let directory = try location()
        let files = try PilotVaultFiles(directory: directory)
        let key = try files.withLock {
            // A valid active diary can still be read when its independent recovery slot is damaged.
            if let stored = try keyStore.read(),
                !allowCreate || (try? files.hasPayloads()) != false
            {
                return stored
            }
            if try files.hasPayloads() {
                throw WorkoutError(
                    "pilot-key-missing",
                    "The existing pilot files need their original device key. You can remove the local files in Data controls."
                )
            }
            guard allowCreate else { return SymmetricKey(size: .bits256) }
            // Replace a leftover key if the process stopped after deleting the last file.
            try keyStore.remove()
            return try keyStore.create()
        }
        let window = try PilotWindow(
            startDay: PilotRehearsalCalendar.start, timeZone: PilotRehearsalCalendar.zone)
        return try PrivatePilotVault(directory: directory, key: key, window: window)
    }

    private func location() throws -> URL {
        guard let directory else {
            throw WorkoutError("pilot-location", "Private application storage is unavailable.")
        }
        return directory
    }
}

@MainActor
final class PilotRehearsalModel: DiaryEditingModel {
    @Published private(set) var state: PilotVaultState?
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var error: String?

    let weekStart = PilotRehearsalCalendar.start
    let weekEnd = PilotRehearsalCalendar.end
    let timeZone = PilotRehearsalCalendar.zone
    private let storage: RehearsalVaultAccess

    init(directory: URL?, keyAccount: String) {
        storage = RehearsalVaultAccess(directory: directory, keyAccount: keyAccount)
    }

    func load() async {
        guard !isLoading, !isSaving else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do { state = try await storage.state() } catch {
            state = nil
            self.error = message(error, fallback: "Pulse could not open the private rehearsal.")
        }
    }

    func save(day: String, energy: Int, bedtime: String?, wake: String?, expectedVersion: Int?)
        async -> Bool
    {
        guard !isLoading, !isSaving else { return false }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            let entry = try SleepEnergyEntry(
                morningDay: day, timeZone: timeZone, energy: energy,
                estimatedBedtime: bedtime, estimatedWakeTime: wake)
            let command = try DiaryActions.command(
                entry: entry, revision: expectedVersion, prefix: "pulse-pilot.rehearsal.action.")
            _ = try await storage.save(command)
        } catch {
            self.error = message(
                error,
                fallback: "Pulse could not confirm the check-in. Try again with the same values.")
            return false
        }
        await refreshAfterCommit()
        return true
    }

    func perform(_ action: PilotDataAction) async -> Bool {
        guard !isLoading, !isSaving else { return false }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do { try await storage.perform(action) } catch {
            await refreshAfterCommit()
            self.error = message(error, fallback: "Pulse could not confirm the requested change.")
            return false
        }
        await refreshAfterCommit()
        return true
    }

    private func refreshAfterCommit() async {
        do { state = try await storage.state() } catch {
            state = nil
            self.error = message(
                error, fallback: "The change was saved. Reload to view the current data.")
        }
    }

    private func message(_ error: Error, fallback: String) -> String {
        (error as? WorkoutError)?.message ?? fallback
    }
}
