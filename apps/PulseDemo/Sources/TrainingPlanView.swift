import SwiftUI

@MainActor
struct TrainingPlanView: View {
    @ObservedObject var model: WorkoutLogModel
    let onBack: () -> Void
    let onLogPlan: (String) -> Void
    let onOpenAvailability: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var windowEditor: TrainingWindowSelection?
    @State private var moving: TrainingPlanItemSelection?
    @State private var cancelling: TrainingPlanItemSelection?
    @State private var strengthCount = 2
    @State private var hybridCount = 2
    @State private var walkCount = 0

    private var state: TrainingPlanState? { model.planningSnapshot }
    private var zone: String { state?.timeZone ?? "America/Mazatlan" }
    private var items: [TrainingPlanItem] {
        (model.plannedWeek?.items ?? []).sorted { $0.session.start < $1.session.start }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(action: onBack)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    introduction
                    if let state {
                        if !items.isEmpty { acceptedPlans }
                        Button(action: onOpenAvailability) {
                            Label("Weekly availability", systemImage: "calendar.badge.clock")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(PulseSecondaryButtonStyle())
                        .accessibilityIdentifier("durable-availability")
                        availability(state)
                        requestControls
                        if let error = model.planningError {
                            Text(error).font(.body).foregroundStyle(PulseTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("planning-error")
                        }
                        suggestions
                    } else {
                        ProgressView("Opening the sample week…")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("training-plan-scroll")
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .onAppear(perform: loadRequestCounts)
        .onChange(of: model.planningSnapshot?.weekStart) { _, _ in loadRequestCounts() }
        .sheet(item: $windowEditor) { selected in
            if let state {
                TrainingWindowEditor(
                    title: selected.window == nil ? "Add availability" : "Edit availability",
                    weekStart: state.weekStart, timeZone: zone,
                    day: selected.window?.day ?? state.asOfDay,
                    start: selected.window?.start ?? "09:00", end: selected.window?.end ?? "10:30",
                    kinds: selected.window?.kinds ?? [.strength, .hybrid, .walk],
                    isSaving: model.isPlanning, error: model.planningError
                ) { day, start, end, kinds in
                    let window = PlannerAvailabilityWindow(
                        id: selected.id, day: day, start: start, end: end, kinds: kinds)
                    await model.saveAvailability(window)
                    return model.planningError == nil
                }
                .environment(\.dynamicTypeSize, dynamicTypeSize)
            }
        }
        .sheet(item: $moving) { selected in
            if let state, let date = TrainingPlanFormat.instant(selected.item.session.start),
                let end = TrainingPlanFormat.instant(selected.item.session.end)
            {
                TrainingWindowEditor(
                    title: "Move planned workout", weekStart: state.weekStart, timeZone: zone,
                    day: TrainingPlanFormat.day(date, zone: zone),
                    start: TrainingPlanFormat.time(date, zone: zone),
                    end: TrainingPlanFormat.time(end, zone: zone), showKinds: false,
                    isSaving: model.isPlanning, error: model.planningError
                ) { day, start, end, _ in
                    await model.movePlan(
                        id: selected.item.session.id, day: day, start: start, end: end)
                    return model.planningError == nil
                }
                .environment(\.dynamicTypeSize, dynamicTypeSize)
            }
        }
        .confirmationDialog(
            "Cancel this plan?",
            isPresented: Binding(
                get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }),
            titleVisibility: .visible
        ) {
            if let selected = cancelling {
                Button("Cancel plan", role: .destructive) {
                    Task {
                        await model.cancelPlan(id: selected.item.session.id); cancelling = nil
                    }
                }
                .accessibilityIdentifier("confirm-cancel-plan")
            }
            Button("Keep plan", role: .cancel) { cancelling = nil }
        } message: {
            Text("This keeps the plan in your week as cancelled. It does not record a workout.")
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sample week · February 2035").font(.subheadline).foregroundStyle(PulseTheme.muted)
                .accessibilityIdentifier("training-plan-context")
            Text("Plan training").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            if let state {
                Text("Week of " + TrainingPlanFormat.dayLabel(state.weekStart, zone: zone))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                Text("Next strength session: " + state.nextStrength.rawValue.capitalized)
                    .font(.body.weight(.medium)).accessibilityIdentifier("next-strength-focus")
            }
            Text(
                "Start with the time you have. A suggestion becomes a plan only when you accept it."
            )
            .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
        }
    }

    private func availability(_ state: TrainingPlanState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your availability").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            Button {
                windowEditor = TrainingWindowSelection(window: nil)
            } label: {
                Label("Add availability", systemImage: "plus").frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isPlanning)
            .accessibilityIdentifier("add-availability")
            if state.availability.isEmpty {
                Text("Add a time window for this week, even if you only know about today.")
                    .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("availability-empty")
            }
            ForEach(
                state.availability.sorted { ($0.day, $0.start, $0.id) < ($1.day, $1.start, $1.id) },
                id: \.id
            ) { window in
                HStack(spacing: 12) {
                    Button {
                        windowEditor = TrainingWindowSelection(window: window)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(TrainingPlanFormat.dayLabel(window.day, zone: zone)).font(
                                .body.weight(.semibold))
                            Text(window.start + "–" + window.end).font(.body).monospacedDigit()
                            Text(
                                window.kinds.map(TrainingPlanFormat.kindTitle).joined(
                                    separator: ", ")
                            )
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true).frame(
                            maxWidth: .infinity, alignment: .leading
                        )
                        .padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("edit-availability-" + window.id)
                    Button {
                        Task { await model.removeAvailability(id: window.id) }
                    } label: {
                        Image(systemName: "minus.circle").font(.title3).frame(width: 44, height: 52)
                    }
                    .buttonStyle(.plain).disabled(model.isPlanning)
                    .accessibilityLabel(
                        "Remove availability on "
                            + TrainingPlanFormat.dayLabel(window.day, zone: zone)
                    )
                    .accessibilityIdentifier("remove-availability-" + window.id)
                }
                PulseRule()
            }
        }
    }

    private var requestControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sessions to fit").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            requestCounter("Strength", count: $strengthCount, id: "strength")
            requestCounter("Hybrid class", count: $hybridCount, id: "hybrid")
            requestCounter("Walk / cardio", count: $walkCount, id: "walk")
            Text(
                "Accepted plans stay in place when you refresh suggestions. Class times in this sample week are not a connected gym schedule."
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
            Button {
                Task {
                    await model.savePlanningRequests(
                        strength: strengthCount, hybrid: hybridCount, walk: walkCount)
                    if model.planningError == nil { await model.generatePlan() }
                }
            } label: {
                HStack(spacing: 10) {
                    if model.isPlanning { ProgressView().tint(PulseTheme.actionInk) }
                    Text(model.isPlanning ? "Planning…" : "Find options")
                }
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(model.isPlanning || model.plannedWeek == nil)
            .accessibilityIdentifier("generate-plan")
        }
    }

    private func requestCounter(_ title: String, count: Binding<Int>, id: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.body).fixedSize(horizontal: false, vertical: true)
                    requestCountControls(title, count: count, id: id)
                }
            } else {
                HStack(spacing: 16) {
                    Text(title).font(.body).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    requestCountControls(title, count: count, id: id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request-" + id)
    }

    private func requestCountControls(_ title: String, count: Binding<Int>, id: String) -> some View
    {
        HStack(spacing: 12) {
            Button {
                count.wrappedValue = max(0, count.wrappedValue - 1)
            } label: {
                Image(systemName: "minus").frame(minWidth: 20)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .disabled(model.isPlanning || count.wrappedValue == 0)
            .accessibilityLabel("Decrease " + title + " sessions")
            .accessibilityValue("Currently \(count.wrappedValue)")
            .accessibilityIdentifier("request-" + id + "-decrease")
            Text(String(count.wrappedValue)).font(.body).monospacedDigit().frame(minWidth: 32)
                .accessibilityLabel(title + " sessions")
                .accessibilityValue(String(count.wrappedValue))
                .accessibilityIdentifier("request-" + id + "-count")
            Button {
                count.wrappedValue = min(4, count.wrappedValue + 1)
            } label: {
                Image(systemName: "plus").frame(minWidth: 20)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .disabled(model.isPlanning || count.wrappedValue == 4)
            .accessibilityLabel("Increase " + title + " sessions")
            .accessibilityValue("Currently \(count.wrappedValue)")
            .accessibilityIdentifier("request-" + id + "-increase")
        }
    }

    @ViewBuilder private var suggestions: some View {
        if let proposal = model.planProposal {
            VStack(alignment: .leading, spacing: 20) {
                Text("Options for your week").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                    .isHeader
                )
                .accessibilityIdentifier("planning-options")
                ForEach(proposal.notes, id: \.self) { note in
                    Text(note).font(.subheadline).foregroundStyle(PulseTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(
                    proposal.suggestions.sorted { $0.placement.startUTC < $1.placement.startUTC },
                    id: \.id
                ) { suggestion in
                    suggestionCard(suggestion)
                    PulseRule()
                }
            }
        }
    }

    private func suggestionCard(_ suggestion: TrainingPlanSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(suggestion.title).font(PulseTheme.sectionTitle).fixedSize(
                horizontal: false, vertical: true)
            Text(
                TrainingPlanFormat.dayLabel(suggestion.day, zone: zone) + " · " + suggestion.start
                    + "–" + suggestion.end
            )
            .font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            Text("\(suggestion.minutes) min planned").font(.subheadline).foregroundStyle(
                PulseTheme.muted)
            ForEach(suggestion.explanation, id: \.self) { reason in
                Text(reason).font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            }
            Button("Accept plan") { Task { await model.acceptSuggestion(id: suggestion.id) } }
                .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isPlanning)
                .accessibilityIdentifier("accept-plan-" + suggestion.id)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier(
            "suggestion-" + suggestion.id)
    }

    private var acceptedPlans: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Your plans").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            ForEach(items, id: \.session.id) { item in
                TrainingPlanItemView(
                    item: item, zone: zone, isBusy: model.isPlanning,
                    onLog: { onLogPlan(item.session.id) },
                    onMove: { moving = TrainingPlanItemSelection(item: item) },
                    onCancel: { cancelling = TrainingPlanItemSelection(item: item) })
                PulseRule()
            }
        }
    }

    private func loadRequestCounts() {
        guard let state else { return }
        strengthCount = state.requests.filter { $0.kind == .strength }.count
        hybridCount = state.requests.filter { $0.kind == .hybrid }.count
        walkCount = state.requests.filter { $0.kind == .walk }.count
    }
}

struct TrainingWindowSelection: Identifiable {
    let id: String
    let window: PlannerAvailabilityWindow?
    init(window: PlannerAvailabilityWindow?) {
        self.window = window; id = window?.id ?? UUID().uuidString
    }
}

struct TrainingPlanItemSelection: Identifiable {
    let item: TrainingPlanItem
    var id: String { item.session.id }
}

@MainActor
struct TrainingPlanItemView: View {
    let item: TrainingPlanItem
    let zone: String
    let isBusy: Bool
    let onLog: () -> Void
    let onMove: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                item.isCancelled
                    ? "Cancelled"
                    : item.isCompleted
                        ? "Completed"
                        : item.workoutID != nil ? "Linked workout unavailable" : "Planned"
            )
            .font(.subheadline.weight(.semibold)).foregroundStyle(PulseTheme.muted)
            .accessibilityIdentifier("plan-status-" + item.session.id)
            Text(TrainingPlanFormat.sessionTitle(item.session)).font(PulseTheme.sectionTitle)
                .fixedSize(horizontal: false, vertical: true)
            Text(TrainingPlanFormat.sessionTime(item.session, zone: zone)).font(.body)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                    "plan-time-" + item.session.id)
            if let workout = item.workout {
                Text("Actual workout: " + PulseFormat.activity(workout.revision.activity))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("plan-actual-activity-" + item.session.id)
                Text("Logged: " + PulseFormat.start(workout.revision.startedAt))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                Text("Actual duration: " + PulseFormat.duration(workout.revision.durationMinutes))
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("plan-actual-duration-" + item.session.id)
            }
            if !item.isCompleted && !item.isCancelled && item.workoutID == nil {
                Button("Log plan", action: onLog).buttonStyle(PulsePrimaryButtonStyle()).disabled(
                    isBusy
                )
                .accessibilityIdentifier("log-plan-" + item.session.id)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { secondaryActions }
                    VStack(alignment: .leading, spacing: 8) { secondaryActions }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier(
            "planned-session-" + item.session.id)
    }

    @ViewBuilder private var secondaryActions: some View {
        Button("Move", action: onMove).buttonStyle(PulseSecondaryButtonStyle()).disabled(isBusy)
            .accessibilityIdentifier("move-plan-" + item.session.id)
        Button("Cancel plan", action: onCancel).font(.body.weight(.medium)).buttonStyle(.plain)
            .frame(minHeight: 44).disabled(isBusy).accessibilityIdentifier(
                "cancel-plan-" + item.session.id)
    }
}

@MainActor
struct TrainingTodaySummary: View {
    @ObservedObject var model: WorkoutLogModel
    let onOpen: () -> Void
    let onLogPlan: (String) -> Void

    private var next: TrainingPlanItem? {
        model.plannedWeek?.items.filter {
            !$0.isCompleted && !$0.isCancelled && $0.workoutID == nil
        }
        .sorted { $0.session.start < $1.session.start }.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let next {
                Text("Next training").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                    .isHeader)
                Text(TrainingPlanFormat.sessionTitle(next.session)).font(.body.weight(.semibold))
                Text(
                    TrainingPlanFormat.sessionTime(
                        next.session, zone: model.planningSnapshot?.timeZone ?? "America/Mazatlan")
                )
                .font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Button("Log plan") { onLogPlan(next.session.id) }.buttonStyle(
                    PulsePrimaryButtonStyle()
                )
                .accessibilityIdentifier("log-plan-" + next.session.id)
            }
            Button(action: onOpen) {
                Label("Plan training", systemImage: "calendar").frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("training-plan")
        }
    }
}
