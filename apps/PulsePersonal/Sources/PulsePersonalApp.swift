import SwiftUI
import UIKit

@main
struct PulsePersonalApp: App {
    var body: some Scene {
        WindowGroup { PersonalHome().tint(PulseTheme.ink).modifier(DebugAppearance()) }
    }
}

/// Simulator-only appearance override for design review screenshots.
private struct DebugAppearance: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG && targetEnvironment(simulator)
            switch ProcessInfo.processInfo.environment["PULSE_PERSONAL_APPEARANCE"] {
            case "dark": content.preferredColorScheme(.dark)
            case "light": content.preferredColorScheme(.light)
            default: content
            }
        #else
            content
        #endif
    }
}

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

@MainActor
final class PersonalModel: ObservableObject {
    private(set) var journal: PersonalJournal?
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
    private(set) var healthNamespace = HealthKitChangeSource.liveNamespace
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
            if journal == nil {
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
        } catch { self.error = personalMessage(error) }
    }

    private func reloadBoard() {
        guard let journal, metricEngine != nil else { return }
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
        if source == nil, HealthKitChangeSource.isAvailable {
            source = HealthKitChangeSource()
            metrics = HealthKitMetricSource()
            healthConnected = UserDefaults.standard.bool(forKey: Self.healthConnectedKey)
        }
        healthSource = source
        healthEngine = source.map { journal.healthSyncEngine(source: $0) }
        metricEngine = metrics.map { journal.metricEngine(source: $0) }
    }

    /// Opening Pulse syncs at most once a minute; Sync now always runs.
    func syncHealth(_ trigger: HealthSyncTrigger, force: Bool = false) async {
        guard let healthEngine, healthConnected, !healthSyncing else { return }
        if !force, let lastHealthSync, Date().timeIntervalSince(lastHealthSync) < 60 { return }
        healthSyncing = true
        if let reader = healthSource as? HealthKitChangeSource {
            healthNeedsAccess = await reader.authorizationNeeded()
        }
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
        if let reader = healthSource as? HealthKitChangeSource {
            do { try await reader.requestAuthorization() } catch {
                healthMessage = "Pulse couldn’t ask for Apple Health access. Try again."
                return
            }
        }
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

private struct PersonalHome: View {
    @StateObject private var model = PersonalModel()
    @Environment(\.scenePhase) private var phase
    @State private var route: PersonalRoute?
    @State private var lastWeek = false
    @State private var todayMetric: String?

    var body: some View {
        TabView {
            page("Today", metric: $todayMetric) { today }
                .tabItem { Label("Today", systemImage: "sun.max") }
            page("Trends") { PersonalTrendsView(model: model) }
                .tabItem { Label("Trends", systemImage: "chart.line.uptrend.xyaxis") }
            page("History") { history }
                .tabItem { Label("History", systemImage: "clock") }
            page("Week") { week }
                .tabItem { Label("Week", systemImage: "calendar") }
        }
        .onAppear {
            model.refresh()
            Task { await model.syncHealth(.appOpen) }
        }
        .modifier(PersonalPrivacyShield())
        .onChange(of: phase) { _, next in
            if next == .active {
                model.refresh()
                Task { await model.syncHealth(.appOpen) }
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: UIApplication.significantTimeChangeNotification)
        ) { _ in model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            model.refresh()
        }
        .sheet(item: $route) { selection in
            if let journal = model.journal {
                PersonalForm(journal: journal, route: selection, history: model.history) {
                    route = nil
                    model.refresh(resetHistory: true)
                }
                .modifier(PersonalPrivacyShield())
            }
        }
    }

    private func page<Content: View>(
        _ title: String, metric: Binding<String?> = .constant(nil),
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            List {
                if let error = model.error {
                    Section("Journal unavailable") {
                        Text(error)
                        Button("Try again") { model.refresh() }
                    }
                } else if model.current == nil {
                    ProgressView("Opening journal")
                } else {
                    content()
                }
            }
            .scrollContentBackground(.hidden)
            .background(PulseTheme.paper)
            .navigationTitle(title)
            .navigationDestination(item: metric) { id in
                if let detail = HealthMetricCatalog.metric(id) {
                    MetricDetailView(model: model, metric: detail)
                }
            }
        }
    }

    @ViewBuilder private var today: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.day).font(PulseTheme.sectionTitle).accessibilityIdentifier(
                    "personal.day")
                Text(model.zone).foregroundStyle(.secondary).accessibilityIdentifier(
                    "personal.zone")
            }.padding(.vertical, 3)
        } header: {
            Text("Pulse Personal")
        }
        Section {
            TodaySummaryGrid(model: model) { todayMetric = $0 }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
        if model.healthNeedsAccess { Section { HealthAccessPrompt(model: model) } }
        Section("Log today") {
            action("Add workout", "figure.strengthtraining.traditional", "personal.addWorkout") {
                route = .workout(nil)
            }
            action("Record weight", "scalemass", "personal.addWeight") { route = .weight }
            let morning = model.current?.mornings.first { $0.entry.morningDay == model.day }
            action(
                morning == nil ? "Morning check-in" : "Edit morning check-in", "sunrise",
                "personal.addCheckIn"
            ) { route = .morning(morning) }
        }
        Section("Apple Health") {
            if model.healthAvailable {
                NavigationLink {
                    PersonalHealthView(model: model)
                } label: {
                    HealthSummaryRow(model: model)
                }
                .accessibilityIdentifier("personal.health.open")
                if !model.healthQueue.isEmpty || model.healthOlderCount > 0
                    || !model.healthDuplicates.isEmpty
                {
                    NavigationLink {
                        PersonalHealthReviewList(model: model)
                    } label: {
                        Label(
                            model.healthQueue.isEmpty
                                ? "Workouts from Apple Health"
                                : model.healthQueue.count == 1
                                    ? "Review 1 workout"
                                    : "Review \(model.healthQueue.count) workouts",
                            systemImage: "tray.full")
                    }.accessibilityIdentifier("personal.health.review")
                }
            } else {
                Text("Apple Health isn’t available on this device.").foregroundStyle(.secondary)
            }
        }
        Section("Today's entries") {
            let workouts = (model.current?.workouts ?? []).filter { row in
                guard let start = personalInstant(row.revision.startedAt) else { return false }
                return model.journal?.day(start) == model.day
            }
            let weights = (model.current?.weights ?? []).filter {
                $0.entry.measuredDay == model.day
            }
            let mornings = (model.current?.mornings ?? []).filter {
                $0.entry.morningDay == model.day
            }
            if workouts.isEmpty && weights.isEmpty && mornings.isEmpty {
                Text("No entries today.").foregroundStyle(.secondary)
            }
            ForEach(workouts, id: \.id) { row in workoutRow(row) }
            ForEach(weights, id: \.entry.measurementID) { row in
                LabeledContent("Weight", value: row.entry.value + " " + row.entry.unit.rawValue)
            }
            ForEach(mornings, id: \.entry.morningDay) { row in
                LabeledContent("Morning energy", value: "\(row.entry.energy) / 5")
                if let bed = row.entry.estimatedBedtime {
                    LabeledContent("Estimated bedtime", value: clock(bed, in: row.entry.timeZone))
                }
                if let wake = row.entry.estimatedWakeTime {
                    LabeledContent(
                        "Estimated wake time", value: clock(wake, in: row.entry.timeZone))
                }
                if row.entry.timeZone != model.zone {
                    LabeledContent("Morning time zone", value: row.entry.timeZone)
                        .accessibilityIdentifier("personal.morningZone")
                }
            }
        }
    }

    private func clock(_ text: String, in recordedZone: String? = nil) -> String {
        guard let date = personalInstant(text) else { return text }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone =
            recordedZone.flatMap(TimeZone.init(identifier:)) ?? model.journal?.zone() ?? .current
        return date.formatted(style)
    }

    @ViewBuilder private var history: some View {
        Section("Workouts") {
            if model.history.isEmpty { Text("No workouts yet.").foregroundStyle(.secondary) }
            ForEach(model.history, id: \.id) { row in workoutRow(row) }
            if model.hasMore {
                Button("Load more workouts") { model.loadMore() }.accessibilityIdentifier(
                    "personal.loadMore")
            }
        }
    }

    private func workoutRow(_ row: WorkoutHistoryEntry) -> some View {
        Button {
            route = .workout(row)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(activityName(row.revision.activity)).font(.headline)
                if let start = personalInstant(row.revision.startedAt), let journal = model.journal
                {
                    Text(journal.day(start) + " · " + clock(row.revision.startedAt)).font(
                        .subheadline)
                }
                if let seconds = row.evidenceTiming?.durationSeconds {
                    Text(healthDuration(seconds)).font(.subheadline)
                } else if let duration = row.revision.durationMinutes {
                    Text("\(duration) min").font(.subheadline)
                }
                if let facts = try? model.journal?.workoutFacts(for: row) {
                    if let summary = WorkoutFactText.summary(facts) {
                        Text(summary).font(.subheadline)
                    }
                    if !facts.apps.isEmpty {
                        Text("Recorded with " + facts.apps.formatted(.list(type: .and))).font(
                            .caption
                        ).foregroundStyle(PulseTheme.muted)
                    }
                }
                if row.observation != nil {
                    Label(
                        row.sourceRemoved ? "Removed from Apple Health" : "From Apple Health",
                        systemImage: "heart.text.square"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                if let feeling = row.revision.feeling {
                    Text(feeling.rawValue.capitalized).font(.subheadline)
                }
                if !row.revision.exercises.isEmpty {
                    Text(row.revision.exercises.map(\.name).joined(separator: ", ")).font(
                        .subheadline)
                }
                if row.revision.version > 1 {
                    Text("Revision \(row.revision.version)").font(.caption).foregroundStyle(
                        .secondary)
                }
            }.padding(.vertical, 3)
        }.accessibilityHint("Edit workout").accessibilityIdentifier("personal.workout." + row.id)
    }

    private func action(_ title: String, _ icon: String, _ id: String, run: @escaping () -> Void)
        -> some View
    {
        Button(action: run) { Label(title, systemImage: icon).frame(minHeight: 36) }
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private var week: some View {
        Section {
            Picker("Week", selection: $lastWeek) {
                Text("This week").tag(false).accessibilityIdentifier("personal.thisWeek")
                Text("Previous week").tag(true).accessibilityIdentifier("personal.previousWeek")
            }.pickerStyle(.segmented)
        }
        if let selected = lastWeek ? model.previous : model.current {
            Section("Weekly summary") {
                Text(selected.window.startDay + " – " + selected.window.endDay)
                    .font(.headline).accessibilityIdentifier("personal.weekRange")
                LabeledContent("Workouts", value: String(selected.workouts.count))
                    .accessibilityIdentifier("personal.weekWorkouts")
                LabeledContent("Weight readings", value: String(selected.weights.count))
                    .accessibilityIdentifier("personal.weekWeights")
                LabeledContent("Morning check-ins", value: String(selected.mornings.count))
                    .accessibilityIdentifier("personal.weekMornings")
            }
            if let journal = model.journal {
                Section("Training plan") {
                    if !lastWeek {
                        NavigationLink {
                            PersonalPlanningView(journal: journal, history: model.history) {
                                model.refresh()
                            }
                        } label: {
                            Label("Schedule & availability", systemImage: "calendar.badge.clock")
                        }.accessibilityIdentifier("personal.schedule")
                    }
                    if selected.plans.isEmpty {
                        Text("No sessions planned for this week.").foregroundStyle(.secondary)
                    }
                    ForEach(selected.plans, id: \.session.id) { item in
                        NavigationLink {
                            PersonalPlanDetail(
                                journal: journal, initial: item, history: model.history
                            ) {
                                model.refresh(resetHistory: true)
                            }
                        } label: {
                            PersonalPlanRow(item: item, zone: journal.zone(), asOf: journal.now())
                        }.accessibilityIdentifier("personal.plan." + item.session.id)
                    }
                }
            }
            let linkedHere = Set(selected.plans.compactMap(\.workoutID))
            let otherWorkouts = selected.workouts.filter { !linkedHere.contains($0.id) }
            if !otherWorkouts.isEmpty {
                Section("Workouts") { ForEach(otherWorkouts, id: \.id) { row in workoutRow(row) } }
            }
        }
    }
}

struct PersonalPrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(phase != .active)
            .overlay {
                if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
            }
    }
}
