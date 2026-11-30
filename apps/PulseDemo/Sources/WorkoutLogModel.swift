import Combine
import CryptoKit
import Foundation

struct WorkoutDraft: Identifiable, Sendable {
    enum Mode: Sendable {
        case manual
        case planned(TrainingPlanItem)
        case review(WorkoutHistoryEntry)
        case correct(WorkoutHistoryEntry)
    }

    let id: UUID
    let mode: Mode
    var activity: WorkoutActivity
    var startedAt: Date
    var durationMinutes: String
    var exercises: [ExerciseDraft]
    var feeling: WorkoutFeeling?

    init(mode: Mode) {
        id = UUID()
        self.mode = mode
        switch mode {
        case .manual:
            activity = .strength
            // A fixed synthetic date keeps new demo entries near the seeded samples.
            startedAt = draftDate("2035-02-06T17:20:00-07:00")!
            durationMinutes = ""
            exercises = []
            feeling = nil
        case .planned(let item):
            activity = item.session.activity
            startedAt = draftDate(item.session.start) ?? SyntheticTrainingWeek.initialClock
            durationMinutes = ""
            exercises = []
            feeling = nil
        case .review(let entry), .correct(let entry):
            activity = entry.revision.activity
            startedAt = draftDate(entry.revision.startedAt) ?? Date(timeIntervalSince1970: 0)
            durationMinutes = entry.revision.durationMinutes.map { String($0) } ?? ""
            exercises = entry.revision.exercises.map(ExerciseDraft.init(saved:))
            feeling = entry.revision.feeling
        }
    }
}

private func draftDate(_ raw: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: raw) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: raw)
}

private func draftTimestamp(_ date: Date) throws -> String {
    guard date.timeIntervalSinceReferenceDate.isFinite else {
        throw WorkoutError("invalid-input", "Choose a valid start date and time.")
    }
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

struct EvidenceRefreshOutcome {
    enum Status { case committed, replayed, unavailable, failed }

    let feedID: String
    let status: Status
    let message: String?
    let receipt: EvidencePageReceipt?
}

struct EvidenceRefreshReport {
    let scenario: SampleEvidenceScenario
    let attemptedAt: Date
    let outcomes: [EvidenceRefreshOutcome]
}

private struct PulseDemoState: Sendable {
    let log: WorkoutLog
    let evidence: EvidenceSnapshot?
    let plannedWeek: TrainingPlanSnapshot?
    let nextStrength: StrengthSequence
}

/// One owner for the lazy connection. No database is opened during model creation.
private actor PulseDemoStore {
    private let file: URL?
    private let includeSeedWorkouts: Bool
    private let includeWeeklyReviewFixture: Bool
    private var store: WorkoutStore?
    private var seeded = false
    private var seededWeekly = false

    init(file: URL?, includeSeedWorkouts: Bool, includeWeeklyReviewFixture: Bool) {
        self.file = file
        self.includeSeedWorkouts = includeSeedWorkouts
        self.includeWeeklyReviewFixture = includeWeeklyReviewFixture
    }

    private func ready() throws -> WorkoutStore {
        if store == nil {
            guard let file, file.isFileURL else {
                throw WorkoutError(
                    "storage-location", "A local Application Support folder is unavailable.")
            }
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            store = try WorkoutStore(file: file)
        }
        guard let store else {
            throw WorkoutError("storage-error", "The local workout log could not be opened.")
        }
        if includeSeedWorkouts && !seeded {
            let observation = try WatchObservation(
                externalId: "pulse-demo.watch-strength.2035-02-05",
                activity: .strength, startedAt: "2035-02-05T17:20:00-07:00", durationMinutes: 65)
            _ = try store.apply(
                WorkoutCommand.receive(
                    commandId: "pulse-demo.seed.watch-strength.v1",
                    sessionId: "watch-strength", observation: observation))
            let exercises = [
                try WorkoutExercise(name: "Goblet squat", loadKg: nil, reps: nil),
                try WorkoutExercise(name: "Seated row", loadKg: nil, reps: nil),
            ]
            _ = try store.apply(
                WorkoutCommand.saveManual(
                    commandId: "pulse-demo.seed.manual-sample.v1",
                    sessionId: "manual-sample", activity: .strength,
                    startedAt: "2035-02-03T17:20:00-07:00",
                    durationMinutes: 60, exercises: exercises, feeling: .steady))
            // Separate sample sessions give the picker real, repeatable recents.
            // Keep the original fixture command unchanged for already-created databases.
            let pickerSamples = [
                (id: "picker-pulldown", name: "Lat Pulldown", start: "2035-02-04T16:00:00-07:00"),
                (
                    id: "picker-cable-row", name: "Seated Cable Row",
                    start: "2035-02-04T17:20:00-07:00"
                ),
            ]
            for sample in pickerSamples {
                let exercise = try WorkoutExercise(name: sample.name, loadKg: nil, reps: nil)
                let command = try WorkoutCommand.saveManual(
                    commandId: "pulse-demo.seed.\(sample.id).v1", sessionId: sample.id,
                    activity: .strength, startedAt: sample.start, exercises: [exercise])
                _ = try store.apply(command)
            }
            seeded = true
        }
        if includeWeeklyReviewFixture && !seededWeekly {
            try WeeklyReviewFixture.seed(store)
            seededWeekly = true
        }
        return store
    }

    func reviewTraining(_ window: WeeklyReviewWindow) throws -> WeeklyReviewTrainingInput {
        guard let store, !includeSeedWorkouts || seeded, !includeWeeklyReviewFixture || seededWeekly
        else {
            throw WorkoutError(
                "weekly-source-unavailable", "Open the sample training log before reviewing it.")
        }
        return try store.weeklyReviewTraining(in: window)
    }

    func evidencePeriod(in window: EvidenceWindow) throws -> EvidenceSnapshot {
        guard let store else {
            throw WorkoutError(
                "period-storage-unavailable", "The sample evidence store is unavailable.")
        }
        return try store.evidenceSnapshot(in: window)
    }

    func load() throws -> PulseDemoState {
        let store = try ready()
        let completed = try? store.lastCompletedStrengthPlan(
            before: SyntheticTrainingWeek.interval.end.original)
        let nextStrength =
            completed?.session.strengthFocus.flatMap(StrengthSequence.init(rawValue:))?.next
            ?? .push
        return PulseDemoState(
            log: try store.log(limit: 200),
            evidence: try? store.evidenceSnapshot(in: SampleHealthEvidence.window),
            plannedWeek: try? store.trainingPlan(in: SyntheticTrainingWeek.interval),
            nextStrength: nextStrength)
    }

    func apply(_ command: WorkoutCommand) throws -> WorkoutReceipt { try ready().apply(command) }

    func apply(_ command: TrainingPlanCommand) throws {
        _ = try ready().applyPlanCommand(command)
    }

    func apply(_ workout: WorkoutCommand, to item: TrainingPlanItem) throws -> WorkoutReceipt {
        let command = try TrainingPlanCommand.saveAndLink(
            actionID: workout.commandId,
            itemID: item.session.id, expectedVersion: item.version, workout: workout)
        guard let workoutReceipt = try ready().applyPlanCommand(command).workoutReceipt else {
            throw WorkoutError(
                "invalid-state", "Pulse could not confirm the linked workout receipt.")
        }
        return workoutReceipt
    }

    func propose(
        settings: TrainingPlanningPreferences, items: [TrainingPlanItem],
        nextStrength: StrengthSequence, prior: [String: String]
    ) throws -> TrainingPlanProposal {
        try SyntheticTrainingWeek.propose(
            settings: settings, items: items, nextStrength: nextStrength, prior: prior)
    }

    func readEvidence(_ scenario: SampleEvidenceScenario, attemptedAt: Date) throws
        -> EvidenceRefreshReport
    {
        let store = try ready()
        let outcomes = try scenario.requests().map { request -> EvidenceRefreshOutcome in
            switch request {
            case .page(let page):
                do {
                    let receipt = try store.applyEvidencePage(page, acceptedAt: attemptedAt)
                    return EvidenceRefreshOutcome(
                        feedID: receipt.feedID,
                        status: receipt.replay ? .replayed : .committed, message: nil,
                        receipt: receipt)
                } catch let error as WorkoutError {
                    return EvidenceRefreshOutcome(
                        feedID: page.feed.id, status: .failed,
                        message: error.message, receipt: nil)
                }
            case .unavailable(let feed):
                return EvidenceRefreshOutcome(
                    feedID: feed.id, status: .unavailable, message: nil, receipt: nil)
            case .failed(let feed, let message):
                return EvidenceRefreshOutcome(
                    feedID: feed.id, status: .failed, message: message, receipt: nil)
            }
        }
        return EvidenceRefreshReport(
            scenario: scenario, attemptedAt: attemptedAt, outcomes: outcomes)
    }
}

@MainActor
final class WorkoutLogModel: ObservableObject {
    @Published private(set) var log: WorkoutLog?
    @Published private(set) var isSaving = false
    @Published private(set) var isImporting = false
    @Published private(set) var importReport: WorkoutImportReport?
    @Published private(set) var evidenceSnapshot: EvidenceSnapshot?
    @Published private(set) var evidenceReport: EvidenceRefreshReport?
    @Published private(set) var lastEvidenceError: String?
    @Published private(set) var isRefreshingEvidence = false
    @Published private(set) var evidenceNow = SampleHealthEvidence.initialNow
    @Published private(set) var planningSnapshot: TrainingPlanState?
    @Published private(set) var plannedWeek: TrainingPlanSnapshot?
    @Published private(set) var hasCurrentTrainingPlan = false
    @Published private(set) var planProposal: TrainingPlanProposal?
    @Published private(set) var planningError: String?
    @Published private(set) var isPlanning = false
    @Published private(set) var lastSuccessfulRead: Date?
    @Published private(set) var loadError: String?
    @Published private(set) var saveError: String?
    @Published var favoriteExerciseIDs: Set<String> {
        didSet {
            UserDefaults.standard.set(favoriteExerciseIDs.sorted(), forKey: favoritesKey)
        }
    }

    var recentExercises: [CatalogExercise] {
        let history = log?.history ?? []
        var seen = Set<String>()
        var recents: [CatalogExercise] = []
        for session in history {
            for row in session.revision.exercises {
                let exercise: CatalogExercise?
                if let id = row.catalogID {
                    exercise = ExerciseCatalog.exercise(id: id)
                } else {
                    // An exact legacy name can suggest an exercise without changing that revision.
                    exercise = ExerciseCatalog.canonicalExercise(name: row.name)
                }
                guard let exercise, seen.insert(exercise.id).inserted else { continue }
                recents.append(exercise)
                if recents.count == 6 { return recents }
            }
        }
        return recents
    }

    private let store: PulseDemoStore
    private let favoritesKey: String
    private let lastSuccessfulReadKey: String
    private let planningPreferencesKey: String
    private var planningPreferences = TrainingPlanningPreferences.example
    private var nextStrength: StrengthSequence = .push
    private var priorDraftPlacements: [String: String] = [:]
    private var loadGeneration = 0
    private var attempts: [UUID: SaveAttempt] = [:]

    convenience init() {
        let folder = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?
        .appendingPathComponent("PulseDemo", isDirectory: true)
        self.init(
            file: folder?.appendingPathComponent("workouts.sqlite", isDirectory: false),
            keySuffix: "", includeSeedWorkouts: true)
    }

    convenience init(
        file: URL, includeSeedWorkouts: Bool = true, includeWeeklyReviewFixture: Bool = false
    ) {
        self.init(
            file: file, keySuffix: ".test.\(file.lastPathComponent)",
            includeSeedWorkouts: includeSeedWorkouts,
            includeWeeklyReviewFixture: includeWeeklyReviewFixture)
    }

    private init(
        file: URL?, keySuffix: String, includeSeedWorkouts: Bool,
        includeWeeklyReviewFixture: Bool = false
    ) {
        let favorites = "pulse.demo.exercise-favorites.v1" + keySuffix
        let lastRead = "pulse.demo.last-successful-sample-read.v1" + keySuffix
        store = PulseDemoStore(
            file: file, includeSeedWorkouts: includeSeedWorkouts,
            includeWeeklyReviewFixture: includeWeeklyReviewFixture)
        favoritesKey = favorites
        lastSuccessfulReadKey = lastRead
        let planningKey = "pulse.demo.training-preferences.v1" + keySuffix
        planningPreferencesKey = planningKey
        favoriteExerciseIDs = Set(
            UserDefaults.standard.stringArray(forKey: favorites) ?? ["goblet-squat"])
        lastSuccessfulRead = UserDefaults.standard.object(forKey: lastRead) as? Date
        if let data = UserDefaults.standard.data(forKey: planningKey),
            let saved = try? JSONDecoder().decode(TrainingPlanningPreferences.self, from: data),
            (try? saved.validate()) != nil
        {
            planningPreferences = saved
        }
        refreshPlanningState()
    }

    func clearSaveError() { saveError = nil }

    func reviewTraining(_ window: WeeklyReviewWindow) async throws -> WeeklyReviewTrainingInput {
        try await store.reviewTraining(window)
    }

    func evidencePeriod(in window: EvidenceWindow) async throws -> EvidenceSnapshot {
        try await store.evidencePeriod(in: window)
    }

    func load() async {
        guard isIdle else { return }
        loadGeneration += 1
        let generation = loadGeneration
        loadError = nil
        do {
            let snapshot = try await store.load()
            guard generation == loadGeneration else { return }
            publish(snapshot)
        } catch {
            guard generation == loadGeneration else { return }
            hasCurrentTrainingPlan = false
            loadError = loadMessage(error)
        }
    }

    func refreshEvidence(_ scenario: SampleEvidenceScenario) async {
        guard isIdle else { return }
        isRefreshingEvidence = true
        evidenceReport = nil
        lastEvidenceError = nil
        loadGeneration += 1
        defer { isRefreshingEvidence = false }

        do {
            let attemptedAt = max(evidenceNow, scenario.now)
            evidenceReport = try await store.readEvidence(scenario, attemptedAt: attemptedAt)
            evidenceNow = attemptedAt
            publish(try await store.load())
            loadError = nil
        } catch {
            hasCurrentTrainingPlan = false
            lastEvidenceError =
                evidenceReport == nil
                ? "The sample read could not be confirmed. Try again."
                : "The read finished. Reload Pulse to see the stored results."
        }
    }

    func importSample(_ scenario: WorkoutImportScenario) async {
        guard isIdle else { return }
        isImporting = true
        importReport = nil
        loadGeneration += 1
        defer { isImporting = false }

        let service = WorkoutImportService(reader: scenario.makeReader())
        let store = store
        let report = await service.run(window: scenario.window) { command in
            try await store.apply(command)
        }
        if let read = report.lastSuccessfulRead {
            lastSuccessfulRead = read
            UserDefaults.standard.set(read, forKey: lastSuccessfulReadKey)
        }
        await refreshAfterMutation(
            "The sample import finished. Reload the log to see the current workouts.")
        importReport = report
    }

    func save(_ draft: WorkoutDraft) async -> WorkoutReceipt? {
        guard isIdle else { return nil }
        saveError = nil
        let fingerprint: Data
        do {
            let probe = try command(for: draft, commandId: "pulse-demo.content-probe")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            fingerprint = Data("valid:".utf8) + (try encoder.encode(probe))
        } catch {
            // No store operation occurred. Keep identity stable while the same invalid form is retried.
            let raw = rawFingerprint(draft)
            guard var attempt = attempt(for: draft.id, fingerprint: raw) else { return nil }
            attempt.outcome = .rejected
            attempts[draft.id] = attempt
            saveError = validationMessage(error)
            return nil
        }
        guard var attempt = attempt(for: draft.id, fingerprint: fingerprint) else { return nil }
        if case .committed(let receipt) = attempt.outcome { return receipt }

        let prepared: WorkoutCommand
        do { prepared = try command(for: draft, commandId: attempt.commandId) } catch {
            attempt.outcome = .rejected
            attempts[draft.id] = attempt
            saveError = validationMessage(error)
            return nil
        }
        attempt.outcome = .unconfirmed
        attempts[draft.id] = attempt
        isSaving = true
        loadGeneration += 1  // Older in-flight loads must not replace the post-save snapshot.
        defer { isSaving = false }

        do {
            let receipt: WorkoutReceipt
            if case .planned(let item) = draft.mode {
                receipt = try await store.apply(prepared, to: item)
                planProposal = nil
            } else {
                receipt = try await store.apply(prepared)
            }
            attempt.outcome = .committed(receipt)
            attempts[draft.id] = attempt
            saveError = nil
            await refreshAfterMutation(
                "Saved successfully, but the log could not refresh. Reload the log; do not save this entry again."
            )
            return receipt
        } catch {
            if isDefiniteRejection(error) {
                attempt.outcome = .rejected
            } else {
                attempt.outcome = .unconfirmed
                hasCurrentTrainingPlan = false
            }
            attempts[draft.id] = attempt
            saveError = saveMessage(error)
            return nil
        }
    }

    private func refreshAfterMutation(_ failureMessage: String) async {
        do {
            publish(try await store.load())
            loadError = nil
        } catch {
            hasCurrentTrainingPlan = false
            loadError = failureMessage
        }
    }

    private func publish(_ state: PulseDemoState) {
        log = state.log
        plannedWeek = state.plannedWeek
        nextStrength = state.nextStrength
        refreshPlanningState()
        hasCurrentTrainingPlan = state.plannedWeek != nil
        if state.plannedWeek == nil {
            planningError = "The training week could not be loaded. Reload Pulse and try again."
        }
        guard let evidence = state.evidence else {
            lastEvidenceError =
                "Could not load stored sample evidence. Try reading the samples again."
            return
        }
        evidenceSnapshot = evidence
        lastEvidenceError = nil
        if let latestRead = evidence.coverage.compactMap(\.lastAppliedRead?.date).max() {
            evidenceNow = max(evidenceNow, latestRead)
        }
    }

    private var isIdle: Bool { !isSaving && !isImporting && !isRefreshingEvidence && !isPlanning }

    private enum AttemptOutcome {
        case rejected
        case unconfirmed
        case committed(WorkoutReceipt)
    }

    private struct SaveAttempt {
        let commandId: String
        let fingerprint: Data
        var outcome: AttemptOutcome
    }

    private func attempt(for draftID: UUID, fingerprint: Data) -> SaveAttempt? {
        if let previous = attempts[draftID] {
            if previous.fingerprint == fingerprint { return previous }
            switch previous.outcome {
            case .rejected: break
            case .unconfirmed:
                saveError =
                    "The previous save is still unconfirmed. Retry with the same values before changing this entry."
                return nil
            case .committed:
                saveError =
                    "This draft was already saved. Open the saved entry to make a correction."
                return nil
            }
        }
        let fresh = SaveAttempt(
            commandId: "pulse-demo.draft.\(draftID.uuidString).\(UUID().uuidString)",
            fingerprint: fingerprint, outcome: .rejected)
        attempts[draftID] = fresh
        return fresh
    }

    private func command(for draft: WorkoutDraft, commandId: String) throws -> WorkoutCommand {
        let exercises = try parsedExercises(draft.exercises)
        switch draft.mode {
        case .manual:
            return try WorkoutCommand.saveManual(
                commandId: commandId, sessionId: "manual-\(draft.id.uuidString)",
                activity: draft.activity, startedAt: draftTimestamp(draft.startedAt),
                durationMinutes: parsedDuration(draft.durationMinutes), exercises: exercises,
                feeling: draft.feeling)
        case .planned(let item):
            return try WorkoutCommand.saveManual(
                commandId: commandId,
                sessionId: TrainingPlanSession.workoutID(for: item.session.id),
                activity: draft.activity, startedAt: draftTimestamp(draft.startedAt),
                durationMinutes: parsedDuration(draft.durationMinutes), exercises: exercises,
                feeling: draft.feeling)
        case .review(let entry):
            return try WorkoutCommand.review(
                commandId: commandId, sessionId: entry.id,
                expectedRevision: entry.revision.version, exercises: exercises,
                feeling: draft.feeling)
        case .correct(let entry):
            if entry.origin == "apple-watch" {
                return try WorkoutCommand.correctWatch(
                    commandId: commandId, sessionId: entry.id,
                    expectedRevision: entry.revision.version, exercises: exercises,
                    feeling: draft.feeling)
            }
            // Date is only the form representation. An untouched timestamp keeps its full original precision.
            let start =
                draftDate(entry.revision.startedAt) == draft.startedAt
                ? entry.revision.startedAt : try draftTimestamp(draft.startedAt)
            return try WorkoutCommand.correctManual(
                commandId: commandId, sessionId: entry.id,
                expectedRevision: entry.revision.version, activity: draft.activity,
                startedAt: start,
                durationMinutes: parsedDuration(draft.durationMinutes), exercises: exercises,
                feeling: draft.feeling)
        }
    }

    private func parsedDuration(_ raw: String) throws -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        guard let value = Int(text), value > 0 else {
            throw WorkoutError(
                "invalid-input", "Duration must be blank or a positive whole number of minutes.")
        }
        return value
    }

    private func parsedExercises(_ rows: [ExerciseDraft]) throws -> [WorkoutExercise] {
        try rows.compactMap { try $0.parsed() }
    }

    private struct RawDraft: Encodable {
        let activity: String
        let date: String
        let duration: String
        let exercises: [ExerciseDraft]
        let feeling: String?
    }

    private func rawFingerprint(_ draft: WorkoutDraft) -> Data {
        let raw = RawDraft(
            activity: draft.activity.rawValue,
            date: String(draft.startedAt.timeIntervalSinceReferenceDate),
            duration: draft.durationMinutes,
            exercises: draft.exercises,
            feeling: draft.feeling?.rawValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // All fields are strings or lists of strings; this representation has no failing numeric encoding.
        return Data("invalid:".utf8) + ((try? encoder.encode(raw)) ?? Data())
    }

    private func isDefiniteRejection(_ error: Error) -> Bool {
        guard let error = error as? WorkoutError else { return false }
        return [
            "invalid-input", "invalid-state", "invalid-phase", "stale-revision", "not-found",
            "source-conflict", "session-conflict", "command-conflict", "unsupported-schema",
            "invalid-set-details", "duplicate-detail-id", "unsupported-payload-capability",
            "stale-plan-version", "plan-cancelled", "plan-already-linked", "plan-not-found",
            "planned-workout-identity", "plan-action-conflict",
        ].contains(error.code)
    }

    private func validationMessage(_ error: Error) -> String {
        (error as? WorkoutError)?.message
            ?? "Check the entry values and try again. Nothing was saved."
    }

    private func saveMessage(_ error: Error) -> String {
        guard let error = error as? WorkoutError else {
            return "The save could not be confirmed. Keep the same values and retry."
        }
        switch error.code {
        case "stale-revision":
            return
                "This entry changed. Close this editor, reload the log, and open the current entry before correcting it."
        case "storage-busy", "storage-error", "storage-location":
            return "The save could not be confirmed. Keep the same values and retry."
        case "unsupported-schema":
            return
                "This local database version cannot be opened by this demo. Your entry was not saved."
        default:
            return error.message
        }
    }

    private func loadMessage(_ error: Error) -> String {
        guard let error = error as? WorkoutError else {
            return "The local workout log could not be opened. Retry loading it."
        }
        if error.code == "unsupported-schema" {
            return "This local database version is unsupported by this demo."
        }
        if error.code == "storage-location" { return error.message }
        return "The local workout log could not be loaded. Retry loading it."
    }
}

extension WorkoutLogModel {
    func saveAvailability(_ window: PlannerAvailabilityWindow) async {
        var next = planningPreferences
        if let index = next.windows.firstIndex(where: { $0.id == window.id }) {
            next.windows[index] = window
        } else {
            next.windows.append(window)
        }
        await savePlanningPreferences(next)
    }

    func removeAvailability(id: String) async {
        var next = planningPreferences
        next.windows.removeAll { $0.id == id }
        await savePlanningPreferences(next)
    }

    func savePlanningRequests(strength: Int, hybrid: Int, walk: Int) async {
        var next = planningPreferences
        next.strength = strength
        next.hybrid = hybrid
        next.walk = walk
        await savePlanningPreferences(next)
    }

    func generatePlan() async {
        guard isIdle else { return }
        isPlanning = true
        planningError = nil
        defer { isPlanning = false }
        do { try await updateProposal() } catch { planningError = planMessage(error) }
    }

    func acceptSuggestion(id: String) async {
        await performPlanningMutation {
            guard let suggestion = planProposal?.suggestions.first(where: { $0.id == id }) else {
                throw WorkoutError(
                    "proposal-outdated", "Generate a new draft from your current availability.")
            }
            if suggestion.kind == .strength,
                let earliest = planProposal?.suggestions.first(where: { $0.kind == .strength }),
                earliest.id != id
            {
                throw WorkoutError(
                    "plan-sequence",
                    "Accept the earlier strength suggestion first to keep your rotation in order.")
            }
            let placement = suggestion.placement
            let session = try TrainingPlanSession(
                id: id, activity: suggestion.kind.workoutActivity,
                start: placement.startUTC, end: placement.endUTC,
                strengthFocus: suggestion.focus?.rawValue)
            return try TrainingPlanCommand.accept(
                actionID: planActionID([
                    "accept", id, session.start, session.end, session.strengthFocus ?? "",
                ]), session: session)
        }
    }

    func movePlan(id: String, day: String, start: String, end: String) async {
        await performPlanningMutation {
            let item = try activePlan(id: id)
            let slot = try SyntheticTrainingWeek.move(
                item, day: day, start: start, end: end,
                windows: planningPreferences.windows, items: plannedWeek?.items ?? [])
            return try TrainingPlanCommand.move(
                actionID: planActionID([
                    "move", id, String(item.version), slot.startUTC, slot.endUTC,
                ]),
                itemID: id, expectedVersion: item.version, start: slot.startUTC, end: slot.endUTC)
        }
    }

    func cancelPlan(id: String) async {
        await performPlanningMutation {
            let item = try activePlan(id: id)
            return try TrainingPlanCommand.cancel(
                actionID: planActionID(["cancel", id, String(item.version)]), itemID: id,
                expectedVersion: item.version)
        }
    }

    func makePlannedDraft(planID: String) -> WorkoutDraft? {
        guard isIdle else { return nil }
        do { return WorkoutDraft(mode: .planned(try activePlan(id: planID))) } catch {
            planningError = planMessage(error)
            return nil
        }
    }

    private func activePlan(id: String) throws -> TrainingPlanItem {
        guard let item = plannedWeek?.items.first(where: { $0.session.id == id }),
            !item.isCancelled, !item.isCompleted
        else {
            throw WorkoutError(
                "plan-unavailable",
                "This session changed. Open the current training plan to continue.")
        }
        return item
    }

    private func savePlanningPreferences(_ settings: TrainingPlanningPreferences) async {
        guard isIdle else { return }
        do {
            try settings.validate()
            let data = try JSONEncoder().encode(settings)
            let hadProposal = planProposal != nil
            UserDefaults.standard.set(data, forKey: planningPreferencesKey)
            planningPreferences = settings
            planningError = nil
            planProposal = nil
            refreshPlanningState()
            if hadProposal { await generatePlan() }
        } catch { planningError = planMessage(error) }
    }

    private func refreshPlanningState() {
        planningSnapshot = SyntheticTrainingWeek.inputState(
            planningPreferences,
            items: plannedWeek?.items ?? [], nextStrength: nextStrength)
    }

    private func updateProposal() async throws {
        guard let week = plannedWeek else {
            throw WorkoutError("plan-unavailable", "Load the training week before making a draft.")
        }
        let proposal = try await store.propose(
            settings: planningPreferences, items: week.items,
            nextStrength: nextStrength, prior: priorDraftPlacements)
        planProposal = proposal
        priorDraftPlacements = proposal.prior
    }

    private func performPlanningMutation(_ prepare: () throws -> TrainingPlanCommand) async {
        guard isIdle else { return }
        isPlanning = true
        planningError = nil
        loadGeneration += 1
        defer { isPlanning = false }

        let regenerate = planProposal != nil
        let command: TrainingPlanCommand
        do { command = try prepare() } catch { planningError = planMessage(error); return }

        hasCurrentTrainingPlan = false
        do {
            try await store.apply(command)
            planProposal = nil
        } catch {
            if let code = (error as? WorkoutError)?.code,
                [
                    "stale-plan-version", "plan-item-conflict", "plan-already-linked",
                    "plan-cancelled", "plan-overlap",
                ].contains(code)
            {
                planProposal = nil
                if let current = try? await store.load() { publish(current) }
            }
            planningError = planMessage(error)
            return
        }

        do {
            publish(try await store.load())
            if regenerate { try await updateProposal() }
        } catch {
            planningError = "The change was saved. Reload the training week to see it."
        }
    }

    private func planMessage(_ error: Error) -> String {
        (error as? WorkoutError)?.message
            ?? "Pulse couldn’t confirm that planning action. Try again."
    }
}

private func planActionID(_ parts: [String]) throws -> String {
    let input = try JSONEncoder().encode(parts)
    let hash = SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    return "pulse-demo.plan-action." + hash
}
