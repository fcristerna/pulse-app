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
            WorkoutRowLabel(row: row, journal: model.journal)
        }
        .accessibilityHint("Edit workout").accessibilityIdentifier("personal.workout." + row.id)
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
