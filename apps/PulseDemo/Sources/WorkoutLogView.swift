import SwiftUI
import UIKit

@MainActor
struct WorkoutLogView: View {
    @ObservedObject var model: WorkoutLogModel
    @ObservedObject var diaryModel: SleepEnergyLogModel
    @ObservedObject var pilotModel: PilotRehearsalModel
    @ObservedObject var weeklyReviewModel: WeeklyReviewModel
    @ObservedObject var bodyProgressModel: BodyProgressModel
    @ObservedObject var mealJournalModel: MealJournalModel
    @ObservedObject var habitJournalModel: HabitJournalModel
    @ObservedObject var assistantModel: FactualAssistantModel
    let photoRoot: URL
    let availabilityModel: ManualAvailabilityModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var page: Page = .today
    @State private var editing: WorkoutDraft?
    @State private var detailID: String?
    @State private var savedReceipt: WorkoutReceipt?
    @State private var feedback: String?

    @State private var route: Route?
    @State private var photoSelection: PhotoSelection?
    @State private var pendingPhoto: PhotoSelection?
    @State private var offerPhotoRetry = false
    @State private var photoOpenError = false

    private struct PhotoSelection: Identifiable {
        let id = UUID()
        let day: String
        let model: SamplePhotoJournalModel
    }

    private enum Route {
        case assistant, bodyProgress, meals, habits, strengthTemplates, weeklyReview, sleepEnergy,
            trainingPlan, evidencePeriods, evidenceSources, workoutImport
        case manualAvailability
    }

    private enum Page: String, CaseIterable {
        case today = "Today", history = "History", conditioning = "Conditioning"

        var identifier: String {
            switch self {
            case .today: "today"
            case .history: "history"
            case .conditioning: "conditioning"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let route {
                    destination(route)
                } else if let draft = editing {
                    WorkoutEditorView(
                        model: model, initialDraft: draft,
                        onBack: {
                            editing = nil
                        },
                        onSaved: { receipt in
                            savedReceipt = receipt
                            switch draft.mode {
                            case .correct: feedback = "Changes saved."
                            case .manual, .review, .planned: feedback = "Workout saved."
                            }
                            detailID = receipt.sessionId
                            editing = nil
                        }
                    )
                    .id(draft.id)
                } else if let id = detailID {
                    detail(id)
                } else {
                    overview
                }
            }
            .background(PulseTheme.paper)
            .foregroundStyle(PulseTheme.ink)
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(PulseTheme.ink)
        .fullScreenCover(item: $photoSelection) { selection in
            photoJournal(selection).environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .alert("Resume the pending photo save?", isPresented: $offerPhotoRetry) {
            Button("Resume save") { photoSelection = pendingPhoto }
                .accessibilityIdentifier("photo-resume-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pulse kept the original image so you can retry the same save.")
        }
        .alert("Photo Journal unavailable", isPresented: $photoOpenError) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: feedback) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    @ViewBuilder private func destination(_ location: Route) -> some View {
        switch location {
        case .assistant:
            FactualAssistantView(
                model: assistantModel, onBack: { route = nil },
                onOpenSource: { source in
                    switch source {
                    case .workouts: route = nil; page = .history
                    case .energy: route = .sleepEnergy
                    case .weight: route = .bodyProgress
                    }
                })
        case .bodyProgress:
            BodyProgressView(
                model: bodyProgressModel, onBack: { route = nil }, onOpenPhotos: showPhotos)
        case .meals:
            MealJournalView(
                model: mealJournalModel, onBack: { route = nil }, onOpenPhotos: showPhotos)
        case .habits:
            HabitsView(model: habitJournalModel, onBack: { route = nil })
        case .strengthTemplates:
            StrengthTemplatesView(onBack: { route = nil }, onStartDraft: beginStrengthTemplate)
        case .weeklyReview:
            WeeklyReviewOverview(model: weeklyReviewModel, onBack: { route = nil })
        case .sleepEnergy:
            SleepEnergyView(model: diaryModel, pilotModel: pilotModel, onBack: { route = nil })
        case .trainingPlan:
            TrainingPlanView(
                model: model, onBack: { route = nil }, onLogPlan: beginPlan,
                onOpenAvailability: { route = .manualAvailability })
        case .manualAvailability:
            SavedAvailabilityRoute(
                workout: model, availability: availabilityModel,
                onBack: { route = .trainingPlan })
        case .evidencePeriods:
            EvidencePeriodsView(
                referenceDate: model.evidenceNow, onBack: { route = nil },
                readSnapshot: { try await model.evidencePeriod(in: $0) })
        case .evidenceSources:
            EvidenceSourcesView(model: model) { route = nil }
        case .workoutImport:
            WorkoutImportView(model: model) {
                route = nil
                page = .today
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    compactMasthead
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 20) {
                            PulseBrand()
                            navigationButtons
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        compactMasthead
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(page == .conditioning ? "Sample data only" : "Sample log")
                            .font(.subheadline).foregroundStyle(PulseTheme.muted)
                            .accessibilityIdentifier(
                                page == .conditioning
                                    ? "conditioning-sample-context" : "sample-log-context")
                        Text(page.rawValue).font(PulseTheme.pageTitle).accessibilityAddTraits(
                            .isHeader)
                    }
                    if page == .conditioning {
                        ConditioningView(
                            model: model, onSources: { route = .evidenceSources },
                            onPeriods: { route = .evidencePeriods })
                    } else if model.log == nil {
                        loadingOrError
                    } else {
                        if let error = model.loadError { reloadBanner(error) }
                        if page == .today { todayContent } else { historyContent }
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("workout-log-scroll")
        }
    }

    private var compactMasthead: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                PulseBrand()
                navigationMenu
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                PulseBrand()
                navigationMenu
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 6)
    }

    private var navigationMenu: some View {
        Menu {
            ForEach(Page.allCases, id: \.self) { destination in
                Button {
                    page = destination
                } label: {
                    if page == destination {
                        Label(destination.rawValue, systemImage: "checkmark")
                    } else {
                        Text(destination.rawValue)
                    }
                }
                .accessibilityIdentifier(destination.identifier)
            }
        } label: {
            Label("Views", systemImage: "chevron.up.chevron.down")
                .font(.subheadline.weight(.semibold)).fixedSize()
        }
        .buttonStyle(PulseSecondaryButtonStyle())
        .accessibilityIdentifier("workout-destination-menu")
        .accessibilityLabel("Switch view")
        .accessibilityValue(page.rawValue)
    }

    private var navigationButtons: some View {
        HStack(spacing: 20) {
            ForEach(Page.allCases, id: \.self) { destination in
                Button {
                    page = destination
                } label: {
                    VStack(spacing: 6) {
                        Text(destination.rawValue)
                            .font(.subheadline.weight(page == destination ? .semibold : .regular))
                        Rectangle()
                            .fill(page == destination ? PulseTheme.ink : .clear)
                            .frame(height: 2)
                    }
                    .padding(.top, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(destination.identifier)
                .accessibilityAddTraits(page == destination ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var loadingOrError: some View {
        if let error = model.loadError {
            reloadBanner(error)
        } else {
            HStack(spacing: 12) {
                ProgressView()
                Text("Opening your log…").foregroundStyle(PulseTheme.muted)
            }
            .frame(minHeight: 80)
        }
    }

    private func reloadBanner(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                horizontal: false, vertical: true)
            Button("Reload workouts") { Task { await model.load() } }
                .buttonStyle(PulseSecondaryButtonStyle())
                .accessibilityIdentifier("reload-workouts")
        }
        .accessibilityElement(children: .contain)
    }

    private var todayContent: some View {
        VStack(alignment: .leading, spacing: 28) {
            TrainingTodaySummary(
                model: model, onOpen: { route = .trainingPlan }, onLogPlan: beginPlan)
            if model.plannedWeek?.items.contains(where: {
                !$0.isCompleted && !$0.isCancelled && $0.workoutID == nil
            }) == true {
                manualWorkoutButton.buttonStyle(PulseSecondaryButtonStyle())
            } else {
                manualWorkoutButton.buttonStyle(PulsePrimaryButtonStyle())
            }

            SleepEnergyTodaySummary(model: diaryModel, onOpen: { route = .sleepEnergy })

            Button {
                route = .bodyProgress
            } label: {
                Label("Body Progress", systemImage: "chart.line.uptrend.xyaxis")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("body-progress")
            .accessibilityHint("Open dated weigh-ins and record a measurement")

            Button {
                route = .workoutImport
            } label: {
                Label("Import sample workouts", systemImage: "arrow.down.to.line")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("import-sample-workouts")
            .accessibilityHint("Try synthetic workouts without reading Apple Health")

            if let inbox = model.log?.inbox, !inbox.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(inbox, id: \.id) { entry in
                        VStack(alignment: .leading, spacing: 18) {
                            WatchFacts(entry: entry, testIDs: false)
                            Button("Review workout") { begin(.review(entry)) }
                                .buttonStyle(PulseWatchButtonStyle())
                                .accessibilityIdentifier("review-workout")
                                .accessibilityLabel(
                                    "Review " + PulseFormat.activity(entry.revision.activity)
                                        + " workout")
                        }
                        .padding(20)
                        .background(PulseTheme.watch, in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("inbox-" + entry.id)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("All caught up").font(PulseTheme.sectionTitle)
                    Text("No Watch workouts are waiting for review.")
                        .font(.body).foregroundStyle(PulseTheme.muted)
                }
            }

            Button {
                route = .meals
            } label: {
                Label("Meal Journal", systemImage: "fork.knife")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("meal-journal")
            .accessibilityHint("Log a meal or repeat a saved meal")

            Button {
                showPhotos(nil, "2035-02-22", "America/Mazatlan")
            } label: {
                Label("Photo Journal", systemImage: "photo").frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("sample-photo-journal")

            Button {
                route = .habits
            } label: {
                Label("Habits", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("habit-journal")
            .accessibilityHint("Open daily habit entries and recorded marks")

            if let history = model.log?.history, !history.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Recent workouts").font(PulseTheme.sectionTitle).padding(.bottom, 12)
                    ForEach(Array(history.prefix(3)), id: \.id) { entry in
                        sessionRow(entry)
                        PulseRule()
                    }
                }
            }

            Button {
                route = .weeklyReview
            } label: {
                Label("Weekly Review", systemImage: "calendar")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("weekly-review")
            .accessibilityHint("Open the week's training and morning check-ins")

            Button {
                route = .assistant
            } label: {
                Label("Ask Pulse", systemImage: "text.bubble").frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("assistant-entry")

            Button {
                route = .strengthTemplates
            } label: {
                Label("Strength templates", systemImage: "dumbbell")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle())
            .accessibilityIdentifier("strength-templates")
        }
    }

    private var manualWorkoutButton: some View {
        Button {
            begin(.manual)
        } label: {
            Label("Log workout", systemImage: "plus").frame(
                maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("log-workout")
    }

    private func beginPlan(_ planID: String) {
        guard let draft = model.makePlannedDraft(planID: planID) else {
            route = .trainingPlan; return
        }
        model.clearSaveError()
        feedback = nil
        route = nil
        editing = draft
    }

    private var historyContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let history = model.log?.history, !history.isEmpty {
                ForEach(history, id: \.id) { entry in
                    sessionRow(entry)
                    PulseRule()
                }
            } else {
                Text("Your saved workouts will appear here.")
                    .foregroundStyle(PulseTheme.muted)
                    .padding(.bottom, 20)
                Button("Log workout") { begin(.manual) }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .accessibilityIdentifier("log-workout")
            }
        }
    }

    private func sessionRow(_ entry: WorkoutHistoryEntry) -> some View {
        Button {
            feedback = nil
            detailID = entry.id
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(PulseFormat.activity(entry.revision.activity)).font(.headline)
                    if !entry.revision.exercises.isEmpty {
                        Text(entry.revision.exercises.map(\.name).joined(separator: ", "))
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(
                        PulseFormat.source(entry) + "  •  "
                            + PulseFormat.duration(entry.revision.durationMinutes)
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text(PulseFormat.start(entry.revision.startedAt))
                        .font(.caption).foregroundStyle(PulseTheme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(PulseTheme.muted).accessibilityHidden(true)
            }
            .padding(.vertical, 17)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session-" + entry.id)
        .accessibilityLabel(rowLabel(entry))
    }

    private func rowLabel(_ entry: WorkoutHistoryEntry) -> String {
        ([PulseFormat.activity(entry.revision.activity), PulseFormat.source(entry)]
            + entry.revision.exercises.map(\.name)
            + [PulseFormat.start(entry.revision.startedAt), "Revision \(entry.revision.version)"])
            .joined(separator: ". ")
    }

    private func begin(_ mode: WorkoutDraft.Mode) {
        model.clearSaveError()
        feedback = nil
        editing = WorkoutDraft(mode: mode)
    }

    private func showPhotos(_ parent: SamplePhotoParentReference?, _ day: String, _ zone: String) {
        if let pendingPhoto {
            if pendingPhoto.model.parent == parent {
                photoSelection = pendingPhoto
            } else {
                offerPhotoRetry = true
            }
            return
        }
        do {
            let model = try makePhotoModel(parent: parent, timeZone: zone)
            photoSelection = PhotoSelection(day: day, model: model)
        } catch {
            photoOpenError = true
        }
    }

    private func makePhotoModel(parent: SamplePhotoParentReference?, timeZone: String) throws
        -> SamplePhotoJournalModel
    {
        #if DEBUG
            if CommandLine.arguments.contains("--ui-test-photo-ack-loss"),
                UUID(uuidString: photoRoot.deletingPathExtension().lastPathComponent) != nil
            {
                let port = try SamplePhotoAcknowledgementLossPort(sampleRoot: photoRoot)
                return try SamplePhotoJournalModel(port: port, timeZone: timeZone, parent: parent)
            }
        #endif
        return try SamplePhotoJournalModel(
            sampleRoot: photoRoot, timeZone: timeZone, parent: parent)
    }

    @ViewBuilder private func photoJournal(_ selection: PhotoSelection) -> some View {
        if let journal = try? SamplePhotoJournalView(
            model: selection.model, initialDay: selection.day,
            onBack: {
                guard !selection.model.isWorking else { return }
                pendingPhoto = selection.model.isSaveUnconfirmed ? selection : nil
                photoSelection = nil
            })
        {
            journal
        } else {
            VStack(alignment: .leading, spacing: 18) {
                PulseBackButton { photoSelection = nil }
                Text("The sample photo journal could not open.").font(PulseTheme.sectionTitle)
                Spacer()
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        }
    }

    private func beginStrengthTemplate(_ exercises: [CatalogExercise]) {
        route = nil
        begin(.manual)
        editing?.exercises = exercises.map { ExerciseDraft(name: $0.name, catalogID: $0.id) }
    }

    private func currentEntry(_ id: String) -> WorkoutHistoryEntry? {
        (model.log?.history ?? []).first(where: { $0.id == id })
            ?? (model.log?.inbox ?? []).first(where: { $0.id == id })
    }

    private func canShowCurrent(_ entry: WorkoutHistoryEntry) -> Bool {
        guard let savedReceipt, savedReceipt.sessionId == entry.id else { return true }
        return entry.revision.version >= savedReceipt.revision
    }

    private func detail(_ id: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton { detailID = nil }
                Spacer()
                PulseBrand()
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let feedback { savedFeedback(feedback) }
                    if let entry = currentEntry(id), canShowCurrent(entry) {
                        sessionDetail(entry)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Reload saved workout").font(PulseTheme.pageTitle)
                            Text(
                                model.loadError
                                    ?? "Your workout was saved. Reload to show its current details."
                            )
                            .foregroundStyle(PulseTheme.muted)
                            Button("Reload workouts") { Task { await model.load() } }
                                .buttonStyle(PulseSecondaryButtonStyle())
                                .accessibilityIdentifier("reload-workouts")
                        }
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("session-detail-scroll")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session-detail")
    }

    private func savedFeedback(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.body.weight(.semibold))
            .foregroundStyle(PulseTheme.ink)
            .accessibilityIdentifier("save-feedback")
    }

    private func sessionDetail(_ entry: WorkoutHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Sample log").font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(PulseFormat.activity(entry.revision.activity))
                .font(PulseTheme.pageTitle)
                .accessibilityAddTraits(.isHeader)
            if entry.origin == "apple-watch" {
                WatchFacts(entry: entry, testIDs: true)
                    .padding(20)
                    .background(PulseTheme.watch, in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Manual").font(.subheadline.weight(.semibold)).foregroundStyle(
                        PulseTheme.muted
                    )
                    .accessibilityIdentifier("session-source")
                    DetailFact(
                        label: "Started", value: PulseFormat.start(entry.revision.startedAt),
                        identifier: "session-start")
                    DetailFact(
                        label: "Duration",
                        value: PulseFormat.duration(entry.revision.durationMinutes),
                        identifier: "session-duration")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Revision \(entry.revision.version)")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("session-version")
                if entry.revision.action == .correct {
                    let count = max(
                        1, entry.revision.version - (entry.origin == "apple-watch" ? 2 : 1))
                    Text(
                        count == 1
                            ? "1 correction. This is the current record."
                            : "\(count) corrections. This is the current record."
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
            }
            PulseRule()
            VStack(alignment: .leading, spacing: 15) {
                Text("Exercises").font(PulseTheme.sectionTitle)
                if entry.revision.exercises.isEmpty {
                    Text("No exercise details recorded.").foregroundStyle(PulseTheme.muted)
                }
                ForEach(Array(entry.revision.exercises.enumerated()), id: \.offset) {
                    index, exercise in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(exercise.name).font(.headline)
                            .accessibilityIdentifier("saved-exercise-\(index)")
                        WorkoutSetHistory(exercise: exercise, exerciseIndex: index)
                        if exercise.sets == nil || exercise.loadKg != nil || exercise.reps != nil {
                            if exercise.sets != nil {
                                Text("Exercise-level details").font(.subheadline.weight(.semibold))
                            }
                            Text(PulseFormat.load(exercise.loadKg))
                                .font(.subheadline).monospacedDigit().foregroundStyle(
                                    PulseTheme.muted
                                )
                                .accessibilityIdentifier("session-exercise-load-\(index)")
                            Text(PulseFormat.repetitions(exercise.reps))
                                .font(.subheadline).monospacedDigit().foregroundStyle(
                                    PulseTheme.muted
                                )
                                .accessibilityIdentifier("session-exercise-reps-\(index)")
                        }
                        if exercise.loadKg != nil || exercise.reps != nil {
                            Text("Exercise-level values; set count not recorded.")
                                .font(.caption).foregroundStyle(PulseTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("session-exercise-legacy-note-\(index)")
                        }
                    }
                    if index < entry.revision.exercises.count - 1 { PulseRule() }
                }
            }
            PulseRule()
            VStack(alignment: .leading, spacing: 8) {
                Text("Reported effort").font(PulseTheme.sectionTitle)
                Text(PulseFormat.feeling(entry.revision.feeling))
                    .font(.body).accessibilityIdentifier("session-feeling")
            }
            Button("Correct this workout") { begin(.correct(entry)) }
                .buttonStyle(PulseSecondaryButtonStyle())
                .accessibilityIdentifier("correct-session")
        }
    }
}

struct WatchFacts: View {
    let entry: WorkoutHistoryEntry
    var testIDs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Apple Watch")
                .font(.subheadline.weight(.semibold)).foregroundStyle(PulseTheme.watchMuted)
                .accessibilityIdentifier(testIDs ? "session-source" : "watch-source")
            Text(PulseFormat.activity(entry.revision.activity))
                .font(PulseTheme.sectionTitle).foregroundStyle(PulseTheme.watchInk)
            if entry.sourceRemoved {
                Text("Source timing removed")
                    .font(.body.weight(.medium)).foregroundStyle(PulseTheme.watchInk)
                    .accessibilityIdentifier(
                        testIDs ? "session-source-removed" : "watch-source-removed")
                Text("Independent workout details remain in your log.")
                    .font(.subheadline).foregroundStyle(PulseTheme.watchMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let timing = entry.evidenceTiming {
                DetailFact(
                    label: "Source started", value: timing.sourceStartedAt,
                    identifier: testIDs ? "session-exact-start" : "watch-exact-start", dark: true)
                DetailFact(
                    label: "Source ended", value: timing.sourceEndedAt,
                    identifier: testIDs ? "session-exact-end" : "watch-exact-end", dark: true)
                DetailFact(
                    label: "Active duration",
                    value: EvidencePresentation.seconds(timing.durationSeconds),
                    identifier: testIDs
                        ? "session-exact-active-duration" : "watch-exact-active-duration",
                    dark: true)
                DetailFact(
                    label: "Elapsed interval",
                    value: EvidencePresentation.seconds(timing.elapsedSeconds),
                    identifier: testIDs ? "session-elapsed-duration" : "watch-elapsed-duration",
                    dark: true)
            } else {
                DetailFact(
                    label: "Started", value: PulseFormat.start(entry.revision.startedAt),
                    identifier: testIDs ? "session-start" : "watch-start", dark: true)
                DetailFact(
                    label: "Duration", value: PulseFormat.duration(entry.revision.durationMinutes),
                    identifier: testIDs ? "session-duration" : "watch-duration", dark: true)
            }
        }
    }
}

struct DetailFact: View {
    let label: String
    let value: String
    let identifier: String
    var dark = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(
                dark ? PulseTheme.watchMuted : PulseTheme.muted)
            Text(value).font(.body.weight(.medium)).monospacedDigit()
                .foregroundStyle(dark ? PulseTheme.watchInk : PulseTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        }
    }
}

#if DEBUG
    private actor SamplePhotoAcknowledgementLossPort: SamplePhotoJournalPort {
        private struct AcknowledgementLost: Error {}
        private let adapter: SamplePhotoJournalAdapter
        private var didLoseAcknowledgement = false

        init(sampleRoot: URL) throws {
            adapter = try SamplePhotoJournalAdapter(sampleRoot: sampleRoot)
        }
        func load(reconcile: Bool) async throws -> SamplePhotoJournalState {
            try await adapter.load(reconcile: reconcile)
        }
        func reopen() async throws -> SamplePhotoJournalState {
            try await adapter.reopen()
        }
        func save(_ draft: SamplePhotoDraft) async throws -> OwnerAttachmentReceipt {
            let receipt = try await adapter.save(draft)
            if !didLoseAcknowledgement {
                didLoseAcknowledgement = true
                throw AcknowledgementLost()
            }
            return receipt
        }
        func remove(objectID: UUID, revision: Int, actionID: UUID) async throws
            -> OwnerAttachmentReceipt
        {
            try await adapter.remove(objectID: objectID, revision: revision, actionID: actionID)
        }
    }
#endif
