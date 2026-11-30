import CryptoKit
import Foundation
import SwiftUI

private enum HabitSampleClock {
    static let zone = TimeZone(identifier: "America/Mazatlan")!
    static let currentDay = "2035-02-22"
    static let recordedAt = "2035-02-22T23:59:59-07:00"
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = zone; return value
    }
    static let minimum = calendar.date(from: DateComponents(year: 2035, month: 2, day: 19))!
    static let maximum = calendar.date(from: DateComponents(year: 2035, month: 2, day: 22))!

    static func day(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    static func date(_ day: String) -> Date {
        let values = day.split(separator: "-").compactMap { Int($0) }
        return calendar.date(
            from: DateComponents(year: values[0], month: values[1], day: values[2]))!
    }
    static func label(_ day: String) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone; formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date(day))
    }
    static func timestamp(_ raw: String, zone: String) -> String {
        guard let source = try? EvidenceInstant(raw),
            let floor = try? EvidenceInstant(String(source.canonical.prefix(19)) + "Z")
        else { return raw }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone);
        formatter.dateFormat = "MMM d, yyyy · HH:mm"
        return formatter.string(from: floor.date)
    }
}

private enum HabitIntent: Encodable, Sendable {
    case define(id: String, title: String)
    case rename(id: String, expected: Int, title: String)
    case archive(id: String, expected: Int)
    case completion(id: String, day: String, expected: Int, completed: Bool)

    var habitID: String {
        switch self {
        case let .define(id, _), let .rename(id, _, _), let .archive(id, _),
            let .completion(id, _, _, _):
            id
        }
    }
    func command() throws -> HabitCommand {
        let encoder = JSONEncoder();
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let action =
            "pulse.habit."
            + SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }
            .joined()
        switch self {
        case let .define(id, title):
            return .define(
                actionID: action, habitID: id, title: title,
                timeZone: HabitSampleClock.zone.identifier)
        case let .rename(id, expected, title):
            return .rename(actionID: action, habitID: id, expectedRevision: expected, title: title)
        case let .archive(id, expected):
            return .archive(actionID: action, habitID: id, expectedRevision: expected)
        case let .completion(id, day, expected, completed):
            return .setCompletion(
                actionID: action, habitID: id, day: day, expectedRevision: expected,
                completed: completed)
        }
    }
}

private struct HabitInspection: Sendable {
    let definition: HabitDefinition
    let day: String
    let definitions: [HabitDefinition]
    let completions: [HabitCompletion]
    var completion: HabitCompletion? { completions.first }
}

private actor HabitJournalOwner {
    let file: URL
    let seedExample: Bool
    private var opening: Task<HabitJournalStore, Error>?

    init(file: URL, seedExample: Bool) { self.file = file; self.seedExample = seedExample }

    private func store() async throws -> HabitJournalStore {
        if let opening { return try await opening.value }
        let task = Task { [file, seedExample] in
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let store = try HabitJournalStore(file: file)
            if seedExample {
                let zone = HabitSampleClock.zone.identifier
                let pages = "sample-habit-morning-pages", desk = "sample-habit-reset-desk"
                _ = try await store.apply(
                    .define(
                        actionID: "sample.habit.pages.define.v1", habitID: pages,
                        title: "Morning pages", timeZone: zone),
                    recordedAt: "2035-02-19T08:00:00-07:00")
                _ = try await store.apply(
                    .define(
                        actionID: "sample.habit.desk.define.v1", habitID: desk,
                        title: "Reset desk", timeZone: zone),
                    recordedAt: "2035-02-19T08:00:00-07:00")
                _ = try await store.apply(
                    .setCompletion(
                        actionID: "sample.habit.pages.19.mark.v1", habitID: pages,
                        day: "2035-02-19", expectedRevision: 0, completed: true),
                    recordedAt: "2035-02-19T08:10:00-07:00")
                _ = try await store.apply(
                    .setCompletion(
                        actionID: "sample.habit.pages.21.mark.v1", habitID: pages,
                        day: "2035-02-21", expectedRevision: 0, completed: true),
                    recordedAt: "2035-02-21T08:10:00-07:00")
                _ = try await store.apply(
                    .setCompletion(
                        actionID: "sample.habit.pages.21.clear.v1", habitID: pages,
                        day: "2035-02-21", expectedRevision: 1, completed: false),
                    recordedAt: "2035-02-21T08:15:00-07:00")
                _ = try await store.apply(
                    .setCompletion(
                        actionID: "sample.habit.desk.22.mark.v1", habitID: desk,
                        day: "2035-02-22", expectedRevision: 0, completed: true),
                    recordedAt: "2035-02-22T08:10:00-07:00")
            }
            return store
        }
        opening = task
        do { return try await task.value } catch { opening = nil; throw error }
    }
    func rows(day: String) async throws -> [HabitDailyRow] { try await store().day(day) }
    func inspect(id: String, day: String) async throws -> HabitInspection {
        let store = try await store()
        let definitions = try await store.definitionHistory(habitID: id)
        guard let definition = definitions.first else {
            throw WorkoutError("unknown_habit", "This habit is unavailable.")
        }
        let completions = try await store.completionHistory(habitID: id, day: day)
        return HabitInspection(
            definition: definition, day: day, definitions: definitions, completions: completions)
    }
    func apply(_ intent: HabitIntent) async throws {
        _ = try await store().apply(intent.command(), recordedAt: HabitSampleClock.recordedAt)
    }
}

@MainActor
final class HabitJournalModel: ObservableObject {
    private let owner: HabitJournalOwner
    private var loadID = UUID()
    private var inspectionID = UUID()
    @Published fileprivate private(set) var day = HabitSampleClock.currentDay
    @Published fileprivate private(set) var rows: [HabitDailyRow]?
    @Published fileprivate private(set) var inspection: HabitInspection?
    @Published fileprivate private(set) var isLoading = false
    @Published fileprivate private(set) var isInspecting = false
    @Published fileprivate private(set) var isSaving = false
    @Published fileprivate private(set) var loadError: String?
    @Published fileprivate private(set) var error: String?
    @Published fileprivate private(set) var feedback: String?

    init(file: URL, seedExample: Bool) {
        owner = HabitJournalOwner(file: file, seedExample: seedExample)
    }

    fileprivate func selectDay(_ next: Date) {
        guard !isSaving else { return }
        let value = HabitSampleClock.day(next)
        guard value != day else { return }
        loadID = UUID(); inspectionID = UUID(); rows = nil; inspection = nil
        loadError = nil; error = nil; feedback = nil; day = value
    }
    fileprivate func reload() async {
        guard !Task.isCancelled else { return }
        let token = UUID(); loadID = token; isLoading = true; loadError = nil
        do {
            let result = try await owner.rows(day: day)
            guard token == loadID, !Task.isCancelled else { return }
            rows = result; isLoading = false
        } catch {
            guard token == loadID, !Task.isCancelled else { return }
            loadError = message(error); isLoading = false
        }
    }
    fileprivate func inspect(_ id: String) async {
        let token = UUID(); inspectionID = token; isInspecting = true; error = nil
        do {
            let result = try await owner.inspect(id: id, day: day)
            guard token == inspectionID, !Task.isCancelled else { return }
            inspection = result; isInspecting = false
        } catch {
            guard token == inspectionID, !Task.isCancelled else { return }
            inspection = nil; self.error = message(error); isInspecting = false
        }
    }
    fileprivate func clearInspection() {
        inspectionID = UUID(); inspection = nil; isInspecting = false; error = nil
    }
    fileprivate func clearError() { error = nil }

    fileprivate func perform(_ intent: HabitIntent, feedback: String) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true; error = nil
        defer { isSaving = false }
        do {
            try await owner.apply(intent)
            if case .define = intent { day = HabitSampleClock.currentDay }
            self.feedback = feedback
            if let current = inspection,
                current.definition.id.utf8.elementsEqual(intent.habitID.utf8)
            {
                inspection = try await owner.inspect(id: intent.habitID, day: day)
            }
            await reload()
            return true
        } catch { self.error = message(error); return false }
    }

    private func message(_ error: Error) -> String {
        guard let error = error as? WorkoutError else {
            return "Couldn’t confirm this change. Reload habits or try again."
        }
        switch error.code {
        case "invalid_text": return "Enter a short, nonblank habit name."
        case "stale_revision": return "This record changed. Reload habits before trying again."
        case "archived_habit": return "This habit is archived. Earlier check-ins remain available."
        case "incomplete_result":
            return "There are more records than this view can show completely."
        default: return error.message
        }
    }
}

private struct HabitNameDraft: Identifiable {
    let id = UUID()
    let habitID: String
    let prior: HabitDefinition?
    let title: String
    init(prior: HabitDefinition? = nil) {
        self.prior = prior; habitID = prior?.id ?? UUID().uuidString; title = prior?.title ?? ""
    }
}

@MainActor
struct HabitsView: View {
    @ObservedObject var model: HabitJournalModel
    let onBack: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedID: String?
    @State private var nameDraft: HabitNameDraft?
    @State private var archiveRequest: HabitDefinition?
    @State private var historyExpanded = false

    var body: some View {
        Group {
            if let draft = nameDraft {
                HabitNameEditor(
                    model: model, draft: draft, onBack: { nameDraft = nil },
                    onSaved: { nameDraft = nil }
                )
                .id(draft.id)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        PulseBackButton(disabled: model.isSaving) { back() }
                        Spacer(minLength: 8); PulseBrand()
                    }
                    .padding(.horizontal, 20).padding(.top, 6)
                    PulseRule()
                    if let archiveRequest {
                        archive(archiveRequest)
                    } else if let id = selectedID {
                        detail(id).id(Data(id.utf8))
                    } else {
                        daily
                    }
                }
            }
        }
        .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper).privacySensitive()
        .environment(\.timeZone, HabitSampleClock.zone).environment(
            \.calendar, HabitSampleClock.calendar
        )
        .toolbar(.hidden, for: .navigationBar)
        .task(id: model.day) { await model.reload() }
    }

    private var daily: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                sampleLabel
                Text("Habits").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                dateNavigation
                Button("Add habit") {
                    model.clearError(); nameDraft = HabitNameDraft()
                }
                .buttonStyle(PulsePrimaryButtonStyle()).disabled(model.isSaving)
                .accessibilityIdentifier("habits-new")
                feedback
                if let error = model.error { errorText(error) }
                if let error = model.loadError { errorText(error) }
                if let rows = model.rows {
                    if rows.isEmpty {
                        Text("No habits available for this date.").font(PulseTheme.sectionTitle)
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                                "habits-empty")
                        Text(
                            "A new habit begins on its creation date. Earlier check-ins stay on the dates where they were recorded."
                        )
                        .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                            horizontal: false, vertical: true)
                    } else {
                        Text("For this date").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                            .isHeader)
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in habitRow(row) }
                    }
                } else if model.isLoading {
                    ProgressView("Reading habits…")
                }
                reloadButton
            }
            .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("habits-list-scroll").id(model.day)
    }

    private var dateNavigation: some View {
        VStack(alignment: .leading, spacing: 12) {
            let date = Binding(
                get: { HabitSampleClock.date(model.day) }, set: { value in model.selectDay(value) })
            let picker = DatePicker(
                "Check-in date", selection: date,
                in: HabitSampleClock.minimum...HabitSampleClock.maximum, displayedComponents: .date)
            if dynamicTypeSize.isAccessibilitySize {
                Text("Check-in date").font(.body.weight(.semibold))
                picker.labelsHidden().accessibilityLabel("Check-in date")
                    .datePickerStyle(.compact).disabled(model.isSaving).accessibilityIdentifier(
                        "habits-day-picker")
            } else {
                picker.datePickerStyle(.compact).disabled(model.isSaving).accessibilityIdentifier(
                    "habits-day-picker")
            }
            Text(HabitSampleClock.label(model.day)).font(.body.weight(.medium))
                .accessibilityIdentifier("habits-day-label")
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    earlierDate; laterDate
                }
            } else {
                HStack(spacing: 12) {
                    earlierDate; Spacer(minLength: 0); laterDate
                }
            }
        }
    }
    private var earlierDate: some View {
        Button {
            shiftDay(-1)
        } label: {
            Label("Earlier date", systemImage: "chevron.left")
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(
            model.isSaving || model.day == "2035-02-19"
        )
        .accessibilityIdentifier("habits-day-previous")
    }
    private var laterDate: some View {
        Button {
            shiftDay(1)
        } label: {
            Label("Later date", systemImage: "chevron.right")
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(
            model.isSaving || model.day == HabitSampleClock.currentDay
        )
        .accessibilityIdentifier("habits-day-next")
    }
    private func shiftDay(_ amount: Int) {
        if let date = HabitSampleClock.calendar.date(
            byAdding: .day, value: amount, to: HabitSampleClock.date(model.day))
        {
            model.selectDay(date)
        }
    }

    private func habitRow(_ row: HabitDailyRow) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                model.clearError(); historyExpanded = false; selectedID = row.definition.id
            } label: {
                HStack(spacing: 12) {
                    Text(verbatim: row.definition.title).font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true).frame(
                            maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("habit-row-" + row.definition.id)
            Text(status(row.completion)).font(.body).accessibilityIdentifier(
                "habit-state-" + row.definition.id)
            if row.definition.isArchived {
                Text("Archived · earlier check-in retained").font(.subheadline).foregroundStyle(
                    PulseTheme.muted
                )
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                    "habit-archived-" + row.definition.id)
            } else {
                completionAction(row.definition, completion: row.completion)
            }
            PulseRule()
        }
    }

    @ViewBuilder private func detail(_ id: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                sampleLabel
                if let value = model.inspection, value.definition.id.utf8.elementsEqual(id.utf8) {
                    Text(verbatim: value.definition.title).font(PulseTheme.pageTitle).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("habit-detail-title")
                    fact("Check-in date", HabitSampleClock.label(value.day), id: "habit-detail-day")
                    fact("Time zone", value.definition.timeZone, id: "habit-detail-zone")
                    fact("Recorded state", status(value.completion), id: "habit-detail-state")
                    if let completion = value.completion {
                        fact(
                            "Check-in revision", String(completion.revision),
                            id: "habit-checkin-version")
                        fact(
                            "Recorded update",
                            HabitSampleClock.timestamp(
                                completion.recordedAt, zone: value.definition.timeZone),
                            id: "habit-checkin-recorded")
                    } else {
                        Text("No check-in was recorded for this date.").font(.subheadline)
                            .foregroundStyle(PulseTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if value.definition.isArchived {
                        Text("Archived").font(PulseTheme.sectionTitle).accessibilityIdentifier(
                            "habit-detail-archived")
                        Text(
                            "Earlier observations are retained. This habit cannot receive new check-ins."
                        )
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                    } else {
                        completionAction(value.definition, completion: value.completion)
                        Button("Edit habit name") {
                            model.clearError(); nameDraft = HabitNameDraft(prior: value.definition)
                        }
                        .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isSaving)
                        .accessibilityIdentifier("habit-rename")
                        Button("Archive habit") {
                            model.clearError(); archiveRequest = value.definition
                        }
                        .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(
                            PulseTheme.danger
                        )
                        .frame(minHeight: 44).disabled(model.isSaving).accessibilityIdentifier(
                            "habit-archive")
                    }
                    Button {
                        historyExpanded.toggle()
                    } label: {
                        Label(
                            "Saved observations",
                            systemImage: historyExpanded ? "chevron.up" : "chevron.down"
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain).font(.body.weight(.medium)).frame(minHeight: 44)
                    .accessibilityValue(historyExpanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("habit-history")
                    if historyExpanded { observationHistory(value) }
                    feedback
                    if let error = model.error {
                        errorText(error)
                        Button("Reload habit") { Task { await model.inspect(id) } }
                            .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isSaving)
                            .accessibilityIdentifier("habit-reload-detail")
                    }
                } else if model.isInspecting {
                    ProgressView("Reading habit…")
                } else {
                    Text("Habit unavailable").font(PulseTheme.sectionTitle)
                    if let error = model.error { errorText(error) }
                    Button("Reload habit") { Task { await model.inspect(id) } }
                        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                            "habit-reload-detail")
                }
            }
            .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("habit-detail-scroll")
        .task(id: Data(id.utf8)) { await model.inspect(id) }
    }

    private func observationHistory(_ value: HabitInspection) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if value.completions.isEmpty {
                Text("No saved observations for this date.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(Array(value.completions.enumerated()), id: \.offset) { _, completion in
                VStack(alignment: .leading, spacing: 5) {
                    Text(status(completion)).font(.body.weight(.medium))
                    Text("Check-in revision \(completion.revision)").font(.subheadline)
                    Text(
                        HabitSampleClock.timestamp(
                            completion.recordedAt, zone: value.definition.timeZone)
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).accessibilityElement(
                    children: .combine
                )
                .accessibilityIdentifier("habit-observation-\(completion.revision)")
            }
            fact(
                "Habit definition revision", String(value.definition.revision),
                id: "habit-definition-version")
            fact("Habit ID", value.definition.id, id: "habit-detail-id")
        }
    }

    private func completionAction(_ definition: HabitDefinition, completion: HabitCompletion?)
        -> some View
    {
        let marked = completion?.completed == true
        return Button(marked ? "Clear mark" : "Mark done") {
            let intent = HabitIntent.completion(
                id: definition.id, day: model.day,
                expected: completion?.revision ?? 0, completed: !marked)
            Task {
                _ = await model.perform(intent, feedback: marked ? "Mark cleared." : "Marked done.")
            }
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isSaving)
        .accessibilityLabel(
            marked ? "Clear mark for " + definition.title : "Mark " + definition.title + " done"
        )
        .accessibilityIdentifier((marked ? "habit-clear-" : "habit-mark-") + definition.id)
    }

    private func archive(_ definition: HabitDefinition) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Archive this habit?").font(PulseTheme.pageTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(verbatim: definition.title).font(.body.weight(.semibold)).fixedSize(
                        horizontal: false, vertical: true)
                    Text(
                        "New check-ins and name changes will stop. Earlier observations remain on their recorded dates. This action cannot be undone here."
                    )
                    .font(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("habit-archive-consequence")
                    if let error = model.error { errorText(error) }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("habit-archive-scroll")
            PulseRule()
            VStack(spacing: 10) {
                Button(role: .destructive) {
                    Task {
                        if await model.perform(
                            .archive(id: definition.id, expected: definition.revision),
                            feedback: "Habit archived.")
                        {
                            archiveRequest = nil
                        }
                    }
                } label: {
                    Text(model.isSaving ? "Archiving…" : "Confirm archive").font(.headline)
                        .foregroundStyle(PulseTheme.danger)
                        .padding(14).frame(maxWidth: .infinity, minHeight: 52)
                        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12).strokeBorder(
                                PulseTheme.danger, lineWidth: 1))
                }
                .buttonStyle(.plain).disabled(model.isSaving).accessibilityIdentifier(
                    "habit-confirm-archive")
                Button("Cancel") { archiveRequest = nil }.buttonStyle(.plain).frame(minHeight: 44)
                    .disabled(model.isSaving).accessibilityIdentifier("habit-cancel-archive")
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
    }

    private func status(_ completion: HabitCompletion?) -> String {
        guard let completion else { return "Not recorded" }
        return completion.completed ? "Marked done" : "Mark cleared"
    }
    private var sampleLabel: some View {
        Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
    }
    @ViewBuilder private var feedback: some View {
        if let message = model.feedback {
            Text(message).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("habit-feedback")
        }
    }
    private var reloadButton: some View {
        Button("Reload habits") { Task { await model.reload() } }.buttonStyle(
            PulseSecondaryButtonStyle()
        )
        .disabled(model.isSaving || model.isLoading).accessibilityIdentifier("habits-reload")
    }
    private func errorText(_ text: String) -> some View {
        Text(text).font(.body).foregroundStyle(PulseTheme.danger).fixedSize(
            horizontal: false, vertical: true
        ).accessibilityIdentifier("habit-error")
    }
    private func fact(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(verbatim: value).font(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }
    private func back() {
        guard !model.isSaving else { return }
        if archiveRequest != nil {
            archiveRequest = nil
        } else if selectedID != nil {
            selectedID = nil; model.clearInspection(); historyExpanded = false
        } else {
            onBack()
        }
    }
}

@MainActor
private struct HabitNameEditor: View {
    @ObservedObject var model: HabitJournalModel
    let draft: HabitNameDraft
    let onBack: () -> Void
    let onSaved: () -> Void
    @State private var title: String
    @State private var discard = false
    @FocusState private var focused: Bool

    init(
        model: HabitJournalModel, draft: HabitNameDraft, onBack: @escaping () -> Void,
        onSaved: @escaping () -> Void
    ) {
        self.model = model; self.draft = draft; self.onBack = onBack; self.onSaved = onSaved
        _title = State(initialValue: draft.title)
    }
    private var changed: Bool { !title.utf8.elementsEqual(draft.title.utf8) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isSaving) {
                    focused = false
                    if changed { discard = true } else { onBack() }
                }
                Spacer(minLength: 8); PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text(draft.prior == nil ? "Add habit" : "Edit habit name").font(
                            PulseTheme.pageTitle
                        ).accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Habit name").font(.body.weight(.semibold))
                            TextField("Name your habit", text: $title).font(.body).focused($focused)
                                .autocorrectionDisabled()
                                .padding(14).frame(minHeight: 52).background(
                                    PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10).strokeBorder(
                                        PulseTheme.rule, lineWidth: 1)
                                )
                                .accessibilityLabel("Habit name").accessibilityIdentifier(
                                    "habit-name-input")
                        }
                        Text(draft.prior?.timeZone ?? HabitSampleClock.zone.identifier).font(
                            .subheadline
                        ).foregroundStyle(PulseTheme.muted)
                        if draft.prior == nil {
                            Text(
                                "Available from "
                                    + HabitSampleClock.label(HabitSampleClock.currentDay) + "."
                            )
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                        if let error = model.error {
                            Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("habit-editor-error").id("habit-editor-error")
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity
                    ).disabled(model.isSaving)
                }
                .accessibilityIdentifier("habit-editor-scroll")
                .onChange(of: model.error) { _, error in
                    if error != nil { proxy.scrollTo("habit-editor-error", anchor: .bottom) }
                }
            }
            PulseRule()
            Button {
                focused = false
                let intent: HabitIntent =
                    draft.prior.map {
                        .rename(id: draft.habitID, expected: $0.revision, title: title)
                    }
                    ?? .define(id: draft.habitID, title: title)
                Task {
                    if await model.perform(
                        intent, feedback: draft.prior == nil ? "Habit added." : "Name updated.")
                    {
                        onSaved()
                    }
                }
            } label: {
                Text(
                    model.isSaving ? "Saving…" : draft.prior == nil ? "Save habit" : "Save changes")
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(
                model.isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (draft.prior != nil && !changed)
            )
            .accessibilityIdentifier("habit-save").padding(.horizontal, 20).padding(.vertical, 10)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer();
                Button("Done") { focused = false }.accessibilityIdentifier("habit-keyboard-done")
            }
        }
        .confirmationDialog(
            "Discard habit changes?", isPresented: $discard, titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive, action: onBack)
            Button("Keep editing", role: .cancel) {}
        }
    }
}
