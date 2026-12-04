import SwiftUI

enum MacSection: String, CaseIterable, Identifiable {
    case today, trends, history, health
    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .trends: "Trends"
        case .history: "History"
        case .health: "Data health"
        }
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .trends: "chart.line.uptrend.xyaxis"
        case .history: "clock"
        case .health: "checkmark.shield"
        }
    }
}

struct MacHome: View {
    @ObservedObject var library: ReplicaLibrary
    @State var selection: MacSection? = .today
    @State private var confirmRemove = false

    var body: some View {
        NavigationSplitView {
            List(MacSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.symbol).tag(section)
                    .accessibilityIdentifier("mac.section." + section.rawValue)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            if let model = library.model {
                MacDetail(model: model, section: selection ?? .today).id(model.copy?.generation)
            } else {
                MacEmpty(library: library)
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await library.refreshNow() }
                } label: {
                    Label(
                        library.refreshing ? "Updating…" : "Update from iPhone",
                        systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(library.refreshing || !library.paired)
                .help("Take a new copy now if the iPhone is unlocked nearby")
            }
        }
        .background(PulseTheme.paper)
        .focusedSceneValue(\.removeCopy) { confirmRemove = true }
        .confirmationDialog("Remove the copy from this Mac?", isPresented: $confirmRemove) {
            Button("Remove Copy", role: .destructive) { Task { await library.removeCopy() } }
        } message: {
            Text(
                "The copy, its history and the pairing with your iPhone are deleted from this Mac. Pulse on the iPhone keeps everything."
            )
        }
    }
}

private struct MacEmpty: View {
    @ObservedObject var library: ReplicaLibrary

    var body: some View {
        ContentUnavailableView {
            Label("No copy from your iPhone yet", systemImage: "laptopcomputer.and.iphone")
        } description: {
            Text(
                library.problem ?? library.lastResult
                    ?? "On your iPhone, open Pulse, go to Data health and turn on Copy to my Mac. This Mac takes the copy while the iPhone is unlocked nearby."
            )
        }
        .background(PulseTheme.paper)
    }
}

private struct MacDetail: View {
    @ObservedObject var model: PersonalModel
    let section: MacSection
    @State private var metric: String?

    var body: some View {
        NavigationStack {
            Group {
                if section == .health {
                    PersonalHealthView(model: model)
                } else {
                    List {
                        if let error = model.error {
                            Section("Copy unavailable") { Text(error) }
                        } else if section == .today {
                            today
                        } else if section == .trends {
                            PersonalTrendsView(model: model)
                        } else {
                            history
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .navigationTitle(section.title)
                }
            }
            .readableWidth()
            .navigationSubtitle(
                model.copy.map { CopyAge.text($0, now: model.journal?.now() ?? Date()) } ?? ""
            )
            .navigationDestination(item: $metric) { id in
                if let detail = HealthMetricCatalog.metric(id) {
                    MetricDetailView(model: model, metric: detail).readableWidth()
                }
            }
        }
    }

    @ViewBuilder private var today: some View {
        if let copy = model.copy,
            (model.journal?.now() ?? Date()).timeIntervalSince(copy.copiedAt) > CopyAge.staleAfter
        {
            Section {
                WarningLabel(
                    "This copy is more than a day old. Unlock your iPhone near this Mac to update it."
                )
            }
        }
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.day).font(PulseTheme.sectionTitle)
                Text(model.zone).foregroundStyle(PulseTheme.muted)
            }.padding(.vertical, 3)
        } header: {
            Text("From your iPhone")
        }
        Section {
            TodaySummaryGrid(model: model) { metric = $0 }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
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
                Text("No entries today.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(workouts, id: \.id) { WorkoutRowLabel(row: $0, journal: model.journal) }
            ForEach(weights, id: \.entry.measurementID) { row in
                LabeledContent("Weight", value: row.entry.value + " " + row.entry.unit.rawValue)
            }
            ForEach(mornings, id: \.entry.morningDay) { row in
                LabeledContent("Morning energy", value: "\(row.entry.energy) / 5")
            }
        }
    }

    @ViewBuilder private var history: some View {
        Section("Workouts") {
            if model.history.isEmpty { Text("No workouts yet.").foregroundStyle(PulseTheme.muted) }
            ForEach(model.history, id: \.id) { WorkoutRowLabel(row: $0, journal: model.journal) }
            if model.hasMore { Button("Load more workouts") { model.loadMore() } }
        }
    }
}

private extension View {
    /// Lines and charts stop at a comfortable width in a wide window, centred on the paper.
    func readableWidth() -> some View {
        frame(maxWidth: 880).frame(maxWidth: .infinity).background(PulseTheme.paper)
    }
}

struct RemoveCopyKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var removeCopy: (() -> Void)? {
        get { self[RemoveCopyKey.self] }
        set { self[RemoveCopyKey.self] = newValue }
    }
}
