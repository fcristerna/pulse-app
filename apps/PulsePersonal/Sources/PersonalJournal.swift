import Darwin
import Foundation

struct PersonalWeek {
    let window: WeeklyReviewWindow
    let plans: [TrainingPlanItem]
    let workouts: [WorkoutHistoryEntry]
    let weights: [BodyWeightRevision]
    let mornings: [SleepEnergyRevision]
}

/// The app's serial owner opens only its own directory. Each domain commits independently.
final class PersonalJournal {
    let now: () -> Date
    let zone: () -> TimeZone
    let training: WorkoutStore
    let availability: ManualAvailabilityStore
    let classes: PersonalClassStore
    /// Reader anchors and the sync run log. Health evidence itself lives in the workout store.
    let healthSync: HealthSyncStateStore
    private let weight: BodyWeightStore
    private let diary: SleepEnergyStore

    init(
        root: URL, now: @escaping () -> Date = Date.init,
        zone: @escaping () -> TimeZone = { .current }
    ) throws {
        self.now = now
        self.zone = zone
        do {
            guard root.isFileURL else { throw Self.storageError }
            let directory = root.appendingPathComponent("PulsePersonal", isDirectory: true)
            try Self.prepare(directory)
            training = try WorkoutStore(file: directory.appendingPathComponent("workouts.sqlite"))
            availability = try ManualAvailabilityStore(
                file: directory.appendingPathComponent("availability.sqlite"), profileID: "personal"
            )
            classes = try PersonalClassStore(
                file: directory.appendingPathComponent("classes.sqlite"))
            healthSync = try HealthSyncStateStore(
                file: directory.appendingPathComponent("health-sync.sqlite"))
            weight = try BodyWeightStore(file: directory.appendingPathComponent("weight.sqlite"))
            diary = try SleepEnergyStore(file: directory.appendingPathComponent("morning.sqlite"))
        } catch {
            throw Self.storageError
        }
    }

    private static var storageError: WorkoutError {
        WorkoutError(
            "personal-storage-unavailable",
            "Your personal journal could not be opened on this device.")
    }

    private static func prepare(_ directory: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var metadata = stat()
        guard lstat(directory.path, &metadata) == 0,
            (metadata.st_mode & S_IFMT) == S_IFDIR
        else { throw storageError }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
            var folder = directory
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try folder.setResourceValues(resources)
            #if !targetEnvironment(simulator)
                attributes[.protectionKey] = FileProtectionType.complete
            #endif
        #endif
        try manager.setAttributes(attributes, ofItemAtPath: directory.path)
        for name in [
            "workouts.sqlite", "weight.sqlite", "morning.sqlite", "availability.sqlite",
            "classes.sqlite",
            "health-sync.sqlite",
        ] {
            for suffix in ["", "-journal", "-shm", "-wal"] {
                let path = directory.appendingPathComponent(name + suffix).path
                if lstat(path, &metadata) == 0 {
                    guard (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_nlink == 1 else {
                        throw storageError
                    }
                    #if os(iOS) && !targetEnvironment(simulator)
                        try manager.setAttributes(
                            [.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
                    #endif
                } else if errno != ENOENT {
                    throw storageError
                }
            }
        }
    }

    func history(limit: Int = 50, offset: Int = 0) throws -> [WorkoutHistoryEntry] {
        try training.log(limit: limit, offset: offset).history
    }

    /// Workouts read from Apple Health that wait for review. They stay out of History and Week until
    /// confirmed. Workouts the owner marked as duplicates of an existing entry are left out.
    func healthReviewQueue(limit: Int = 50) throws -> [WorkoutHistoryEntry] {
        let duplicates = try healthSync.duplicateDecisions()
        return try training.log(limit: limit).inbox.filter { duplicates[$0.id] == nil }
    }

    func healthStatus(namespace: String) throws -> [HealthFeedStatus] {
        try HealthSyncStatus.feeds(
            store: training, state: healthSync, namespace: namespace, now: now())
    }

    @MainActor
    func healthSyncEngine(source: any HealthChangeSource) -> HealthSyncEngine {
        HealthSyncEngine(store: training, state: healthSync, source: source, now: now)
    }

    /// Foundation can retain the tzdb spelling for UTC even when its list of named zones omits that alias.
    static func storedZoneID(_ timeZone: TimeZone) -> String {
        switch timeZone.identifier {
        case "Etc/UTC", "Etc/UCT", "Etc/GMT", "Etc/Universal", "Etc/Zulu", "UCT", "Universal",
            "Zulu":
            "UTC"
        default: timeZone.identifier
        }
    }

    func day(_ date: Date) -> String { SleepEnergyCalendar.dayString(date, zone: zone()) }

    func localTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone()
        return formatter.string(from: date)
    }

    @discardableResult
    func apply(_ command: WorkoutCommand) throws -> WorkoutReceipt {
        try training.database.transaction {
            try training.applyWithinTransaction(command, recordedAt: now().timeIntervalSince1970)
        }
    }

    @discardableResult
    func apply(_ command: BodyWeightCommand) throws -> BodyWeightReceipt {
        try weight.apply(command, recordedAt: now())
    }

    @discardableResult
    func apply(_ command: SleepEnergyCommand) throws -> SleepEnergyReceipt {
        try diary.apply(command, recordedAt: now())
    }

    /// Morning check-ins whose morning day falls in the inclusive range, oldest first.
    func mornings(fromDay first: String, throughDay last: String) throws -> [SleepEnergyRevision] {
        var result: [SleepEnergyRevision] = []
        var start = first
        while start <= last {
            result += try diary.week(starting: start).rows.compactMap(\.record)
                .filter { $0.entry.morningDay >= first && $0.entry.morningDay <= last }
            start = try SleepEnergyCalendar.nextDay(start, adding: 7)
        }
        return result.sorted { $0.entry.morningDay < $1.entry.morningDay }
    }

    /// Weeks begin on Monday. Workouts use physical starts in the review timezone.
    /// Owner-reported mornings and scale readings retain their recorded civil day.
    func week(containing date: Date) throws -> PersonalWeek {
        let timeZone = zone()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let weekday = calendar.component(.weekday, from: date)
        let selectedDay = SleepEnergyCalendar.dayString(date, zone: timeZone)
        let monday = try SleepEnergyCalendar.nextDay(selectedDay, adding: -((weekday + 5) % 7))
        let sunday = try SleepEnergyCalendar.nextDay(monday, adding: 6)
        let captured = now()
        let today = SleepEnergyCalendar.dayString(captured, zone: timeZone)
        let window = try WeeklyReviewWindow(
            startDay: monday, throughDay: max(monday, min(today, sunday)),
            timeZone: Self.storedZoneID(timeZone))
        let trainingWeek = try training.weeklyReviewTraining(in: window, capturedAt: captured)
        guard today >= monday else {
            return PersonalWeek(
                window: window, plans: trainingWeek.plans, workouts: [], weights: [], mornings: [])
        }
        // A clock correction can put an already-saved event later than the current instant.
        // Keep it in history and show it in the summary once its local period has elapsed.
        let cutoff = try EvidenceInstant(date: captured)
        let workouts = try trainingWeek.workouts.map(\.entry).filter { entry in
            guard entry.revision.phase == .saved else { return false }
            return try EvidenceInstant(entry.revision.startedAt) <= cutoff
        }
        let weights = try weight.snapshot(fromDay: monday, throughDay: window.throughDay).records
            .filter { try EvidenceInstant($0.entry.measuredAt) <= cutoff }
        let mornings = try diary.week(starting: monday).rows.compactMap(\.record)
            .filter { $0.entry.morningDay <= window.throughDay }
        return PersonalWeek(
            window: window, plans: trainingWeek.plans, workouts: workouts, weights: weights,
            mornings: mornings)
    }
}
