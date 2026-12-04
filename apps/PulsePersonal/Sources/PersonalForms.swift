import SwiftUI

private struct PersonalExercise: Identifiable {
    let id: String
    let catalogID: String?
    let original: WorkoutExercise?
    let name: String
    var repetitions: String
    var kilograms: String

    init(name: String, catalogID: String?, original: WorkoutExercise? = nil) {
        self.name = name
        self.catalogID = catalogID
        self.original = original
        id = original?.exerciseID ?? UUID().uuidString
        repetitions = original?.reps.map { String($0) } ?? ""
        kilograms = original?.loadKg.map { String($0) } ?? ""
    }

    func value() throws -> WorkoutExercise {
        let count = Int(repetitions)
        let load = Double(kilograms.replacingOccurrences(of: ",", with: "."))
        guard repetitions.isEmpty || count != nil, kilograms.isEmpty || load != nil else {
            throw WorkoutError(
                "invalid-number", "Enter a whole number for reps and a number for load.")
        }
        if let original, original.reps == count, original.loadKg == load { return original }
        return try WorkoutExercise(
            name: name, loadKg: load, reps: count,
            catalogID: catalogID, exerciseID: id, sets: original?.sets)
    }
}

struct PersonalForm: View {
    let journal: PersonalJournal
    let route: PersonalRoute
    let history: [WorkoutHistoryEntry]
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("personal.catalog.favorites") private var favoriteList = ""
    @State private var entryID = UUID().uuidString
    @State private var actionID = UUID().uuidString
    @State private var planActionID = UUID().uuidString
    @State private var editorZone: TimeZone
    @State private var instant: Date
    @State private var activity: WorkoutActivity = .strength
    @State private var feeling: WorkoutFeeling?
    @State private var duration = ""
    @State private var exercises: [PersonalExercise] = []
    @State private var picking = false
    @State private var custom: String?
    @State private var weight = ""
    @State private var unit: BodyWeightUnit = .kg
    @State private var energy: Int?
    @State private var includeBed = false
    @State private var includeWake = false
    @State private var bed: Date
    @State private var wake: Date
    @State private var error: String?
    @State private var matches: [HealthMatch] = []
    @State private var selectedPlan: String?
    @State private var combine: String?
    @State private var askingAboutRecordings = false
    @State private var keepBoth = false
    @State private var facts: WorkoutFacts?

    /// A workout read from Apple Health. Its source summary is fixed; the owner adds details.
    private var imported: WorkoutHistoryEntry? {
        if case .workout(let old, _) = route, let old, old.observation != nil { return old }
        return nil
    }

    init(
        journal: PersonalJournal, route: PersonalRoute, history: [WorkoutHistoryEntry],
        onSave: @escaping () -> Void
    ) {
        self.journal = journal
        self.route = route
        self.history = history
        self.onSave = onSave
        let now = journal.now()
        _editorZone = State(initialValue: journal.zone())
        _instant = State(initialValue: now)
        _bed = State(initialValue: now.addingTimeInterval(-8 * 3600))
        _wake = State(initialValue: now)
        switch route {
        case .workout(let old, let plan):
            if let plan {
                _entryID = State(initialValue: TrainingPlanSession.workoutID(for: plan.session.id))
                _activity = State(initialValue: plan.session.activity)
            }
            if let row = old?.revision {
                _instant = State(initialValue: personalInstant(row.startedAt) ?? now)
                _activity = State(initialValue: row.activity)
                _feeling = State(initialValue: row.feeling)
                _duration = State(initialValue: row.durationMinutes.map { String($0) } ?? "")
                _exercises = State(
                    initialValue: row.exercises.map {
                        PersonalExercise(name: $0.name, catalogID: $0.catalogID, original: $0)
                    })
            }
            if let old {
                _facts = State(initialValue: try? journal.workoutFacts(for: old))
                if old.observation != nil {
                    // A saved workout can still be combined with another app's recording.
                    let found =
                        old.revision.phase == .review
                        ? try? journal.healthMatches(for: old)
                        : try? journal.recordings(matching: old)
                    _matches = State(initialValue: found ?? [])
                }
            }
        case .morning(let old):
            if let row = old?.entry {
                _editorZone = State(
                    initialValue: TimeZone(identifier: row.timeZone) ?? journal.zone())
                _energy = State(initialValue: row.energy)
                if let value = row.estimatedBedtime.flatMap(personalInstant) {
                    _bed = State(initialValue: value)
                    _includeBed = State(initialValue: true)
                }
                if let value = row.estimatedWakeTime.flatMap(personalInstant) {
                    _wake = State(initialValue: value)
                    _includeWake = State(initialValue: true)
                }
            }
        case .weight: break
        }
    }

    private var title: String {
        switch route {
        case .workout(let old, let plan):
            old?.observation != nil && old?.revision.phase == .review
                ? "Review workout"
                : plan != nil ? "Log planned workout" : old == nil ? "New workout" : "Edit workout"
        case .weight: "Record weight"
        case .morning: "Morning check-in"
        }
    }

    private var canSave: Bool {
        switch route {
        case .weight: !weight.isEmpty
        case .morning: energy != nil
        case .workout: true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch route {
                case .workout: workout
                case .weight: measurement
                case .morning: morning
                }
            }
            // The app's paper and its darker gray keep section headers readable, as on every other screen.
            .scrollContentBackground(.hidden)
            .background(PulseTheme.paper)
            .safeAreaInset(edge: .bottom) {
                Text(editorZone.identifier).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 7).background(.bar)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave).accessibilityIdentifier(
                        "personal.save")
                }
            }
            .alert("Two apps recorded this time", isPresented: $askingAboutRecordings) {
                Button("Combine and count once") {
                    combine = unansweredRecording; save()
                }
                Button("Keep both workouts") {
                    keepBoth = true; save()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Keeping both counts two workouts.")
            }
            .alert(
                "Couldn’t save entry",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
        .environment(\.timeZone, editorZone)
        .sheet(isPresented: $picking) {
            ExercisePickerView(
                recents: recentExercises,
                favoriteIDs: Binding(
                    get: { Set(favoriteList.split(separator: "|").map(String.init)) },
                    set: { favoriteList = $0.sorted().joined(separator: "|") }),
                existingIDs: Set(exercises.compactMap(\.catalogID))
            ) { selected in
                append(selected)
                picking = false
            } onCustom: { query, selected in
                append(selected)
                picking = false
                custom = query
            } onCancel: {
                picking = false
            }
            .presentationDragIndicator(.visible)
            .modifier(PersonalPrivacyShield())
        }
    }

    private var recentExercises: [CatalogExercise] {
        var seen = Set<String>()
        return history.flatMap { $0.revision.exercises.compactMap(\.catalogID) }
            .filter { seen.insert($0).inserted }
            .compactMap { ExerciseCatalog.exercise(id: $0) }
    }

    private func append(_ records: [CatalogExercise]) {
        exercises += records.map { PersonalExercise(name: $0.name, catalogID: $0.id) }
    }

    @ViewBuilder private var workout: some View {
        if let imported {
            importedSession(imported)
            // The review decision comes before the heart rate detail.
            if !matches.isEmpty { possibleMatches(imported) }
            WorkoutHeartSection(journal: journal, entry: imported)
        } else {
            manualSession
            if let facts, !facts.apps.isEmpty {
                Section {
                    WorkoutFactRows(facts: facts)
                } header: {
                    FormHeader("Measured by")
                }
            }
        }
        exerciseSection
    }

    @ViewBuilder private func importedSession(_ entry: WorkoutHistoryEntry) -> some View {
        Section {
            LabeledContent("Activity", value: activityName(entry.revision.activity))
            if let span = PersonalJournal.span(entry) {
                LabeledContent("Started", value: local(span.start))
                LabeledContent("Ended", value: local(span.end))
            }
            if let seconds = entry.evidenceTiming?.durationSeconds {
                LabeledContent("Duration", value: healthDuration(seconds)).accessibilityIdentifier(
                    "personal.health.duration")
            }
            if let facts { WorkoutFactRows(facts: facts) }
            if entry.sourceRemoved {
                Label(
                    "Removed from Apple Health. Your entry stays in Pulse.",
                    systemImage: "info.circle"
                )
                .font(.footnote).foregroundStyle(.secondary)
            }
            Picker("How it felt", selection: $feeling) {
                Text("Unspecified").tag(nil as WorkoutFeeling?)
                ForEach([WorkoutFeeling.easy, .steady, .hard], id: \.self) { option in
                    Text(option.rawValue.capitalized).tag(Optional(option))
                }
            }.accessibilityIdentifier("personal.feeling")
        } header: {
            FormHeader("From Apple Health")
        }
    }

    @ViewBuilder private func possibleMatches(_ entry: WorkoutHistoryEntry) -> some View {
        Section {
            ForEach(matches) { match in
                switch match {
                case .entry(let existing):
                    Button {
                        markDuplicate(entry, of: existing)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Same workout as my entry")
                            Text(entrySummary(existing)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("personal.health.duplicate")
                case .plan(let item):
                    Toggle(
                        isOn: Binding(
                            get: { selectedPlan == item.session.id },
                            set: { selectedPlan = $0 ? item.session.id : nil })
                    ) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Count it for my planned session")
                            Text(planSummary(item)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("personal.health.plan")
                case .recording(let other, let app):
                    if entry.revision.phase == .review && other.revision.phase == .review {
                        Toggle(
                            isOn: Binding(
                                get: { combine == other.id }, set: { combine = $0 ? other.id : nil }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Combine with \(app)")
                                Text(entrySummary(other) + ". Counts once.").font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }.accessibilityIdentifier("personal.health.combine")
                    } else {
                        Button {
                            combineSaved(entry, other)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Combine with \(app)")
                                Text(entrySummary(other) + ". Counts once.").font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }.accessibilityIdentifier("personal.health.combineSaved")
                    }
                }
            }
        } header: {
            FormHeader("Possible match")
        } footer: {
            Text(
                "Combined workouts count once. You can undo this in Review workouts. Leave these alone if they were separate workouts."
            ).foregroundStyle(PulseTheme.muted)
        }
    }

    private func entrySummary(_ entry: WorkoutHistoryEntry) -> String {
        let start = personalInstant(entry.revision.startedAt).map(local) ?? entry.revision.startedAt
        return activityName(entry.revision.activity) + " · " + start
    }

    private func planSummary(_ item: TrainingPlanItem) -> String {
        let start = personalInstant(item.session.start).map(local) ?? item.session.start
        return activityName(item.session.activity) + " · " + start
    }

    private func local(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = editorZone
        return date.formatted(style)
    }

    private func markDuplicate(_ entry: WorkoutHistoryEntry, of existing: WorkoutHistoryEntry) {
        do {
            try journal.markHealthDuplicate(entry, of: existing)
            onSave()
        } catch { self.error = personalMessage(error) }
    }

    private func combineSaved(_ entry: WorkoutHistoryEntry, _ other: WorkoutHistoryEntry) {
        do {
            if entry.revision.phase == .review {
                try journal.markHealthDuplicate(entry, of: other)
            } else if other.revision.phase == .review {
                try journal.markHealthDuplicate(other, of: entry)
            } else {
                try journal.combineSaved(entry, other)
            }
            onSave()
        } catch { self.error = personalMessage(error) }
    }

    private var chosenRecording: WorkoutHistoryEntry? {
        for match in matches {
            if case .recording(let other, _) = match, other.id == combine { return other }
        }
        return nil
    }

    /// Another app's copy is still waiting and the owner has not said whether it is the same workout.
    private var unansweredRecording: String? {
        guard imported?.revision.phase == .review, combine == nil, !keepBoth else { return nil }
        for match in matches {
            if case .recording(let other, _) = match, other.revision.phase == .review {
                return other.id
            }
        }
        return nil
    }

    private var chosenPlan: TrainingPlanItem? {
        for match in matches {
            if case .plan(let item) = match, item.session.id == selectedPlan { return item }
        }
        return nil
    }

    @ViewBuilder private var manualSession: some View {
        Section {
            Picker("Activity", selection: $activity) {
                ForEach(
                    [
                        WorkoutActivity.strength, .walk, .run, .hybrid, .soccer, .stairStepper,
                        .other,
                    ], id: \.self
                ) {
                    Text(activityName($0)).tag($0)
                }
            }.accessibilityIdentifier("personal.activity")
            Picker("How it felt", selection: $feeling) {
                Text("Unspecified").tag(nil as WorkoutFeeling?)
                ForEach([WorkoutFeeling.easy, .steady, .hard], id: \.self) { option in
                    Text(option.rawValue.capitalized).tag(Optional(option))
                }
            }.accessibilityIdentifier("personal.feeling")
            DatePicker("Started", selection: $instant, in: ...upperBound(retaining: storedStart))
                .accessibilityIdentifier("personal.started")
            LabeledContent("Minutes") {
                TextField("Optional", text: $duration).multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad).accessibilityLabel("Minutes").accessibilityIdentifier(
                        "personal.duration")
            }
        } header: {
            FormHeader("Session")
        }
    }

    @ViewBuilder private var exerciseSection: some View {
        Section {
            ForEach($exercises) { $exercise in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(exercise.name).font(.headline)
                        Spacer()
                        Button {
                            exercises.removeAll { $0.id == exercise.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Remove " + exercise.name)
                    }
                    LabeledContent("Reps") {
                        TextField("Optional", text: $exercise.repetitions).multilineTextAlignment(
                            .trailing
                        )
                        .keyboardType(.numberPad).accessibilityLabel("Repetitions")
                    }
                    LabeledContent("Load (kg)") {
                        TextField("Optional", text: $exercise.kilograms).multilineTextAlignment(
                            .trailing
                        )
                        .keyboardType(.decimalPad).accessibilityLabel("Load in kilograms")
                    }
                }
            }
            Button {
                picking = true
            } label: {
                Label("Add exercises", systemImage: "plus")
            }
            .accessibilityIdentifier("personal.exercise")
            if custom != nil {
                TextField(
                    "Custom exercise name",
                    text: Binding(get: { custom ?? "" }, set: { custom = $0 }))
                Button("Add custom exercise") {
                    exercises.append(
                        .init(
                            name: (custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                            catalogID: nil))
                    custom = nil
                }.disabled((custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel custom exercise") { custom = nil }
            }
        } header: {
            FormHeader("Exercises")
        }
    }

    @ViewBuilder private var measurement: some View {
        Section {
            TextField("Weight", text: $weight).keyboardType(.decimalPad).accessibilityIdentifier(
                "personal.weight")
            Picker("Unit", selection: $unit) {
                Text("Kilograms").tag(BodyWeightUnit.kg)
                Text("Pounds").tag(BodyWeightUnit.lb)
            }.pickerStyle(.segmented)
            DatePicker("Measured", selection: $instant, in: ...journal.now())
        } header: {
            FormHeader("Measurement")
        }
    }

    @ViewBuilder private var morning: some View {
        Section {
            Text(morningDay).font(.subheadline)
            Picker("Energy", selection: $energy) {
                ForEach(1...5, id: \.self) { rating in Text(String(rating)).tag(Optional(rating)) }
            }.pickerStyle(.segmented).accessibilityIdentifier("personal.energy")
            Text("1 is lowest. 5 is highest.").foregroundStyle(.secondary).font(.footnote)
        } header: {
            FormHeader("Morning energy")
        }
        Section {
            Toggle("Include bedtime", isOn: $includeBed).accessibilityIdentifier(
                "personal.includeBed")
            if includeBed {
                DatePicker(
                    "Estimated bedtime", selection: $bed,
                    in: ...upperBound(retaining: storedMorning?.estimatedBedtime))
            }
            Toggle("Include wake time", isOn: $includeWake).accessibilityIdentifier(
                "personal.includeWake")
            if includeWake {
                DatePicker(
                    "Estimated wake time", selection: $wake,
                    in: ...upperBound(retaining: storedMorning?.estimatedWakeTime))
            }
        } header: {
            FormHeader("Sleep estimates")
        }
    }

    private var morningDay: String {
        if case .morning(let old) = route, let old { return old.entry.morningDay }
        return SleepEnergyCalendar.dayString(instant, zone: editorZone)
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = editorZone
        return formatter.string(from: date)
    }

    private var storedStart: String? {
        if case .workout(let old, _) = route { return old?.revision.startedAt }
        return nil
    }

    private var storedMorning: SleepEnergyEntry? {
        if case .morning(let old) = route { return old?.entry }
        return nil
    }

    private func upperBound(retaining stored: String?) -> Date {
        let now = journal.now()
        return max(now, stored.flatMap(personalInstant) ?? now)
    }

    private func checkedTimestamp(_ date: Date, retaining stored: String?, asOf now: Date) throws
        -> String
    {
        if let stored, personalInstant(stored) == date { return stored }
        guard date <= now else {
            throw WorkoutError("future-entry", "Choose a time at or before the current time.")
        }
        return timestamp(date)
    }

    private func save() {
        do {
            let captured = journal.now()
            switch route {
            case .workout(let old, let plan):
                guard custom == nil else {
                    throw WorkoutError(
                        "unfinished", "Add or cancel the custom exercise before saving.")
                }
                if let imported {
                    // The Apple Health summary is fixed. Review confirms it; later edits change details only.
                    let rows = try exercises.map { try $0.value() }
                    if unansweredRecording != nil {
                        askingAboutRecordings = true
                        return
                    }
                    if imported.revision.phase == .review {
                        try journal.confirmHealthWorkout(
                            imported, exercises: rows, feeling: feeling,
                            plan: chosenPlan, actionID: actionID, combineWith: chosenRecording)
                    } else if rows != imported.revision.exercises
                        || feeling != imported.revision.feeling
                    {
                        try journal.apply(
                            WorkoutCommand.correctWatch(
                                commandId: actionID, sessionId: imported.id,
                                expectedRevision: imported.revision.version, exercises: rows,
                                feeling: feeling))
                    }
                    onSave()
                    return
                }
                let minutes = Int(duration)
                guard duration.isEmpty || (minutes ?? 0) > 0 else {
                    throw WorkoutError("duration", "Enter a positive whole number of minutes.")
                }
                let rows = try exercises.map { try $0.value() }
                let stamp = try checkedTimestamp(instant, retaining: storedStart, asOf: captured)
                let command: WorkoutCommand
                if let old {
                    let prior = old.revision
                    if activity == prior.activity, stamp == prior.startedAt,
                        minutes == prior.durationMinutes,
                        rows == prior.exercises, feeling == prior.feeling
                    {
                        onSave()
                        return
                    }
                    command = try .correctManual(
                        commandId: actionID, sessionId: old.id,
                        expectedRevision: old.revision.version,
                        activity: activity, startedAt: stamp, durationMinutes: minutes,
                        exercises: rows, feeling: feeling)
                } else {
                    command = try .saveManual(
                        commandId: actionID, sessionId: entryID, activity: activity,
                        startedAt: stamp, durationMinutes: minutes, exercises: rows,
                        feeling: feeling)
                }
                if let plan {
                    _ = try journal.complete(plan, workout: command, actionID: planActionID)
                } else {
                    _ = try journal.apply(command)
                }
            case .weight:
                let entry = try BodyWeightEntry(
                    measurementID: entryID,
                    measuredAt: checkedTimestamp(instant, retaining: nil, asOf: captured),
                    measuredDay: SleepEnergyCalendar.dayString(instant, zone: editorZone),
                    timeZone: PersonalJournal.storedZoneID(editorZone),
                    value: weight.replacingOccurrences(of: ",", with: "."), unit: unit)
                _ = try journal.apply(BodyWeightCommand.record(actionID: actionID, entry: entry))
            case .morning(let old):
                guard let energy else { return }
                let day = morningDay
                let entry = try SleepEnergyEntry(
                    morningDay: day,
                    timeZone: old?.entry.timeZone ?? PersonalJournal.storedZoneID(editorZone),
                    energy: energy,
                    estimatedBedtime: includeBed
                        ? checkedTimestamp(
                            bed, retaining: old?.entry.estimatedBedtime, asOf: captured) : nil,
                    estimatedWakeTime: includeWake
                        ? checkedTimestamp(
                            wake, retaining: old?.entry.estimatedWakeTime, asOf: captured) : nil)
                let command: SleepEnergyCommand
                if let old {
                    if old.entry == entry {
                        onSave()
                        return
                    }
                    command = try .correct(
                        actionID: actionID, morningDay: day, expectedRevision: old.revision,
                        entry: entry)
                } else {
                    command = try .record(actionID: actionID, entry: entry)
                }
                _ = try journal.apply(command)
            }
            onSave()
        } catch { self.error = personalMessage(error) }
    }
}

/// A form section title in the app's text gray, which keeps contrast on the paper background.
private struct FormHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).foregroundStyle(PulseTheme.muted) }
}
