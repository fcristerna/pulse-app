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

/// Severity shown with a symbol and words, never by color alone.
enum HealthTone: Int, Comparable {
    case good, info, neutral, warning, problem

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(_ feed: HealthFeedStatus) {
        switch feed.state {
        case .fresh: self = feed.samplesOverdue ? .info : .good
        case .syncing: self = .info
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
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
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
            Section {
                HealthSummaryRow(model: model)
                if model.healthConnected {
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
                        "Pulse asks to read workouts, resting heart rate, heart rate variability and Cardio Fitness. It never writes to Apple Health."
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                }
                if let message = model.healthMessage {
                    Text(message).foregroundStyle(PulseTheme.danger)
                }
            }
            Section("Metrics") {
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
            Section("This app") {
                LabeledContent("Reads from", value: model.healthSourceLabel)
                if let expiry = model.signingExpiry {
                    let days = Int((expiry.timeIntervalSinceNow / 86_400).rounded(.up))
                    LabeledContent("Signing expires", value: dayAndTime(expiry, zone: .current))
                    if days <= SigningInfo.warningDays {
                        Label(
                            "Reinstall Pulse from your Mac before it expires. Free signing lasts 7 days.",
                            systemImage: "exclamationmark.triangle.fill"
                        ).foregroundStyle(.orange)
                    }
                } else {
                    LabeledContent("Signing", value: "No profile in this build")
                }
            }
            Section {
                Text(
                    "Health data stays on this iPhone in Pulse’s protected storage. Pulse reads Apple Health and never writes to it."
                )
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(PulseTheme.paper)
        .navigationTitle("Data health")
        .refreshable { await model.syncHealth(.manual, force: true) }
    }
}

struct HealthFeedRow: View {
    let feed: HealthFeedStatus
    let now: Date
    let zone: TimeZone

    var body: some View {
        let tone = HealthTone(feed)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(feed.spec.title).font(.headline)
                Spacer()
                Label(feed.headline, systemImage: tone.symbol)
                    .font(.caption.weight(.semibold)).foregroundStyle(tone.color)
            }
            Text(facts).font(.subheadline).foregroundStyle(.secondary)
            Text(feed.guidance).font(.footnote).foregroundStyle(.secondary)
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
                Label(feed.headline, systemImage: HealthTone(feed).symbol).foregroundStyle(
                    HealthTone(feed).color)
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
                if runs.isEmpty { Text("No syncs yet.").foregroundStyle(.secondary) }
                ForEach(runs, id: \.id) { run in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dayAndTime(run.startedAt, zone: zone) + " · " + run.trigger).font(
                            .subheadline)
                        Text(summary(run)).font(.footnote).foregroundStyle(.secondary)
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
                    Text("Nothing to review.").foregroundStyle(.secondary)
                }
                ForEach(model.healthQueue, id: \.id) { entry in
                    Button {
                        route = .workout(entry)
                    } label: {
                        HealthWorkoutSummary(entry: entry, zone: zone)
                    }
                    .accessibilityIdentifier("personal.health.pending." + entry.id)
                }
            } header: {
                Text("Waiting for review")
            } footer: {
                Text(
                    "Workouts from Apple Health count in your week after you confirm them. Add exercises and effort, or mark one as the same workout as an entry you logged."
                )
            }
            if !model.healthDuplicates.isEmpty {
                Section("Marked as duplicates") {
                    ForEach(model.healthDuplicates, id: \.imported.id) { item in
                        HStack {
                            HealthWorkoutSummary(entry: item.imported, zone: zone)
                            Spacer()
                            Button("Undo") {
                                try? model.journal?.undoHealthDuplicate(sessionID: item.imported.id)
                                model.refresh()
                            }.buttonStyle(.borderless)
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

struct HealthWorkoutSummary: View {
    let entry: WorkoutHistoryEntry
    let zone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(activityName(entry.revision.activity)).font(.headline)
            if let span = PersonalJournal.span(entry) {
                Text(dayAndTime(span.start, zone: zone)).font(.subheadline)
            }
            if let seconds = entry.evidenceTiming?.durationSeconds {
                Text(healthDuration(seconds)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
