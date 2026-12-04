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
    /// Daily Health metrics, sleep nights and workout heart rate. A cache rebuilt from Apple Health.
    let metrics: HealthMetricStore
    private let weight: BodyWeightStore
    private let diary: SleepEnergyStore
    /// The folder that holds every store.
    let directory: URL
    /// Every store file, in the order the Mac replica lists them.
    static let storeNames = [
        "workouts.sqlite", "weight.sqlite", "morning.sqlite", "availability.sqlite",
        "classes.sqlite",
        "health-sync.sqlite", "metrics.sqlite",
    ]

    init(
        root: URL, now: @escaping () -> Date = Date.init,
        zone: @escaping () -> TimeZone = { .current }
    ) throws {
        self.now = now
        self.zone = zone
        do {
            guard root.isFileURL else { throw Self.storageError }
            let directory = root.appendingPathComponent("PulsePersonal", isDirectory: true)
            self.directory = directory
            try Self.prepare(directory)
            training = try WorkoutStore(file: directory.appendingPathComponent("workouts.sqlite"))
            availability = try ManualAvailabilityStore(
                file: directory.appendingPathComponent("availability.sqlite"), profileID: "personal"
            )
            classes = try PersonalClassStore(
                file: directory.appendingPathComponent("classes.sqlite"))
            healthSync = try HealthSyncStateStore(
                file: directory.appendingPathComponent("health-sync.sqlite"))
            metrics = try HealthMetricStore(
                file: directory.appendingPathComponent("metrics.sqlite"))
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
        for name in storeNames {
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
        let hidden = try Set(activeDuplicates().keys)
        guard !hidden.isEmpty else { return try training.log(limit: limit, offset: offset).history }
        // Offsets count visible rows, so paging stays exact when combined copies are left out.
        var visible: [WorkoutHistoryEntry] = []
        var start = 0
        while visible.count < offset + limit {
            let page = try training.log(limit: 200, offset: start).history
            visible += page.filter { !hidden.contains($0.id) }
            if page.count < 200 { break }
            start += 200
        }
        return Array(visible.dropFirst(offset).prefix(limit))
    }

    /// Copies hidden behind a main workout. A decision stops applying when its main workout is gone,
    /// so deleting one recording in Health never hides both.
    func activeDuplicates() throws -> [String: String] {
        let decisions = try healthSync.duplicateDecisions()
        return try decisions.filter { try training.sessionIsVisible($0.value) }
    }

    /// Workouts read from Apple Health that wait for review. They stay out of History and Week until
    /// confirmed. Workouts the owner marked as duplicates of an existing entry are left out.
    /// Only the last 30 local days are asked about (decided on December 2, 2026). Older ones wait apart.
    func healthReviewQueue() throws -> [WorkoutHistoryEntry] {
        let cutoff = try reviewCutoff()
        let hidden = try activeDuplicates()
        return try logPages(until: cutoff).inbox.filter { entry in
            guard hidden[entry.id] == nil else { return false }
            return try EvidenceInstant(entry.revision.startedAt).date >= cutoff
        }
    }

    static let reviewDays = 30

    private func reviewCutoff() throws -> Date {
        let today = SleepEnergyCalendar.dayString(now(), zone: zone())
        return try SleepEnergyCalendar.start(
            of: SleepEnergyCalendar.nextDay(today, adding: -Self.reviewDays),
            timeZone: Self.storedZoneID(zone())
        ).date
    }

    /// Workouts from before the review window, newest first. They never count until the owner confirms them.
    func olderHealthReviews(limit: Int) throws -> [WorkoutHistoryEntry] {
        let cutoff = try reviewCutoff()
        let hidden = try activeDuplicates()
        var found: [WorkoutHistoryEntry] = []
        var start = 0
        while found.count < limit {
            let page = try training.log(limit: 200, offset: start).inbox
            found += try page.filter {
                try hidden[$0.id] == nil && EvidenceInstant($0.revision.startedAt).date < cutoff
            }
            if page.count < 200 { break }
            start += 200
        }
        return Array(found.prefix(limit))
    }

    func olderHealthReviewCount() throws -> Int {
        let hidden = try activeDuplicates()
        return try training.waitingSessionIDs(before: EvidenceInstant(date: reviewCutoff())).filter
        { hidden[$0] == nil }.count
    }

    /// History and review entries that started at or after `date`, plus the rest of their last page.
    func logPages(until date: Date) throws -> WorkoutLog {
        var history: [WorkoutHistoryEntry] = [], inbox: [WorkoutHistoryEntry] = []
        var start = 0
        func reaches(_ page: [WorkoutHistoryEntry]) throws -> Bool {
            guard page.count == 200, let last = page.last else { return true }
            return try EvidenceInstant(last.revision.startedAt).date < date
        }
        while true {
            let page = try training.log(limit: 200, offset: start)
            history += page.history; inbox += page.inbox
            if try reaches(page.history) && reaches(page.inbox) {
                return WorkoutLog(history: history, inbox: inbox)
            }
            start += 200
        }
    }

    func healthStatus(namespace: String) throws -> [HealthFeedStatus] {
        try HealthSyncStatus.feeds(
            store: training, state: healthSync, namespace: namespace, now: now())
    }

    @MainActor
    func healthSyncEngine(source: any HealthChangeSource) -> HealthSyncEngine {
        HealthSyncEngine(store: training, state: healthSync, source: source, now: now)
    }

    @MainActor
    func metricEngine(source: any HealthMetricSource) -> HealthMetricEngine {
        HealthMetricEngine(store: metrics, source: source, now: now, zone: zone)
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
        let hidden = try activeDuplicates()
        let workouts = try trainingWeek.workouts.map(\.entry).filter { entry in
            guard entry.revision.phase == .saved, hidden[entry.id] == nil else { return false }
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

extension WorkoutStore {
    /// Workouts waiting for review whose source is still present and that started before an instant.
    func waitingSessionIDs(before instant: EvidenceInstant) throws -> [String] {
        // Stored starts are normalized UTC text; whole seconds compare exactly.
        try database.rows(
            """
            SELECT r.session_id FROM revisions r
            LEFT JOIN workout_evidence_links l ON l.session_id = r.session_id
            LEFT JOIN evidence_tombstones t ON t.object_key = l.object_key
            WHERE r.phase = 'review' AND t.object_key IS NULL AND r.started_at < ?
              AND r.version = (SELECT MAX(h.version) FROM revisions h WHERE h.session_id = r.session_id)
            """, [.text(String(instant.canonical.prefix(19)))]
        ) { try $0.text(0) }
    }

    /// Saved, or waiting for review with its source still present.
    func sessionIsVisible(_ id: String) throws -> Bool {
        try !database.rows(
            """
            SELECT 1 FROM revisions r
            LEFT JOIN workout_evidence_links l ON l.session_id = r.session_id
            LEFT JOIN evidence_tombstones t ON t.object_key = l.object_key
            WHERE r.session_id = ? AND r.version = (SELECT MAX(h.version) FROM revisions h WHERE h.session_id = r.session_id)
              AND NOT (r.phase = 'review' AND t.object_key IS NOT NULL)
            """, [.text(id)], map: { $0.integer(0) }
        ).isEmpty
    }
}
