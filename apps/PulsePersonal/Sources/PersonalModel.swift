import Foundation
import SwiftUI

// The app model shared by Pulse Personal on the iPhone and Pulse for Mac. On the Mac it opens a
// working copy of the replica and never reads Apple Health or writes anything back.

enum PersonalRoute: Identifiable {
    case workout(WorkoutHistoryEntry?, plan: TrainingPlanItem? = nil), weight, morning(
        SleepEnergyRevision?)
    var id: String {
        switch self {
        case .workout(let previous, let plan):
            "workout-" + (previous?.id ?? plan?.session.id ?? "new")
        case .weight: "weight"
        case .morning(let previous): "morning-" + (previous?.entry.morningDay ?? "new")
        }
    }
}

/// A verified working copy of the iPhone stores, opened by Pulse for Mac.
struct PersonalCopy: Sendable {
    /// The folder that holds `PulsePersonal/` with every store.
    let root: URL
    let namespace: String
    let timeZone: String
    /// When the iPhone made the snapshot.
    let createdAt: Date
    /// When this Mac took it.
    let copiedAt: Date
    let app: String
    let generation: Int
}

@MainActor
final class PersonalModel: ObservableObject {
    private(set) var journal: PersonalJournal?
    /// Set on the Mac: the model reads this copy and never syncs, exports or edits.
    let copy: PersonalCopy?
    var readOnly: Bool { copy != nil }

    init(copy: PersonalCopy? = nil) {
        self.copy = copy
    }
    // Apple Health
    @Published var health: [HealthFeedStatus] = []
    @Published var healthQueue: [WorkoutHistoryEntry] = []
    @Published var healthOlderCount = 0
    @Published var healthDuplicates: [(imported: WorkoutHistoryEntry, entry: String)] = []
    @Published var healthSyncing = false
    @Published var healthConnected = false
    @Published var healthMessage: String?
    @Published var trends: TrendsDashboard?
    /// Every Health metric as daily values. Rebuilt after a sync and when the day changes.
    @Published var board: MetricBoard?
    /// Apple Health has types the owner has not answered yet, such as the metrics added in 0.5.0.
    @Published var healthNeedsAccess = false
    @Published var favorites: [String] = PersonalModel.storedFavorites()
    private var metricEngine: HealthMetricEngine?
    private(set) var healthSourceLabel = "Apple Health"
    private(set) var healthNamespace = PersonalModel.liveNamespace
    private static var liveNamespace: String {
        #if os(iOS)
            HealthKitChangeSource.liveNamespace
        #else
            ""
        #endif
    }
    private var healthSource: (any HealthChangeSource)?
    private var healthEngine: HealthSyncEngine?
    private var lastHealthSync: Date?
    static let healthConnectedKey = "personal.health.connected"
    let signingExpiry = SigningInfo.profileExpiry()
    var healthAvailable: Bool { healthEngine != nil }
    @Published var current: PersonalWeek?
    @Published var previous: PersonalWeek?
    @Published var history: [WorkoutHistoryEntry] = []
    @Published var hasMore = false
    private let pageSize = 50
    @Published var day = ""
    @Published var zone = ""
    @Published var error: String?
    // Copy to my Mac. Off until the owner turns it on in Data health.
    @Published private(set) var replicaEnabled = UserDefaults.standard.bool(
        forKey: PersonalModel.replicaEnabledKey)
    @Published private(set) var replicaLast: ReplicaManifest?
    @Published private(set) var replicaProblem: String?
    private var replicaBusy = false
    private var replicaAgain = false
    static let replicaEnabledKey = "personal.replica.enabled"
    static let replicaInstallKey = "personal.replica.install"

    func loadMore() {
        guard let journal, hasMore else { return }
        do {
            let page = try journal.history(limit: pageSize, offset: history.count)
            let existing = Set(history.map(\.id))
            history.append(contentsOf: page.filter { !existing.contains($0.id) })
            hasMore = page.count == pageSize
        } catch { self.error = personalMessage(error) }
    }

    func refresh(resetHistory: Bool = false) {
        do {
            if journal == nil, let copy {
                var clock: @Sendable () -> Date = Date.init
                #if DEBUG
                    if let fixed = ProcessInfo.processInfo.environment["PULSE_PERSONAL_NOW"]
                        .flatMap({ ISO8601DateFormatter().date(from: $0) })
                    {
                        clock = { fixed }
                    }
                #endif
                let zone = TimeZone(identifier: copy.timeZone) ?? .current
                journal = try PersonalJournal(root: copy.root, now: clock, zone: { zone })
            } else if journal == nil {
                let root = try FileManager.default.url(
                    for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true)
                #if DEBUG && targetEnvironment(simulator)
                    let env = ProcessInfo.processInfo.environment
                    let fixed = env["PULSE_PERSONAL_NOW"].flatMap {
                        ISO8601DateFormatter().date(from: $0)
                    }
                    let fixedZone = env["PULSE_PERSONAL_TIME_ZONE"].flatMap(
                        TimeZone.init(identifier:))
                    journal = try PersonalJournal(
                        root: root, now: { fixed ?? Date() }, zone: { fixedZone ?? .current })
                #else
                    journal = try PersonalJournal(root: root)
                #endif
            }
            guard let journal else { return }
            prepareHealth(journal)
            health = try journal.healthStatus(namespace: healthNamespace)
            healthQueue = try journal.healthReviewQueue()
            healthOlderCount = try journal.olderHealthReviewCount()
            healthDuplicates = try journal.healthDuplicates()
            trends = try journal.trends(namespace: healthNamespace)
            if board == nil || board?.today != journal.day(journal.now())
                || board?.timeZone != PersonalJournal.storedZoneID(journal.zone())
            {
                reloadBoard()
            }
            let now = journal.now()
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = journal.zone()
            guard let last = calendar.date(byAdding: .day, value: -7, to: now) else { return }
            let thisWeek = try journal.week(containing: now)
            let lastWeek = try journal.week(containing: last)
            let requested = resetHistory ? pageSize : max(pageSize, history.count)
            var all = try journal.history(limit: pageSize, offset: 0)
            var more = all.count == pageSize
            while more && all.count < requested {
                let next = try journal.history(limit: pageSize, offset: all.count)
                all += next
                more = next.count == pageSize
            }
            hasMore = more
            current = thisWeek
            previous = lastWeek
            history = all
            day = journal.day(now)
            zone = calendar.timeZone.identifier
            error = nil
            if copy == nil, replicaEnabled, !healthSyncing {
                exportReplica()
            } else if copy == nil, !replicaEnabled, !replicaBusy, let root = replicaRoot,
                (try? ReplicaExport.manifest(in: root))?.enabled == true
            {
                removeReplica()  // a removal that failed earlier
            }
        } catch { self.error = personalMessage(error) }
    }

    private var replicaRoot: URL? {
        journal?.directory.deletingLastPathComponent().appendingPathComponent(
            ReplicaExport.folderName, isDirectory: true)
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        return
            "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    private var replicaInstall: String {
        if let known = UserDefaults.standard.string(forKey: Self.replicaInstallKey) { return known }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: Self.replicaInstallKey)
        return made
    }

    /// Copy to my Mac. Turning it off removes every snapshot from this iPhone; the Mac removes its copy at its next check.
    /// A snapshot still being written when it goes off is removed as soon as it is done, so off always wins.
    func setReplica(_ on: Bool) {
        replicaEnabled = on
        UserDefaults.standard.set(on, forKey: Self.replicaEnabledKey)
        replicaProblem = nil
        if on {
            exportReplica(force: true)
        } else if !replicaBusy {
            removeReplica()
        }
    }

    private func removeReplica() {
        replicaAgain = false
        guard let root = replicaRoot, let journal else { return }
        do {
            replicaLast = try ReplicaExport.disable(
                root: root, install: replicaInstall, app: appVersion, namespace: healthNamespace,
                timeZone: PersonalJournal.storedZoneID(journal.zone()), now: journal.now())
        } catch {
            replicaProblem = "Pulse couldn’t remove the copy for your Mac. It will try again."
        }
    }

    /// Writes a snapshot in the background when a store changed. One runs at a time; a change during it runs one more.
    private func exportReplica(force: Bool = false) {
        guard let journal, let root = replicaRoot else { return }
        if replicaBusy { replicaAgain = true; return }
        replicaBusy = true
        let stores = journal.directory, install = replicaInstall, app = appVersion,
            namespace = healthNamespace
        let zoneID = PersonalJournal.storedZoneID(journal.zone()), now = journal.now()
        Task {
            let outcome = await Task.detached(priority: .utility) {
                Result {
                    try ReplicaExport.export(
                        stores: stores, names: PersonalJournal.storeNames, to: root,
                        install: install,
                        app: app, namespace: namespace, timeZone: zoneID, now: now, force: force)
                }
            }.value
            replicaBusy = false
            guard replicaEnabled else { removeReplica(); return }
            switch outcome {
            case .success(.written(let manifest)): replicaLast = manifest; replicaProblem = nil
            case .success(.unchanged):
                if replicaLast == nil { replicaLast = try? ReplicaExport.manifest(in: root) }
            case .failure:
                replicaProblem =
                    "The last copy for your Mac couldn’t be prepared. Pulse will try again."
            }
            if replicaAgain { replicaAgain = false; exportReplica() }
        }
    }

    private func reloadBoard() {
        guard let journal, metricEngine != nil || copy != nil else { return }
        do { board = try journal.metricBoard(namespace: healthNamespace) } catch {
            self.error = personalMessage(error)
        }
    }

    static let favoritesKey = "personal.metrics.favorites"
    static let defaultFavorites = [
        "sleep.asleep", "heart.resting", "heart.variability", "day.steps",
    ]

    static func storedFavorites() -> [String] {
        let known = Set(HealthMetricCatalog.all.map(\.id))
        return (UserDefaults.standard.stringArray(forKey: favoritesKey) ?? defaultFavorites).filter(
            known.contains)
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if let index = favorites.firstIndex(of: id) {
            favorites.remove(at: index)
        } else {
            favorites.append(id)
        }
        UserDefaults.standard.set(favorites, forKey: Self.favoritesKey)
    }

    func moveFavorites(from offsets: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: offsets, toOffset: destination)
        UserDefaults.standard.set(favorites, forKey: Self.favoritesKey)
    }

    /// Chooses the Health reader once. Simulator journeys can use the generated reader; every other
    /// build reads Apple Health after the owner connects it.
    private func prepareHealth(_ journal: PersonalJournal) {
        guard healthEngine == nil else { return }
        if let copy {
            healthNamespace = copy.namespace
            healthConnected = true
            healthSourceLabel = "Copy from iPhone"
            return
        }
        var source: (any HealthChangeSource)?
        var metrics: (any HealthMetricSource)?
        #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["PULSE_PERSONAL_HEALTH"] == "synthetic" {
                metrics = SyntheticMetrics()
                let seed =
                    (try? SyntheticHealthChanges.sampleHistory(
                        endingAt: journal.now(), zone: journal.zone())) ?? []
                let twin = ProcessInfo.processInfo.environment["PULSE_PERSONAL_TWO_APPS"] == "1"
                source = SyntheticHealthChanges(
                    initial: seed.filter {
                        twin || $0.key.sourceID != SyntheticHealthChanges.twinID
                    },
                    details: SyntheticHealthChanges.sampleDetails)
                healthSourceLabel = "Generated sample data"
                healthNamespace = SyntheticHealthChanges.syntheticNamespace
                healthConnected = true
                if ProcessInfo.processInfo.environment["PULSE_PERSONAL_SEED"] == "trends" {
                    try? PersonalDemoSeed.seedTrends(journal)
                }
            }
        #endif
        #if os(iOS)
            if source == nil, HealthKitChangeSource.isAvailable {
                source = HealthKitChangeSource()
                metrics = HealthKitMetricSource()
                healthConnected = UserDefaults.standard.bool(forKey: Self.healthConnectedKey)
            }
        #endif
        healthSource = source
        healthEngine = source.map { journal.healthSyncEngine(source: $0) }
        metricEngine = metrics.map { journal.metricEngine(source: $0) }
    }

    /// Opening Pulse syncs at most once a minute; Sync now always runs.
    func syncHealth(_ trigger: HealthSyncTrigger, force: Bool = false) async {
        guard let healthEngine, healthConnected, !healthSyncing else { return }
        if !force, let lastHealthSync, Date().timeIntervalSince(lastHealthSync) < 60 { return }
        healthSyncing = true
        #if os(iOS)
            if let reader = healthSource as? HealthKitChangeSource {
                healthNeedsAccess = await reader.authorizationNeeded()
            }
        #endif
        // A long first history takes several runs. Each one is saved, so stopping here loses nothing.
        for _ in 0..<40 {
            let unfinished = await healthEngine.sync(trigger: trigger).filter(\.incomplete)
            if unfinished.isEmpty { break }
            refresh()
        }
        // Daily metrics and sleep after workouts, then heart rate for the workouts just read.
        if let metricEngine, let journal {
            _ = await metricEngine.sync(trigger: trigger)
            if let workouts = try? journal.heartWorkouts(namespace: healthNamespace) {
                _ = await metricEngine.syncWorkoutHeart(workouts)
            }
            reloadBoard()
        }
        lastHealthSync = Date()
        healthSyncing = false
        refresh()
    }

    func connectHealth() async {
        healthMessage = nil
        #if os(iOS)
            if let reader = healthSource as? HealthKitChangeSource {
                do { try await reader.requestAuthorization() } catch {
                    healthMessage = "Pulse couldn’t ask for Apple Health access. Try again."
                    return
                }
            }
        #endif
        UserDefaults.standard.set(true, forKey: Self.healthConnectedKey)
        healthConnected = true
        healthNeedsAccess = false
        await syncHealth(.manual, force: true)
    }
}

func personalMessage(_ error: Error) -> String {
    (error as? WorkoutError)?.message ?? (error as? TrainingPlannerError)?.message
        ?? error.localizedDescription
}

func personalInstant(_ text: String) -> Date? {
    (try? EvidenceInstant(text))?.date
}

func activityName(_ activity: WorkoutActivity) -> String {
    activity == .stairStepper ? "Stair stepper" : activity.rawValue.capitalized
}
