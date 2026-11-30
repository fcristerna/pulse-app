import Combine
import CryptoKit
import Foundation

private enum BodyProgressSample {
    static let timeZone = "America/Mazatlan"
    static let fromDay = "2035-01-01"
    static let throughDay = "2035-02-22"
    static let recordedAt = "2035-02-22T23:59:59-07:00"
}

@MainActor
final class BodyProgressModel: ObservableObject {
    @Published private(set) var records: [BodyWeightRevision] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var needsReload = false
    @Published private(set) var error: String?

    @Published var displayUnit: BodyWeightUnit {
        didSet {
            UserDefaults.standard.set(displayUnit.rawValue, forKey: preferenceKey)
        }
    }

    var latest: BodyWeightRevision? { records.last }

    let timeZone = BodyProgressSample.timeZone
    let referenceDate: Date
    let minimumDate: Date

    private let preferenceKey: String
    private let database: BodyProgressDatabase
    private let beforeRefreshAfterCommit: @MainActor () throws -> Void

    init(
        file: URL?, seedExample: Bool, preferenceKey: String,
        beforeRefreshAfterCommit: @escaping @MainActor () throws -> Void = {}
    ) {
        self.preferenceKey = preferenceKey
        database = BodyProgressDatabase(file: file, seedExample: seedExample)
        self.beforeRefreshAfterCommit = beforeRefreshAfterCommit

        let iso = ISO8601DateFormatter()
        referenceDate = iso.date(from: "2035-02-22T08:00:00-07:00")!
        minimumDate = iso.date(from: BodyProgressSample.fromDay + "T00:00:00-07:00")!

        let savedUnit = UserDefaults.standard.string(forKey: preferenceKey)
        displayUnit = savedUnit.flatMap(BodyWeightUnit.init(rawValue:)) ?? .kg
    }

    // Assistant reads only an already-open source. No initialization, seeding or mutation.
    func assistantSnapshot(fromDay: String, throughDay: String) async throws -> BodyWeightSnapshot {
        guard !isLoading, !isSaving, !needsReload else {
            throw WorkoutError(
                "assistant-body-unavailable", "Reload Body Progress before reading its saved facts."
            )
        }
        return try await database.readAssistantRecords(fromDay: fromDay, throughDay: throughDay)
    }

    func load() async {
        guard !isLoading, !isSaving else { return }
        isLoading = true
        defer { isLoading = false }

        error = nil
        do {
            records = try await database.readRecords()
            needsReload = false
        } catch {
            records = []
            needsReload = true
            self.error = "Could not load measurements. \(message(for: error))"
        }
    }

    func save(
        measurementID: String,
        value: String,
        unit: BodyWeightUnit,
        measuredAt: Date,
        prior: BodyWeightRevision?
    ) async -> Bool {
        await performChange(success: "Measurement saved.", failure: "Could not save measurement.") {
            if let prior, !prior.entry.measurementID.utf8.elementsEqual(measurementID.utf8) {
                throw WorkoutError(
                    "body-measurement-mismatch",
                    "The selected revision belongs to a different measurement.")
            }

            let zoneName = prior?.entry.timeZone ?? timeZone
            guard let zone = TimeZone(identifier: zoneName) else {
                throw WorkoutError("body-date-zone", "Pulse could not find the selected time zone.")
            }
            guard measuredAt.timeIntervalSince1970.isFinite,
                measuredAt >= minimumDate,
                measuredAt <= (try EvidenceInstant(BodyProgressSample.recordedAt)).date
            else {
                throw WorkoutError("body-measured-time", "Choose a time in the sample history.")
            }

            let timestamp: String
            let day: String
            if let entry = prior?.entry, try EvidenceInstant(entry.measuredAt).date == measuredAt {
                timestamp = entry.measuredAt
                day = entry.measuredDay
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = zone
                formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
                timestamp = formatter.string(from: measuredAt)
                formatter.dateFormat = "yyyy-MM-dd"
                day = formatter.string(from: measuredAt)
            }

            let entry = try BodyWeightEntry(
                measurementID: measurementID,
                measuredAt: timestamp,
                measuredDay: day,
                timeZone: zoneName,
                value: value.trimmingCharacters(in: .whitespacesAndNewlines),
                unit: unit,
                resolution: prior?.entry.unit == unit ? prior?.entry.resolution : nil,
                device: prior?.entry.device,
                context: prior?.entry.context
            )

            if let prior {
                try await database.apply(.correct(entry: entry, expectedRevision: prior.revision))
            } else {
                try await database.apply(.record(entry: entry))
            }
        }
    }

    func void(_ revision: BodyWeightRevision) async -> Bool {
        await performChange(
            success: "Measurement removed.", failure: "Could not remove measurement."
        ) {
            try await database.apply(
                .void(
                    measurementID: revision.entry.measurementID,
                    expectedRevision: revision.revision
                ))
        }
    }

    func clearError() {
        if !needsReload { error = nil }
    }

    func displayValue(for revision: BodyWeightRevision) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        let kilograms = NSDecimalNumber(string: revision.entry.kilograms, locale: locale)
            .decimalValue
        let kilogramsPerPound = Decimal(45_359_237) / Decimal(100_000_000)
        var value: Decimal
        if revision.entry.unit == displayUnit {
            value = NSDecimalNumber(string: revision.entry.value, locale: locale).decimalValue
        } else {
            value = displayUnit == .kg ? kilograms : kilograms / kilogramsPerPound
        }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return NSDecimalString(&rounded, locale)
    }

    private func performChange(
        success: String,
        failure: String,
        _ change: @MainActor () async throws -> Void
    ) async -> Bool {
        guard !isLoading, !isSaving, !needsReload else { return false }
        isSaving = true
        defer { isSaving = false }

        error = nil
        do {
            try await change()
        } catch {
            self.error = "\(failure) \(message(for: error))"
            return false
        }

        do {
            try beforeRefreshAfterCommit()
            records = try await database.readRecords()
        } catch {
            records = []
            needsReload = true
            self.error =
                "\(success) Could not refresh the list. Reload to see the change. \(message(for: error))"
        }
        return true
    }

    private func message(for error: any Error) -> String {
        (error as? WorkoutError)?.message ?? "The local store did not respond."
    }
}

private enum BodyProgressIntent: Encodable, Sendable {
    case record(entry: BodyWeightEntry)
    case correct(entry: BodyWeightEntry, expectedRevision: Int)
    case void(measurementID: String, expectedRevision: Int)

    func command() throws -> BodyWeightCommand {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let digest = SHA256.hash(data: try encoder.encode(self))
        let actionID = digest.map { String(format: "%02x", $0) }.joined()

        switch self {
        case .record(let entry):
            return try .record(actionID: actionID, entry: entry)
        case .correct(let entry, let revision):
            return try .correct(
                actionID: actionID,
                measurementID: entry.measurementID,
                expectedRevision: revision,
                entry: entry
            )
        case .void(let measurementID, let revision):
            return try .void(
                actionID: actionID,
                measurementID: measurementID,
                expectedRevision: revision
            )
        }
    }
}

private actor BodyProgressDatabase {
    private let file: URL?
    private let seedExample: Bool
    private var store: BodyWeightStore?

    init(file: URL?, seedExample: Bool) {
        self.file = file
        self.seedExample = seedExample
    }

    func readRecords() throws -> [BodyWeightRevision] {
        try openedStore().snapshot(
            fromDay: BodyProgressSample.fromDay,
            throughDay: BodyProgressSample.throughDay,
            asOf: nil,
            asOfSequence: nil
        ).records
    }

    func readAssistantRecords(fromDay: String, throughDay: String) throws -> BodyWeightSnapshot {
        if let store { return try store.snapshot(fromDay: fromDay, throughDay: throughDay) }
        guard let file else {
            throw WorkoutError(
                "assistant-body-unavailable", "The measurement file location is unavailable.")
        }
        switch try BodyWeightExistingReader.read(
            file: file, fromDay: fromDay, throughDay: throughDay)
        {
        case .absent:
            throw WorkoutError("body-weight-file-absent", "No saved weight file exists yet.")
        case .snapshot(let snapshot): return snapshot
        }
    }

    func apply(_ intent: BodyProgressIntent) throws {
        let database = try openedStore()
        _ = try database.apply(intent.command(), recordedAt: BodyProgressSample.recordedAt)
    }

    private func openedStore() throws -> BodyWeightStore {
        if let store { return store }
        guard let file, file.isFileURL else {
            throw WorkoutError("body-storage", "Pulse could not open a local measurement file.")
        }

        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let database = try BodyWeightStore(file: file)
        if seedExample {
            try seed(database)
        }
        store = database
        return database
    }

    private func seed(_ database: BodyWeightStore) throws {
        let samples: [(id: String, timestamp: String, value: String, unit: BodyWeightUnit)] = [
            ("sample-body-feb08", "2035-02-08T07:10:00-07:00", "82.6", .kg),
            ("sample-body-feb15", "2035-02-15T07:05:00-07:00", "181.4", .lb),
            ("sample-body-feb21", "2035-02-21T07:15:00-07:00", "81.9", .kg),
        ]

        for sample in samples {
            let entry = try BodyWeightEntry(
                measurementID: sample.id,
                measuredAt: sample.timestamp,
                measuredDay: String(sample.timestamp.prefix(10)),
                timeZone: BodyProgressSample.timeZone,
                value: sample.value,
                unit: sample.unit
            )
            let command = try BodyProgressIntent.record(entry: entry).command()
            _ = try database.apply(command, recordedAt: sample.timestamp)
        }
    }
}
