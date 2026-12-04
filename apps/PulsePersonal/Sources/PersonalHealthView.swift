import SwiftUI

/// Exact source duration, e.g. "15 min 1.5 s" or "1 h 5 min".
func healthDuration(_ secondsText: String) -> String {
    guard let total = Double(secondsText), total.isFinite, total >= 0 else {
        return secondsText + " s"
    }
    let hours = Int(total) / 3_600, minutes = (Int(total) % 3_600) / 60
    let seconds = total - Double(hours * 3_600 + minutes * 60)
    var parts: [String] = []
    if hours > 0 { parts.append("\(hours) h") }
    if minutes > 0 || hours > 0 { parts.append("\(minutes) min") }
    if seconds > 0.0005 || parts.isEmpty {
        let text = String(format: "%.3f", seconds).replacingOccurrences(
            of: #"\.?0+$"#, with: "", options: .regularExpression)
        parts.append(text + " s")
    }
    return parts.joined(separator: " ")
}

/// "1.2 km" style text for a total that may come from a different app than the workout itself.
enum WorkoutFactText {
    static func energy(_ fact: WorkoutFact) -> String { whole(fact.value) + " kcal" }
    static func heartRate(_ fact: WorkoutFact) -> String { whole(fact.value) + " bpm" }
    static func distance(_ fact: WorkoutFact) -> String {
        fact.value >= 1_000
            ? (fact.value / 1_000).formatted(.number.precision(.fractionLength(2))) + " km"
            : whole(fact.value) + " m"
    }
    private static func whole(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    static func summary(_ facts: WorkoutFacts) -> String? {
        let parts = [
            facts.energy.map(energy), facts.averageHeartRate.map { heartRate($0) + " average" },
            facts.distance.map(distance),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Every known total with the app it came from. Unknown totals are left out, never shown as zero.
struct WorkoutFactRows: View {
    let facts: WorkoutFacts

    var body: some View {
        if !facts.apps.isEmpty {
            LabeledContent("Recorded with", value: facts.apps.formatted(.list(type: .and)))
        }
        if let fact = facts.energy {
            row("Active calories", WorkoutFactText.energy(fact), fact, "energy")
        }
        if let fact = facts.averageHeartRate {
            row("Average heart rate", WorkoutFactText.heartRate(fact), fact, "heartRate")
        }
        if let fact = facts.maximumHeartRate {
            row("Highest heart rate", WorkoutFactText.heartRate(fact), fact, "maximumHeartRate")
        }
        if let fact = facts.distance {
            row("Distance", WorkoutFactText.distance(fact), fact, "distance")
        }
    }

    private func row(_ title: String, _ value: String, _ fact: WorkoutFact, _ id: String)
        -> some View
    {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(value)
                if facts.apps.count > 1 { Text(fact.app).font(.caption) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("personal.health.fact." + id)
    }
}

/// Severity shown with a symbol and words, never by color alone.
enum HealthTone: Int, Comparable {
    case good, info, neutral, warning, problem

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(_ feed: HealthFeedStatus) {
        self.init(state: feed.state)
        if feed.state == .fresh, feed.samplesOverdue { self = .info }
    }

    init(state: HealthFeedState) {
        switch state {
        case .fresh: self = .good
        case .syncing, .catchingUp: self = .info
        case .neverSynced: self = .neutral
        case .stale, .unavailable: self = .warning
        case .failing: self = .problem
        }
    }

    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .neutral: "circle.dashed"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .good: .green
        case .info: .blue
        case .neutral: .secondary
        case .warning: .orange
        case .problem: PulseTheme.danger
        }
    }
}

private func relative(_ date: Date, to now: Date) -> String {
    // A sync that just finished, or one stamped after a clock correction, reads as "just now".
    if now.timeIntervalSince(date) < 60 { return "just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return formatter.localizedString(for: date, relativeTo: now)
}

private func dayAndTime(_ date: Date, zone: TimeZone) -> String {
    var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
    style.timeZone = zone
    return date.formatted(style)
}

struct HealthSummaryRow: View {
    @ObservedObject var model: PersonalModel

    var body: some View {
        let tone = model.health.map(HealthTone.init).max() ?? .neutral
        let attention = model.health.filter { HealthTone($0) >= .warning }.count
        HStack(spacing: 12) {
            Image(systemName: model.healthSyncing ? "arrow.triangle.2.circlepath" : tone.symbol)
                .foregroundStyle(model.healthSyncing ? .blue : tone.color).font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(tone: tone, attention: attention)).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(PulseTheme.muted)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("personal.health.summary")
    }

    private func title(tone: HealthTone, attention: Int) -> String {
        if model.healthSyncing { return "Syncing Apple Health" }
        if !model.healthConnected { return "Connect Apple Health" }
        if attention > 0 {
            return attention == 1
                ? "1 metric needs attention" : "\(attention) metrics need attention"
        }
        if model.health.contains(where: { $0.state == .catchingUp }) {
            return "Reading your Health history"
        }
        return tone == .neutral ? "Not synced yet" : "Data health: up to date"
    }

    private var detail: String {
        guard model.healthConnected else { return "Read workouts and recovery metrics." }
        guard let latest = model.health.compactMap(\.lastSuccess).max(),
            let now = model.journal?.now()
        else {
            return "Opens a sync when Pulse becomes active."
        }
        return "Synced " + relative(latest, to: now)
    }
}

struct PersonalHealthView: View {
    @ObservedObject var model: PersonalModel

    var body: some View {
        List {
            if let copy = model.copy {
                CopySection(copy: copy, now: model.journal?.now() ?? Date())
            }
            Section {
                HealthSummaryRow(model: model)
                if model.readOnly {
                    EmptyView()
                } else if model.healthConnected {
                    Button {
                        Task { await model.syncHealth(.manual, force: true) }
                    } label: {
                        Label(
                            model.healthSyncing ? "Syncing…" : "Sync now",
                            systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.healthSyncing)
                    .accessibilityIdentifier("personal.health.syncNow")
                } else {
                    Button {
                        Task { await model.connectHealth() }
                    } label: {
                        Label("Connect Apple Health", systemImage: "heart.text.square")
                    }.accessibilityIdentifier("personal.health.connect")
                    Text(
                        "Pulse asks to read workouts with their calories, heart rate and distance; sleep and its stages; recovery, daily activity, walking, body and daylight measurements. It does not read routes, location, ECG, reproductive health, medication or symptoms, and never writes to Apple Health."
                    )
                    .font(.footnote).foregroundStyle(PulseTheme.muted)
                }
                if let message = model.healthMessage {
                    Text(message).foregroundStyle(PulseTheme.danger)
                }
            }
            if model.healthConnected, model.healthNeedsAccess {
                Section { HealthAccessPrompt(model: model) }
            }
            Section("Workouts and recovery") {
                ForEach(model.health, id: \.spec.family) { feed in
                    NavigationLink {
                        PersonalHealthFeedDetail(model: model, feed: feed)
                    } label: {
                        HealthFeedRow(
                            feed: feed, now: model.journal?.now() ?? Date(),
                            zone: model.journal?.zone() ?? .current)
                    }.accessibilityIdentifier("personal.health.feed." + feed.spec.family.rawValue)
                }
            }
            if let board = model.board, model.healthConnected {
                Section {
                    ForEach(board.groups, id: \.group) { status in
                        MetricGroupRow(status: status, now: model.journal?.now() ?? Date())
                            .accessibilityIdentifier(
                                "personal.health.group." + status.group.rawValue)
                    }
                } header: {
                    Text("Daily metrics and sleep")
                } footer: {
                    Text(
                        "The last \(HealthMetricEngine.recentDays) days are read on every sync and two years once a week. A metric without data stays hidden in Trends."
                    )
                    .foregroundStyle(PulseTheme.muted)
                }
            }
            if !model.readOnly { ReplicaSection(model: model) }
            Section("This app") {
                LabeledContent("Reads from", value: model.healthSourceLabel)
                if model.readOnly {
                    EmptyView()
                } else if let expiry = model.signingExpiry {
                    let days = Int((expiry.timeIntervalSinceNow / 86_400).rounded(.up))
                    LabeledContent("Signing expires", value: dayAndTime(expiry, zone: .current))
                    if days <= SigningInfo.warningDays {
                        WarningLabel(
                            "Reinstall Pulse from your Mac before it expires. Free signing lasts 7 days."
                        )
                    }
                } else {
                    LabeledContent("Signing", value: "No profile in this build")
                }
            }
            Section {
                Text(
                    model.readOnly
                        ? "This is a read-only copy from your iPhone, kept in a private folder on this Mac. Pulse for Mac never reads Apple Health and never changes anything on the iPhone."
                        : model.replicaEnabled
                            ? "Health data stays in Pulse’s protected storage on this iPhone and, while Copy to my Mac is on, in a private copy on your Mac. Pulse reads Apple Health and never writes to it."
                            : "Health data stays on this iPhone in Pulse’s protected storage. Pulse reads Apple Health and never writes to it."
                )
                .font(.footnote).foregroundStyle(PulseTheme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle("Data health")
        .refreshable { await model.syncHealth(.manual, force: true) }
    }
}

/// Where the Mac's data comes from, and how old it is.
struct CopySection: View {
    let copy: PersonalCopy
    let now: Date

    var body: some View {
        Section {
            LabeledContent("Copied from iPhone", value: relative(copy.copiedAt, to: now))
                .accessibilityIdentifier("mac.copy.copied")
            LabeledContent("iPhone snapshot", value: dayAndTime(copy.createdAt, zone: .current))
            LabeledContent("Pulse on iPhone", value: copy.app)
            if now.timeIntervalSince(copy.copiedAt) > CopyAge.staleAfter {
                WarningLabel(
                    "This copy is more than a day old. Unlock your iPhone near this Mac to update it."
                )
            }
        } header: {
            Text("Copy from iPhone")
        }
    }
}

enum CopyAge {
    static let staleAfter: TimeInterval = 86_400

    static func text(_ copy: PersonalCopy, now: Date) -> String {
        "Copied from iPhone " + relative(copy.copiedAt, to: now)
    }
}

/// Copy to my Mac. The Mac reads the copy through Xcode while this iPhone is unlocked.
private struct ReplicaSection: View {
    @ObservedObject var model: PersonalModel

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.replicaEnabled }, set: { model.setReplica($0) })) {
                Label("Copy to my Mac", systemImage: "laptopcomputer.and.iphone")
            }
            .accessibilityIdentifier("personal.replica.toggle")
            if model.replicaEnabled {
                if let last = model.replicaLast, last.enabled,
                    let made = ReplicaExport.date(last.createdAt)
                {
                    LabeledContent(
                        "Copy ready", value: relative(made, to: model.journal?.now() ?? Date())
                    )
                    .accessibilityIdentifier("personal.replica.ready")
                } else {
                    LabeledContent("Copy ready", value: "Preparing…")
                }
            }
            if let problem = model.replicaProblem {
                WarningLabel(problem)
            }
        } header: {
            Text("Your Mac")
        } footer: {
            Text(
                model.replicaEnabled
                    ? "Pulse keeps a read-only copy ready after each change. Your Mac takes it through Xcode while this iPhone is unlocked. Turning this off removes the copy here, and your Mac removes its copy at its next check."
                    : "Pulse for Mac shows the same data from a private copy. Your Mac takes it through Xcode while this iPhone is unlocked. Nothing goes to the internet."
            )
            .foregroundStyle(PulseTheme.muted)
        }
    }
}

/// The symbol carries the status color; the words stay in ink so they are readable.
struct HealthStatusLabel: View {
    let feed: HealthFeedStatus
    var font = Font.caption.weight(.semibold)

    var body: some View {
        let tone = HealthTone(feed)
        Label {
            Text(feed.headline).foregroundStyle(PulseTheme.ink)
        } icon: {
            Image(systemName: tone.symbol).foregroundStyle(tone.color)
        }
        .font(font)
    }
}

struct HealthFeedRow: View {
    let feed: HealthFeedStatus
    let now: Date
    let zone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(feed.spec.title).font(.headline).lineLimit(1)
                    Spacer()
                    HealthStatusLabel(feed: feed).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(feed.spec.title).font(.headline)
                    HealthStatusLabel(feed: feed)
                }
            }
            Text(facts).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(feed.guidance).font(.footnote).foregroundStyle(PulseTheme.muted)
        }
        .padding(.vertical, 3)
    }

    private var facts: String {
        var parts: [String] = []
        if let success = feed.lastSuccess { parts.append("Synced " + relative(success, to: now)) }
        parts.append(feed.sampleCount == 1 ? "1 record" : "\(feed.sampleCount) records")
        if let latest = feed.latestSample {
            parts.append("latest " + dayAndTime(latest, zone: zone))
        }
        return parts.joined(separator: " · ")
    }
}

struct PersonalHealthFeedDetail: View {
    @ObservedObject var model: PersonalModel
    let feed: HealthFeedStatus

    var body: some View {
        let zone = model.journal?.zone() ?? .current
        let runs = (try? model.journal?.healthSync.runs(family: feed.spec.family, limit: 20)) ?? []
        List {
            Section {
                HealthStatusLabel(feed: feed, font: .headline)
                Text(feed.guidance)
            }
            Section("Details") {
                if let attempt = feed.lastAttempt {
                    LabeledContent("Last attempt", value: dayAndTime(attempt, zone: zone))
                }
                LabeledContent(
                    "Last success",
                    value: feed.lastSuccess.map { dayAndTime($0, zone: zone) } ?? "Never")
                LabeledContent("Problems in a row", value: String(feed.consecutiveProblems))
                if let code = feed.issueCode { LabeledContent("Issue", value: code) }
                LabeledContent("Records", value: String(feed.sampleCount))
                LabeledContent(
                    "Latest record",
                    value: feed.latestSample.map { dayAndTime($0, zone: zone) } ?? "None")
            }
            Section("Recent syncs") {
                if runs.isEmpty { Text("No syncs yet.").foregroundStyle(PulseTheme.muted) }
                ForEach(runs, id: \.id) { run in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dayAndTime(run.startedAt, zone: zone) + " · " + run.trigger).font(
                            .subheadline)
                        Text(summary(run)).font(.footnote).foregroundStyle(PulseTheme.muted)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle(feed.spec.title)
    }

    private func summary(_ run: HealthSyncRun) -> String {
        var text = run.outcome.capitalized
        if run.added + run.removed + run.existing > 0 {
            text += " · \(run.added) added, \(run.removed) removed"
        }
        if run.incomplete { text += " · more to read" }
        if run.skipped > 0 { text += " · \(run.skipped) not readable" }
        if run.anchorReset { text += " · reader restarted" }
        if let code = run.errorCode { text += " · " + code }
        return text
    }
}

struct PersonalHealthReviewList: View {
    @ObservedObject var model: PersonalModel
    @State private var route: PersonalRoute?

    var body: some View {
        List {
            Section {
                if model.healthQueue.isEmpty {
                    Text("Nothing to review.").foregroundStyle(PulseTheme.muted)
                }
                ForEach(model.healthQueue, id: \.id) { entry in
                    Button {
                        route = .workout(entry)
                    } label: {
                        HealthWorkoutSummary(
                            entry: entry, zone: zone,
                            facts: try? model.journal?.workoutFacts(for: entry))
                    }
                    .accessibilityIdentifier("personal.health.pending." + entry.id)
                }
            } header: {
                Text("Waiting for review")
            } footer: {
                Text(
                    "These are from the last \(PersonalJournal.reviewDays) days. Workouts from Apple Health count in your week after you confirm them. Add exercises and effort, or mark one as the same workout as an entry you logged."
                )
            }
            if model.healthOlderCount > 0 {
                Section {
                    NavigationLink {
                        PersonalOlderReviews(model: model)
                    } label: {
                        LabeledContent("Older workouts", value: String(model.healthOlderCount))
                    }.accessibilityIdentifier("personal.health.older")
                } footer: {
                    Text(
                        "Optional. They stay in Apple Health and don’t count in Pulse unless you confirm them."
                    )
                }
            }
            if !model.healthDuplicates.isEmpty {
                Section("Combined copies") {
                    ForEach(model.healthDuplicates, id: \.imported.id) { item in
                        HStack {
                            HealthWorkoutSummary(
                                entry: item.imported, zone: zone,
                                facts: try? model.journal?.workoutFacts(for: item.imported))
                            Spacer()
                            Button("Undo") {
                                try? model.journal?.undoHealthDuplicate(sessionID: item.imported.id)
                                model.refresh(resetHistory: true)
                            }.buttonStyle(.borderless).accessibilityIdentifier(
                                "personal.health.undo")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle("Review workouts")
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

    private var zone: TimeZone { model.journal?.zone() ?? .current }
}

/// Workouts from before the review window, loaded a page at a time.
private struct PersonalOlderReviews: View {
    @ObservedObject var model: PersonalModel
    @State private var limit = 50
    @State private var route: PersonalRoute?

    var body: some View {
        let zone = model.journal?.zone() ?? .current
        let entries = (try? model.journal?.olderHealthReviews(limit: limit)) ?? []
        List {
            if entries.isEmpty {
                Text("Nothing older to review.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(entries, id: \.id) { entry in
                Button {
                    route = .workout(entry)
                } label: {
                    HealthWorkoutSummary(
                        entry: entry, zone: zone,
                        facts: try? model.journal?.workoutFacts(for: entry))
                }.accessibilityIdentifier("personal.health.olderPending." + entry.id)
            }
            if entries.count < model.healthOlderCount { Button("Show more") { limit += 50 } }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle("Older workouts")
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
}

struct HealthWorkoutSummary: View {
    let entry: WorkoutHistoryEntry
    let zone: TimeZone
    var facts: WorkoutFacts?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(activityName(entry.revision.activity)).font(.headline)
            if let facts, !facts.apps.isEmpty {
                Text(facts.apps.formatted(.list(type: .and))).font(.subheadline).foregroundStyle(
                    PulseTheme.muted)
            }
            if let span = PersonalJournal.span(entry) {
                Text(dayAndTime(span.start, zone: zone)).font(.subheadline)
            }
            if let seconds = entry.evidenceTiming?.durationSeconds {
                Text(healthDuration(seconds)).font(.subheadline).foregroundStyle(PulseTheme.muted)
            }
            if let summary = facts.flatMap(WorkoutFactText.summary) {
                Text(summary).font(.subheadline).foregroundStyle(PulseTheme.muted)
            }
        }
        .padding(.vertical, 2)
    }
}
