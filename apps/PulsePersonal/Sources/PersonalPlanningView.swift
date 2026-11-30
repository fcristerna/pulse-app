import SwiftUI

private func planTime(_ date: Date, in zone: TimeZone, showDate: Bool = false) -> String {
    var style = Date.FormatStyle(date: showDate ? .abbreviated : .omitted, time: .shortened)
    style.timeZone = zone
    return date.formatted(style)
}

private func planInterval(_ start: String, _ end: String, in zone: TimeZone) -> String {
    guard let a = personalInstant(start), let b = personalInstant(end) else {
        return start + " – " + end
    }
    return planTime(a, in: zone, showDate: true) + " – " + planTime(b, in: zone)
}

struct PersonalPlanRow: View {
    let item: TrainingPlanItem
    let zone: TimeZone
    let asOf: Date

    private var visibleWorkout: WorkoutHistoryEntry? {
        guard let workout = item.workout, let start = personalInstant(workout.revision.startedAt),
            start <= asOf
        else { return nil }
        return workout
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(activityName(item.session.activity)).font(.headline)
            Text("Planned · " + planInterval(item.session.start, item.session.end, in: zone)).font(
                .subheadline)
            Text(item.isCancelled ? "Cancelled" : visibleWorkout == nil ? "Accepted" : "Completed")
                .font(.subheadline.weight(.medium))
            if let workout = visibleWorkout {
                if let actual = personalInstant(workout.revision.startedAt),
                    actual != personalInstant(item.session.start)
                {
                    Text("Trained · " + planTime(actual, in: zone, showDate: true)).font(
                        .subheadline)
                }
                if !workout.revision.exercises.isEmpty {
                    Text(workout.revision.exercises.map(\.name).joined(separator: ", ")).font(
                        .subheadline)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct PersonalPlanDetail: View {
    let journal: PersonalJournal
    let initial: TrainingPlanItem
    let history: [WorkoutHistoryEntry]
    let changed: () -> Void
    @State private var route: PersonalRoute?
    @State private var item: TrainingPlanItem?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error)
                Button("Try again", action: reload)
            } else if let item {
                Section("Planned session") {
                    PersonalPlanRow(item: item, zone: journal.zone(), asOf: journal.now())
                    LabeledContent("Time zone", value: journal.zone().identifier)
                }
                if let actual = item.workout {
                    Section("Workout") {
                        if let start = personalInstant(actual.revision.startedAt),
                            start > journal.now()
                        {
                            Text("The linked workout is dated after the current device time.")
                                .foregroundStyle(.secondary)
                        }
                        Button("Open linked workout") { route = .workout(actual) }
                            .accessibilityIdentifier("personal.openLinkedWorkout")
                    }
                } else if !item.isCancelled {
                    Section {
                        Button("Log this workout") { route = .workout(nil, plan: item) }
                            .accessibilityIdentifier("personal.startPlanned")
                    } footer: {
                        Text("Record when you trained and which exercises you did.")
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Plan details")
        .onAppear(perform: reload)
        .sheet(item: $route) { selection in
            PersonalForm(journal: journal, route: selection, history: history) {
                route = nil
                changed()
                reload()
            }.modifier(PersonalPrivacyShield())
        }
    }

    private func reload() {
        do {
            guard let fresh = try journal.plan(id: initial.session.id) else {
                throw WorkoutError("plan-missing", "This session is no longer in the plan.")
            }
            item = fresh
            error = nil
        } catch { self.error = personalMessage(error) }
    }
}

struct PersonalPlanningView: View {
    let journal: PersonalJournal
    let history: [WorkoutHistoryEntry]
    let changed: () -> Void
    @State private var selected: Date
    @State private var zone: TimeZone
    @State private var state: PersonalPlanningDay?
    @State private var availabilityEdited = false
    @State private var availableFrom: Date
    @State private var availableUntil: Date
    @State private var classFrom: Date
    @State private var classUntil: Date
    @State private var kind = TrainingKind.strength
    @State private var minutes = 45
    @State private var proposal: PersonalProposal?
    @State private var noSlot = false
    @State private var error: String?
    @State private var status: String?
    @State private var acceptID = UUID().uuidString
    @State private var classID = UUID().uuidString
    @State private var availabilityID = UUID().uuidString
    @Environment(\.scenePhase) private var phase

    init(journal: PersonalJournal, history: [WorkoutHistoryEntry], changed: @escaping () -> Void) {
        self.journal = journal
        self.history = history
        self.changed = changed
        let now = journal.now(), zone = journal.zone()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let initialDay =
            calendar.component(.hour, from: now) >= 15
            ? (calendar.date(byAdding: .day, value: 1, to: now) ?? now) : now
        _selected = State(initialValue: initialDay)
        _zone = State(initialValue: zone)
        let interval = Self.defaults(initialDay, in: zone, now: now)
        _availableFrom = State(initialValue: interval.0)
        _availableUntil = State(initialValue: interval.2)
        _classFrom = State(initialValue: interval.0)
        _classUntil = State(initialValue: interval.1)
    }

    private static func defaults(_ date: Date, in zone: TimeZone, now: Date) -> (Date, Date, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hour =
            calendar.isDate(date, inSameDayAs: now)
            ? min(21, max(9, calendar.component(.hour, from: now) + 1)) : 9
        let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
        let end =
            calendar.date(byAdding: .hour, value: 1, to: start) ?? start.addingTimeInterval(3600)
        let availableEnd =
            calendar.date(byAdding: .hour, value: 1, to: end) ?? end.addingTimeInterval(3600)
        return (start, end, availableEnd)
    }

    var body: some View {
        Form {
            Section {
                DatePicker("Planning day", selection: $selected, displayedComponents: .date)
                    .accessibilityIdentifier("personal.planningDay")
                LabeledContent("Time zone", value: zone.identifier)
            }
            if let state {
                availabilitySection(state)
                classesSection(state)
                proposalSection
                if !state.plans.isEmpty {
                    Section("Planned sessions") {
                        ForEach(state.plans, id: \.session.id) { item in
                            NavigationLink {
                                PersonalPlanDetail(
                                    journal: journal, initial: item, history: history,
                                    changed: {
                                        reload()
                                        changed()
                                    })
                            } label: {
                                PersonalPlanRow(item: item, zone: zone, asOf: journal.now())
                            }
                            .accessibilityIdentifier("personal.schedulePlan." + item.session.id)
                        }
                    }
                }
            } else if error == nil {
                ProgressView("Opening schedule")
            }
            if let status { Section { Text(status).foregroundStyle(.secondary) } }
        }
        .navigationTitle("Schedule")
        .environment(\.timeZone, zone)
        .onAppear { reload() }
        .onChange(of: selected) { _, _ in changeDay() }
        .onChange(of: kind) { _, _ in invalidateProposal() }
        .onChange(of: minutes) { _, _ in invalidateProposal() }
        .onChange(of: phase) { _, next in if next == .active { foreground() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            foreground()
        }
        .alert(
            "Schedule unavailable",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .toolbar {
            if state == nil { Button("Reload") { reload() } }
        }
    }

    private func availabilitySection(_ day: PersonalPlanningDay) -> some View {
        Section("Training availability") {
            if let window = day.availability.report?.windows.first {
                LabeledContent("Confirmed", value: planInterval(window.start, window.end, in: zone))
                    .accessibilityIdentifier("personal.confirmedAvailability")
            } else {
                Text(
                    day.availability.isExplicitlyEmpty
                        ? "No training time available." : "No availability confirmed."
                )
                .foregroundStyle(.secondary)
            }
            timePicker(
                "Available from", editedAvailability($availableFrom), "personal.availableFrom")
            timePicker("Until", editedAvailability($availableUntil), "personal.availableUntil")
            Button(day.availability.isConfirmed ? "Update availability" : "Confirm availability") {
                perform {
                    try journal.saveAvailability(
                        on: selected, start: availableFrom, end: availableUntil,
                        expectedRevision: day.availability.latestRevision?.revision,
                        actionID: availabilityID)
                    availabilityEdited = false
                    availabilityID = UUID().uuidString
                    status = "Availability saved."
                }
            }
            .disabled(
                day.availability.report?.windows.contains {
                    personalInstant($0.start) == availableFrom
                        && personalInstant($0.end) == availableUntil
                } == true
            )
            .accessibilityIdentifier("personal.saveAvailability")
        }
    }

    private func classesSection(_ day: PersonalPlanningDay) -> some View {
        Section {
            ForEach(day.classes, id: \.id) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.isCancelled ? "Cancelled class" : "Scheduled class").font(.headline)
                    Text(planTime(entry.start, in: zone) + " – " + planTime(entry.end, in: zone))
                        .font(.subheadline)
                    if !entry.isCancelled {
                        Button("Cancel this class") {
                            perform {
                                try journal.cancelClass(id: entry.id); status = "Class cancelled."
                            }
                        }.buttonStyle(.borderless).accessibilityIdentifier(
                            "personal.cancelClass." + entry.id)
                    }
                }.padding(.vertical, 3)
            }
            timePicker("Class starts", $classFrom, "personal.classFrom")
            timePicker("Ends", $classUntil, "personal.classUntil")
            Button("Add class") {
                perform {
                    try journal.addClass(id: classID, start: classFrom, end: classUntil)
                    classID = UUID().uuidString
                    status = "Class added."
                }
            }
            .disabled(
                day.classes.contains {
                    !$0.isCancelled && $0.start == classFrom && $0.end == classUntil
                }
            )
            .accessibilityIdentifier("personal.addClass")
        } header: {
            Text("Classes")
        } footer: {
            Text("Scheduled classes block training time. Cancel a class to free its time.")
        }
    }

    private var proposalSection: some View {
        Section("Training proposal") {
            Picker("Activity", selection: $kind) {
                ForEach(TrainingKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.accessibilityIdentifier("personal.planKind")
            Stepper("\(minutes) minutes", value: $minutes, in: 15...180, step: 5)
                .accessibilityIdentifier("personal.planMinutes")
            Button("Find a session") {
                invalidateProposal()
                do {
                    proposal = try journal.propose(on: selected, kind: kind, minutes: minutes)
                    noSlot = proposal == nil
                } catch { self.error = personalMessage(error) }
            }.disabled(availabilityEdited).accessibilityIdentifier("personal.propose")
            if availabilityEdited {
                Text(
                    state?.availability.isConfirmed == true
                        ? "Update availability to find a session with your changed times."
                        : "Confirm availability to find a session with these times."
                )
                .foregroundStyle(.secondary).accessibilityIdentifier("personal.pendingAvailability")
            } else if let proposal {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Proposed " + activityName(proposal.session.activity).lowercased()).font(
                        .headline)
                    Text(planInterval(proposal.session.start, proposal.session.end, in: zone))
                }.accessibilityElement(children: .combine).accessibilityIdentifier(
                    "personal.proposedTime")
                Button("Accept session") {
                    perform {
                        _ = try journal.accept(proposal, actionID: acceptID)
                        status = "Session accepted."
                    }
                }.accessibilityIdentifier("personal.accept")
            } else if noSlot {
                Text(
                    "No open time fits this session. Adjust the availability, classes or duration."
                )
                .foregroundStyle(.secondary).accessibilityIdentifier("personal.noSlot")
            }
        }
    }

    private func editedAvailability(_ value: Binding<Date>) -> Binding<Date> {
        Binding(
            get: { value.wrappedValue },
            set: { next in
                guard next != value.wrappedValue else { return }
                value.wrappedValue = next
                let saved = state?.availability.report?.windows.first
                availabilityEdited =
                    saved.flatMap { personalInstant($0.start) } != availableFrom
                    || saved.flatMap { personalInstant($0.end) } != availableUntil
                invalidateProposal()
            })
    }

    private func timePicker(_ title: String, _ selection: Binding<Date>, _ id: String) -> some View
    {
        DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
            .accessibilityIdentifier(id)
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            invalidateProposal(clearStatus: false)
            reload()
            changed()
        } catch {
            if (error as? WorkoutError)?.code == "stale-personal-proposal" {
                invalidateProposal()
                availabilityEdited = false
                reload()
                changed()
            }
            self.error = personalMessage(error)
        }
    }

    private func invalidateProposal(clearStatus: Bool = true) {
        proposal = nil
        noSlot = false
        acceptID = UUID().uuidString
        if clearStatus { status = nil }
    }

    private func changeDay() {
        availabilityEdited = false
        let interval = Self.defaults(selected, in: zone, now: journal.now())
        availableFrom = interval.0
        availableUntil = interval.2
        classFrom = interval.0
        classUntil = interval.1
        classID = UUID().uuidString
        availabilityID = UUID().uuidString
        invalidateProposal()
        reload()
    }

    private func foreground() {
        let currentZone = journal.zone()
        if currentZone.identifier != zone.identifier {
            zone = currentZone
            changeDay()
        } else {
            invalidateProposal()
            reload()
        }
    }

    private func reload() {
        do {
            let latest = try journal.planning(on: selected)
            state = latest
            if !availabilityEdited, let window = latest.availability.report?.windows.first,
                let start = personalInstant(window.start), let end = personalInstant(window.end)
            {
                availableFrom = start
                availableUntil = end
            }
        } catch {
            state = nil
            self.error = personalMessage(error)
        }
    }
}
