import Combine
import CryptoKit
import Foundation

private enum SampleSleepWeek {
    static let startDay = "2035-02-19"
    static let currentDay = "2035-02-22"
    static let timeZone = "America/Mazatlan"
    // The sample day can accept estimates for any time in its local date.
    static let recordingTime = "2035-02-22T23:59:59-07:00"
}

private actor PulseDiaryStorage {
    private let file: URL?
    private let seedExample: Bool
    private var store: SleepEnergyStore?
    private var seeded = false

    init(file: URL?, seedExample: Bool) {
        self.file = file
        self.seedExample = seedExample
    }

    func week() throws -> SleepEnergyWeek {
        try ready().week(starting: SampleSleepWeek.startDay)
    }

    func reviewWeek() throws -> SleepEnergyWeek {
        guard let store, !seedExample || seeded else {
            throw WorkoutError(
                "weekly-source-unavailable",
                "Open Sleep & Energy before reviewing the sample diary.")
        }
        return try store.week(starting: SampleSleepWeek.startDay)
    }

    func apply(_ command: SleepEnergyCommand) throws -> SleepEnergyReceipt {
        try ready().apply(command, recordedAt: SampleSleepWeek.recordingTime)
    }

    private func ready() throws -> SleepEnergyStore {
        if store == nil {
            guard let file, file.isFileURL else {
                throw WorkoutError(
                    "storage-location", "A local Application Support folder is unavailable.")
            }
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            store = try SleepEnergyStore(file: file)
        }
        guard let store else {
            throw WorkoutError("storage-error", "The local diary could not be opened.")
        }
        if seedExample && !seeded {
            try seed(store)
            seeded = true
        }
        return store
    }

    private func seed(_ store: SleepEnergyStore) throws {
        let monday = try SleepEnergyEntry(
            morningDay: "2035-02-19", timeZone: SampleSleepWeek.timeZone,
            energy: 3, estimatedBedtime: "2035-02-18T22:45:00-07:00",
            estimatedWakeTime: "2035-02-19T06:50:00-07:00")
        let wednesday = try SleepEnergyEntry(
            morningDay: "2035-02-21", timeZone: SampleSleepWeek.timeZone,
            energy: 2, estimatedWakeTime: "2035-02-21T07:05:00-07:00")
        _ = try store.apply(
            .record(actionID: "pulse-demo.diary.seed.monday.v1", entry: monday),
            recordedAt: "2035-02-19T07:50:00-07:00")
        _ = try store.apply(
            .record(actionID: "pulse-demo.diary.seed.wednesday.v1", entry: wednesday),
            recordedAt: "2035-02-21T07:45:00-07:00")
    }
}

@MainActor
protocol DiaryEditingModel: ObservableObject {
    var timeZone: String { get }
    var isSaving: Bool { get }
    var error: String? { get }
    func save(day: String, energy: Int, bedtime: String?, wake: String?, expectedVersion: Int?)
        async -> Bool
}

enum DiaryActions {
    static func command(entry: SleepEnergyEntry, revision: Int?, prefix: String) throws
        -> SleepEnergyCommand
    {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(Identity(entry: entry, expectedRevision: revision))
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let id = prefix + hash
        if let revision {
            return try .correct(
                actionID: id, morningDay: entry.morningDay, expectedRevision: revision, entry: entry
            )
        }
        return try .record(actionID: id, entry: entry)
    }

    private struct Identity: Encodable {
        let entry: SleepEnergyEntry
        let expectedRevision: Int?
    }
}

@MainActor
final class SleepEnergyLogModel: DiaryEditingModel {
    @Published private(set) var snapshot: SleepEnergyWeek?
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var error: String?

    let currentDay = SampleSleepWeek.currentDay
    let timeZone = SampleSleepWeek.timeZone
    let weekStart = SampleSleepWeek.startDay

    private let storage: PulseDiaryStorage

    convenience init() {
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?
        .appendingPathComponent("PulseDemo", isDirectory: true)
        self.init(
            file: directory?.appendingPathComponent("sleep-energy.sqlite", isDirectory: false))
    }

    init(file: URL?, seedExample: Bool = true) {
        storage = PulseDiaryStorage(file: file, seedExample: seedExample)
    }

    func load() async {
        guard !isLoading, !isSaving else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do { snapshot = try await storage.week() } catch {
            self.error = message(error, fallback: "The diary could not load. Try again.")
        }
    }

    func reviewWeek() async throws -> SleepEnergyWeek {
        try await storage.reviewWeek()
    }

    func save(day: String, energy: Int, bedtime: String?, wake: String?, expectedVersion: Int?)
        async -> Bool
    {
        guard !isLoading, !isSaving else { return false }
        isSaving = true
        error = nil
        defer { isSaving = false }

        do {
            guard (weekStart...currentDay).contains(day) else {
                throw WorkoutError(
                    "invalid-diary-day", "Choose a morning in the current sample week.")
            }
            let entry = try SleepEnergyEntry(
                morningDay: day, timeZone: timeZone, energy: energy,
                estimatedBedtime: bedtime, estimatedWakeTime: wake)
            let command = try DiaryActions.command(
                entry: entry, revision: expectedVersion,
                prefix: "pulse-demo.diary.action.")
            _ = try await storage.apply(command)
        } catch {
            self.error = message(
                error,
                fallback: "Pulse could not confirm the check-in. Try again with the same values.")
            return false
        }

        do { snapshot = try await storage.week() } catch {
            self.error = "Saved. Reload the diary to see the latest check-in."
        }
        return true
    }

    private func message(_ error: Error, fallback: String) -> String {
        (error as? WorkoutError)?.message ?? fallback
    }
}
