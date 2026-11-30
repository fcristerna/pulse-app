import SwiftUI
import CryptoKit
import Foundation

private enum MealClock {
    static let zone = TimeZone(identifier: "America/Mazatlan")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static let firstDay = calendar.date(from: DateComponents(year: 2035, month: 2, day: 1))!
    static let reference = calendar.date(
        from: DateComponents(year: 2035, month: 2, day: 22, hour: 8))!
    static let lastDay = calendar.startOfDay(for: reference)
    static let sampleUpdate = "2035-02-22T23:59:59-07:00"

    static func morning(on day: Date) -> Date {
        calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
    }

    static func bounds(for day: Date) throws -> (start: String, end: String) {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return (
            try EvidenceInstant(date: start).canonical, try EvidenceInstant(date: end).canonical
        )
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.string(from: date)
    }

    static func display(_ date: Date, in zone: TimeZone, includeDay: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = includeDay ? "MMM d, yyyy · HH:mm" : "HH:mm"
        return formatter.string(from: date)
    }

    static func displayInstant(_ raw: String) throws -> Date {
        let instant = try EvidenceInstant(raw)
        return try EvidenceInstant(String(instant.canonical.prefix(19)) + "Z").date
    }
}

private struct MealFields: Encodable, Sendable {
    let text: String
    let slot: String
    let occurredAt: String
    let timeZone: String

    func entry() throws -> MealEntry {
        guard let mealSlot = MealSlot(rawValue: slot) else { throw MealInputError.invalidSlot }
        return try MealEntry(text: text, slot: mealSlot, occurredAt: occurredAt, timeZone: timeZone)
    }
}

private enum MealInputError: Error {
    case invalidSlot
}

private enum MealIntent: Encodable, Sendable {
    case record(entryID: String, fields: MealFields)
    case correct(entryID: String, expectedRevision: Int, fields: MealFields)
    case repeatEntry(
        entryID: String, sourceEntryID: String, sourceRevision: Int,
        slot: String, occurredAt: String, timeZone: String
    )
    case remove(entryID: String, expectedRevision: Int)

    func command() throws -> MealCommand {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let digest = SHA256.hash(data: try encoder.encode(self))
        let actionID = digest.map { String(format: "%02x", $0) }.joined()

        switch self {
        case let .record(id, fields):
            return try .record(actionID: actionID, entryID: id, entry: fields.entry())
        case let .correct(id, revision, fields):
            return try .correct(
                actionID: actionID, entryID: id, expectedRevision: revision,
                entry: try fields.entry()
            )
        case let .repeatEntry(id, sourceID, revision, slot, time, zone):
            guard let mealSlot = MealSlot(rawValue: slot) else { throw MealInputError.invalidSlot }
            return try .repeatEntry(
                actionID: actionID, entryID: id, sourceEntryID: sourceID,
                sourceRevision: revision, slot: mealSlot, occurredAt: time, timeZone: zone
            )
        case let .remove(id, revision):
            return try .remove(actionID: actionID, entryID: id, expectedRevision: revision)
        }
    }
}

private extension MealJournalStore {
    @discardableResult
    func commitMealIntent(_ intent: MealIntent, at recordedAt: String) throws -> MealReceipt {
        try apply(intent.command(), recordedAt: recordedAt)
    }
}

private struct JournalMeal: Identifiable, Sendable {
    let revision: MealRevision
    let entry: MealEntry
    let time: Date

    var id: String { revision.id }

    init?(_ revision: MealRevision) throws {
        guard let entry = revision.entry else { return nil }
        self.revision = revision
        self.entry = entry
        // Date pickers display whole seconds. Keep the exact source string on unchanged edits.
        self.time = try MealClock.displayInstant(entry.occurredAt)
    }

    func displayedTime(includeDay: Bool) -> String {
        guard let zone = TimeZone(identifier: entry.timeZone),
            let displayDate = try? MealClock.displayInstant(entry.occurredAt)
        else { return entry.occurredAt }
        return MealClock.display(displayDate, in: zone, includeDay: includeDay)
    }
}

private struct MealSnapshot: Sendable {
    enum Repeats: Sendable {
        case available([JournalMeal])
        case beyondReadLimit
    }

    let daily: [JournalMeal]
    let repeats: Repeats
}

private actor MealJournalOwner {
    private let file: URL
    private let seedExample: Bool
    private var opening: Task<MealJournalStore, Error>?

    init(file: URL, seedExample: Bool) {
        self.file = file
        self.seedExample = seedExample
    }

    private func store() async throws -> MealJournalStore {
        if let opening { return try await opening.value }

        let task = Task { [file, seedExample] in
            let manager = FileManager.default
            try manager.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let store = try MealJournalStore(file: file)
            if seedExample {
                let examples = [
                    (
                        "2B973A97-E5F3-414E-B33B-2FD98240A14C", "Oats with berries",
                        MealSlot.breakfast, "2035-02-22T08:00:00-07:00"
                    ),
                    (
                        "DB03B649-C322-4A73-8DB3-040D6C9F5182", "Yogur griego", MealSlot.snack,
                        "2035-02-22T11:30:00-07:00"
                    ),
                ]
                for (id, text, slot, time) in examples {
                    let fields = MealFields(
                        text: text, slot: slot.rawValue, occurredAt: time,
                        timeZone: MealClock.zone.identifier
                    )
                    try await store.commitMealIntent(.record(entryID: id, fields: fields), at: time)
                }
            }
            return store
        }

        opening = task
        do {
            return try await task.value
        } catch {
            opening = nil
            throw error
        }
    }

    func snapshot(for day: Date) async throws -> MealSnapshot {
        let store = try await store()
        let bounds = try MealClock.bounds(for: day)
        let revisions = try await store.entries(startUTC: bounds.start, endUTC: bounds.end)
        // The store orders exact instants and byte identities. Date is display-only.
        let daily = try revisions.compactMap { try JournalMeal($0) }
        do {
            let frequent = try await store.frequent()
            return MealSnapshot(
                daily: daily,
                repeats: .available(try frequent.compactMap { try JournalMeal($0.source) }))
        } catch let error as WorkoutError where error.code == "meal-query-bound" {
            return MealSnapshot(daily: daily, repeats: .beyondReadLimit)
        }
    }

    func commit(_ intent: MealIntent) async throws -> JournalMeal? {
        let store = try await store()
        let receipt = try await store.commitMealIntent(intent, at: MealClock.sampleUpdate)
        return try await store.entry(id: receipt.entryID).flatMap { try JournalMeal($0) }
    }
}

@MainActor
final class MealJournalModel: ObservableObject {
    private let owner: MealJournalOwner
    private var loadID = UUID()

    @Published fileprivate private(set) var day = MealClock.lastDay
    @Published fileprivate private(set) var snapshot: MealSnapshot?
    @Published fileprivate private(set) var loadError: String?
    @Published fileprivate private(set) var savedMessage: String?
    @Published fileprivate private(set) var isSaving = false

    init(file: URL, seedExample: Bool) {
        owner = MealJournalOwner(file: file, seedExample: seedExample)
    }

    fileprivate func selectDay(_ date: Date) {
        let selected = MealClock.calendar.startOfDay(for: date)
        guard selected != day else { return }
        loadID = UUID()
        snapshot = nil
        loadError = nil
        savedMessage = nil
        day = selected
    }

    fileprivate func reload() async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        loadID = id
        loadError = nil
        do {
            let result = try await owner.snapshot(for: day)
            guard id == loadID, !Task.isCancelled else { return }
            snapshot = result
        } catch {
            guard id == loadID, !Task.isCancelled else { return }
            snapshot = nil
            loadError = "Couldn’t load the meal journal."
        }
    }

    fileprivate func commit(_ intent: MealIntent, message: String) async throws {
        isSaving = true
        defer { isSaving = false }
        let saved = try await owner.commit(intent)
        if let saved {
            let physicalDay = try MealClock.displayInstant(saved.entry.occurredAt)
            day = MealClock.calendar.startOfDay(for: physicalDay)
        }
        savedMessage = message
        loadID = UUID()
        snapshot = nil
        await reload()
    }
}

private struct MealDraft: Identifiable {
    enum Kind {
        case new
        case edit(JournalMeal)
        case repeatMeal(JournalMeal)
    }

    let id = UUID()
    let kind: Kind
    var text: String
    var slot: MealSlot
    var time: Date

    init(_ kind: Kind, day: Date) {
        self.kind = kind
        switch kind {
        case .new:
            text = ""
            slot = .breakfast
            time = MealClock.morning(on: day)
        case let .edit(meal):
            text = meal.entry.text
            slot = meal.entry.slot
            time = meal.time
        case let .repeatMeal(meal):
            text = meal.entry.text
            slot = meal.entry.slot
            time = MealClock.morning(on: day)
        }
    }

    var title: String {
        switch kind {
        case .new: "Log meal"
        case .edit: "Edit meal"
        case .repeatMeal: "Repeat meal"
        }
    }

    var intent: MealIntent {
        let occurredAt: String
        let zone: String
        if case let .edit(meal) = kind, time == meal.time {
            occurredAt = meal.entry.occurredAt
            zone = meal.entry.timeZone
        } else {
            occurredAt = MealClock.timestamp(time)
            zone = MealClock.zone.identifier
        }
        let fields = MealFields(
            text: text, slot: slot.rawValue, occurredAt: occurredAt, timeZone: zone)
        switch kind {
        case .new:
            return .record(entryID: id.uuidString, fields: fields)
        case let .edit(meal):
            return .correct(
                entryID: meal.id, expectedRevision: meal.revision.revision, fields: fields)
        case let .repeatMeal(meal):
            return .repeatEntry(
                entryID: id.uuidString, sourceEntryID: meal.id,
                sourceRevision: meal.revision.revision,
                slot: slot.rawValue, occurredAt: occurredAt, timeZone: zone
            )
        }
    }
}

@MainActor
private struct MealEditor: View {
    @State private var draft: MealDraft
    private let original: MealDraft
    let isSaving: Bool
    let error: String?
    let onBack: () -> Void
    let save: (MealIntent) -> Void
    @FocusState private var textFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var discard = false

    init(
        draft: MealDraft, isSaving: Bool, error: String?, onBack: @escaping () -> Void,
        save: @escaping (MealIntent) -> Void
    ) {
        _draft = State(initialValue: draft)
        original = draft
        self.isSaving = isSaving; self.error = error; self.onBack = onBack; self.save = save
    }

    private var changed: Bool {
        !draft.text.utf8.elementsEqual(original.text.utf8) || draft.slot != original.slot
            || draft.time != original.time
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: isSaving) {
                    textFocused = false
                    if changed { discard = true } else { onBack() }
                }
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text(draft.title).font(PulseTheme.pageTitle).accessibilityAddTraits(
                            .isHeader)
                        descriptionField
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Meal slot").font(.body.weight(.semibold))
                            Picker("Meal slot", selection: $draft.slot) {
                                ForEach(MealSlot.allCases, id: \.rawValue) { slot in
                                    Text(slot.rawValue.capitalized).tag(slot)
                                }
                            }
                            .pickerStyle(.menu).labelsHidden().tint(PulseTheme.ink)
                            .frame(minHeight: 44, alignment: .leading).accessibilityIdentifier(
                                "meal-slot")
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            mealDateAndTime
                            Text(MealClock.zone.identifier).font(.subheadline).foregroundStyle(
                                PulseTheme.muted)
                        }
                        if let error {
                            Text(error).font(.body).foregroundStyle(PulseTheme.danger).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("meal-editor-error").id("meal-editor-error")
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity
                    )
                    .disabled(isSaving)
                }
                .accessibilityIdentifier("meal-editor-scroll").scrollDismissesKeyboard(
                    .interactively
                )
                .onChange(of: error) { _, error in
                    if error != nil { proxy.scrollTo("meal-editor-error", anchor: .bottom) }
                }
            }
            PulseRule()
            Button {
                textFocused = false
                save(draft.intent)
            } label: {
                Text(isSaving ? "Saving…" : saveTitle)
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(
                isSaving || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            .accessibilityIdentifier("meal-save").padding(.horizontal, 20).padding(.vertical, 10)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { textFocused = false }.accessibilityIdentifier("meal-keyboard-done")
            }
        }
        .confirmationDialog(
            "Discard meal changes?", isPresented: $discard, titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive, action: onBack)
            Button("Keep editing", role: .cancel) {}
        }
    }

    @ViewBuilder private var mealDateAndTime: some View {
        let date = DatePicker(
            "Meal date", selection: dateBinding, in: MealClock.firstDay...MealClock.lastDay,
            displayedComponents: .date)
        let time = DatePicker(
            "Meal time", selection: $draft.time, displayedComponents: .hourAndMinute)
        if dynamicTypeSize.isAccessibilitySize {
            Text("Meal date").font(.body.weight(.semibold))
            date.labelsHidden().accessibilityLabel("Meal date").accessibilityIdentifier(
                "meal-date-input")
            Text("Meal time").font(.body.weight(.semibold))
            time.labelsHidden().accessibilityLabel("Meal time").accessibilityIdentifier(
                "meal-time-input")
        } else {
            date.accessibilityIdentifier("meal-date-input")
            time.accessibilityIdentifier("meal-time-input")
        }
    }

    @ViewBuilder private var descriptionField: some View {
        if case let .repeatMeal(source) = draft.kind {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: draft.text).font(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meal-repeat-description")
                Text("Copied from " + source.displayedTime(includeDay: true) + ".")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                Text("Save creates a separate entry. You can edit it afterward.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Description").font(.body.weight(.semibold))
                TextField("What did you have?", text: $draft.text, axis: .vertical)
                    .lineLimit(2...8).font(.body).focused($textFocused).autocorrectionDisabled()
                    .textInputAutocapitalization(.sentences).padding(14).frame(minHeight: 80)
                    .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10).strokeBorder(
                            PulseTheme.rule, lineWidth: 1)
                    )
                    .accessibilityLabel("Meal description").accessibilityIdentifier(
                        "meal-text-input")
            }
        }
    }

    private var saveTitle: String {
        if case .edit = draft.kind { return "Save changes" }
        return "Save meal"
    }

    private var dateBinding: Binding<Date> {
        Binding {
            MealClock.calendar.startOfDay(for: draft.time)
        } set: { day in
            let calendar = MealClock.calendar
            guard !calendar.isDate(day, inSameDayAs: draft.time) else { return }
            let time = calendar.dateComponents([.hour, .minute, .second], from: draft.time)
            if let combined = calendar.date(
                bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                second: time.second ?? 0, of: day)
            {
                draft.time = combined
            }
        }
    }
}

@MainActor
struct MealJournalView: View {
    @ObservedObject var model: MealJournalModel
    let onBack: () -> Void
    var onOpenPhotos: ((SamplePhotoParentReference?, String, String) -> Void)?

    private enum Page {
        case meals
        case detail(JournalMeal)
        case form(MealDraft)
        case confirmRemoval(JournalMeal)
    }

    @State private var page = Page.meals
    @State private var actionError: String?
    @State private var submitting = false
    @State private var expandedOriginal = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var busy: Bool { submitting || model.isSaving }

    var body: some View {
        VStack(spacing: 0) {
            if case let .form(draft) = page {
                MealEditor(draft: draft, isSaving: busy, error: actionError, onBack: back) {
                    intent in
                    submit(intent, message: "Meal saved.")
                }
                .id(draft.id)
            } else {
                HStack {
                    PulseBackButton(disabled: busy, action: back)
                    Spacer(minLength: 8)
                    PulseBrand()
                }
                .padding(.horizontal, 20).padding(.top, 6)
                PulseRule()
                switch page {
                case .meals: meals
                case let .detail(meal): detail(meal).id(Data(meal.id.utf8))
                case let .confirmRemoval(meal): removal(meal).id(Data(meal.id.utf8))
                case .form: EmptyView()
                }
            }
        }
        .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper)
        .environment(\.calendar, MealClock.calendar).environment(\.timeZone, MealClock.zone)
        .toolbar(.hidden, for: .navigationBar).privacySensitive()
        .task(id: model.day) { await model.reload() }
    }

    private var meals: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                Text("Meals").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                dateNavigation
                Button("Log meal") { open(.form(MealDraft(.new, day: model.day))) }
                    .buttonStyle(PulsePrimaryButtonStyle()).disabled(busy).accessibilityIdentifier(
                        "meal-new")
                if let message = model.savedMessage {
                    Text(message).font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                            "meal-save-feedback")
                }
                if let error = model.loadError {
                    Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("meal-load-error")
                    reloadButton
                } else if let snapshot = model.snapshot {
                    dailyEntries(snapshot)
                    frequentEntries(snapshot)
                    reloadButton
                } else {
                    ProgressView("Loading meals…")
                }
            }
            .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("meal-list-scroll").id(model.day)
    }

    private var dateNavigation: some View {
        VStack(alignment: .leading, spacing: 12) {
            let picker = DatePicker(
                "Journal date",
                selection: Binding(get: { model.day }, set: { date in model.selectDay(date) }),
                in: MealClock.firstDay...MealClock.lastDay, displayedComponents: .date)
            if dynamicTypeSize.isAccessibilitySize {
                Text("Journal date").font(.body.weight(.semibold))
                picker.labelsHidden().accessibilityLabel("Journal date")
                    .datePickerStyle(.compact).disabled(busy).accessibilityIdentifier(
                        "meal-day-picker")
                VStack(alignment: .leading, spacing: 12) {
                    earlierDate; laterDate
                }
            } else {
                picker.datePickerStyle(.compact).disabled(busy).accessibilityIdentifier(
                    "meal-day-picker")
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
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || model.day <= MealClock.firstDay)
        .accessibilityIdentifier("meal-day-previous")
    }

    private var laterDate: some View {
        Button {
            shiftDay(1)
        } label: {
            Label("Later date", systemImage: "chevron.right")
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || model.day >= MealClock.lastDay)
        .accessibilityIdentifier("meal-day-next")
    }

    @ViewBuilder private func dailyEntries(_ snapshot: MealSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("For this date").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                .padding(.bottom, 10)
            if snapshot.daily.isEmpty {
                Text("No meal entries recorded for this date.").font(.body).foregroundStyle(
                    PulseTheme.muted
                )
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("meal-empty")
            } else {
                Text("\(snapshot.daily.count) \(snapshot.daily.count == 1 ? "entry" : "entries")")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).padding(.bottom, 6)
                    .accessibilityIdentifier("meal-entry-count")
                ForEach(Array(snapshot.daily.enumerated()), id: \.offset) { _, meal in
                    Button {
                        open(.detail(meal))
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(verbatim: meal.entry.text).font(.body.weight(.medium))
                            Text(
                                meal.entry.slot.rawValue.capitalized + " · "
                                    + meal.displayedTime(includeDay: false)
                            )
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true).frame(
                            maxWidth: .infinity, minHeight: 60, alignment: .leading
                        )
                        .padding(.vertical, 14).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("meal-row-" + meal.id)
                    PulseRule()
                }
            }
        }
    }

    @ViewBuilder private func frequentEntries(_ snapshot: MealSnapshot) -> some View {
        switch snapshot.repeats {
        case .beyondReadLimit:
            Text(
                "The journal has too many entries to calculate frequent meals. You can still open this date and save meals."
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                "meal-frequency-unavailable")
        case .available(let entries) where !entries.isEmpty:
            VStack(alignment: .leading, spacing: 12) {
                Text("Repeat a meal").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                    .isHeader)
                ForEach(entries) { source in
                    Button {
                        open(.form(MealDraft(.repeatMeal(source), day: model.day)))
                    } label: {
                        Text(verbatim: source.entry.text).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(PulseSecondaryButtonStyle()).accessibilityLabel(
                        "Repeat " + source.entry.text
                    )
                    .accessibilityIdentifier("meal-repeat-" + source.id)
                }
            }
        case .available:
            EmptyView()
        }
    }

    private func detail(_ meal: JournalMeal) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                Text("Meal").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                Text(verbatim: meal.entry.text).font(.body).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("meal-description")
                fact("Meal slot", meal.entry.slot.rawValue.capitalized, id: "meal-detail-slot")
                fact("Meal time", meal.displayedTime(includeDay: true), id: "meal-detail-time")
                fact("Time zone", meal.entry.timeZone, id: "meal-detail-zone")
                fact("Saved revision", String(meal.revision.revision), id: "meal-detail-revision")
                let updated =
                    (try? MealClock.displayInstant(meal.revision.recordedAt.original))
                    ?? meal.revision.recordedAt.date
                fact(
                    "Recorded update",
                    MealClock.display(updated, in: MealClock.zone, includeDay: true),
                    id: "meal-recorded-update")
                Button {
                    expandedOriginal.toggle()
                } label: {
                    Label(
                        "Original entry details",
                        systemImage: expandedOriginal ? "chevron.up" : "chevron.down"
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain).font(.body.weight(.medium)).frame(minHeight: 44)
                .accessibilityValue(expandedOriginal ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("meal-original-details")
                if expandedOriginal {
                    VStack(alignment: .leading, spacing: 18) {
                        fact("Original timestamp", meal.entry.occurredAt, id: "meal-original-time")
                        fact("Entry ID", meal.id, id: "meal-entry-id")
                        if let lineage = meal.revision.lineage {
                            fact(
                                "Repeated from entry", lineage.sourceEntryID,
                                id: "meal-lineage-source")
                            fact(
                                "Source revision", String(lineage.sourceRevision),
                                id: "meal-lineage-revision")
                        } else {
                            Text("Entered manually").font(.body).accessibilityIdentifier(
                                "meal-origin-manual")
                        }
                    }
                    .padding(.top, 12)
                }
                Button("Edit meal") { open(.form(MealDraft(.edit(meal), day: model.day))) }
                    .buttonStyle(PulsePrimaryButtonStyle()).disabled(busy).accessibilityIdentifier(
                        "meal-edit")
                if let onOpenPhotos,
                    let parent = try? SamplePhotoParentReference(
                        kind: .meal, id: meal.id, revision: meal.revision.revision)
                {
                    Button("Meal photos") {
                        onOpenPhotos(parent, meal.entry.localDay, meal.entry.timeZone)
                    }
                    .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("meal-photos")
                }
                Button("Remove meal") { open(.confirmRemoval(meal)) }
                    .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(
                        PulseTheme.danger
                    )
                    .frame(minHeight: 44).disabled(busy).accessibilityIdentifier("meal-remove")
            }
            .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("meal-detail-scroll")
    }

    private func removal(_ meal: JournalMeal) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Remove this meal?").font(PulseTheme.pageTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(verbatim: meal.entry.text).font(.body).fixedSize(
                        horizontal: false, vertical: true)
                    Text(
                        meal.entry.slot.rawValue.capitalized + " · "
                            + meal.displayedTime(includeDay: true)
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                    Text(
                        "This removes the active entry. Earlier revisions stay in this local journal. Any repeat already saved from it is kept."
                    )
                    .font(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meal-removal-consequence")
                    if let actionError {
                        Text(actionError).foregroundStyle(PulseTheme.danger).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("meal-removal-error")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("meal-removal-scroll")
            PulseRule()
            VStack(spacing: 10) {
                Button(role: .destructive) {
                    submit(
                        .remove(entryID: meal.id, expectedRevision: meal.revision.revision),
                        message: "Meal removed.")
                } label: {
                    Text(busy ? "Removing…" : "Confirm removal").font(.headline).foregroundStyle(
                        PulseTheme.danger
                    )
                    .padding(14).frame(maxWidth: .infinity, minHeight: 52)
                    .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12).strokeBorder(
                            PulseTheme.danger, lineWidth: 1))
                }
                .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("meal-confirm-remove")
                Button("Cancel") { open(.detail(meal)) }.buttonStyle(.plain).frame(minHeight: 44)
                    .disabled(busy).accessibilityIdentifier("meal-cancel-remove")
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
    }

    private func fact(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(verbatim: value).font(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }

    private var reloadButton: some View {
        Button("Reload meals") { Task { await model.reload() } }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy).accessibilityIdentifier(
                "meal-reload")
    }

    private func shiftDay(_ offset: Int) {
        guard !busy, let day = MealClock.calendar.date(byAdding: .day, value: offset, to: model.day)
        else { return }
        model.selectDay(day)
    }

    private func open(_ next: Page) { actionError = nil; expandedOriginal = false; page = next }

    private func back() {
        guard !busy else { return }
        switch page {
        case .meals: onBack()
        case let .form(draft):
            if case let .edit(meal) = draft.kind { open(.detail(meal)) } else { open(.meals) }
        case let .confirmRemoval(meal): open(.detail(meal))
        case .detail: open(.meals)
        }
    }

    private func submit(_ intent: MealIntent, message: String) {
        guard !busy else { return }
        submitting = true
        actionError = nil
        Task {
            defer { submitting = false }
            do {
                try await model.commit(intent, message: message)
                open(.meals)
            } catch let error as WorkoutError { actionError = error.message } catch {
                actionError =
                    "Couldn’t save this change. Try again, or go back and reopen the journal."
            }
        }
    }
}
