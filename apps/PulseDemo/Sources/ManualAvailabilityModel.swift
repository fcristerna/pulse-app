import Combine
import Foundation

/// A dated intent, not a normalized context interval. Retain this ID while retrying the same editor.
struct ManualAvailabilityDraft: Identifiable, Sendable {
    let id: UUID
    let kind: ManualAvailabilityAction
    let day: String
    let expectedRevision: Int?
    var report: ManualAvailabilityDay?
    private init(
        kind: ManualAvailabilityAction, day: String, expectedRevision: Int?,
        report: ManualAvailabilityDay?
    ) {
        id = UUID(); self.kind = kind; self.day = day; self.expectedRevision = expectedRevision;
        self.report = report
    }
    static func confirm(report: ManualAvailabilityDay, expectedRevision: Int? = nil) -> Self {
        Self(kind: .confirm, day: report.day, expectedRevision: expectedRevision, report: report)
    }
    static func correct(report: ManualAvailabilityDay, expectedRevision: Int) -> Self {
        Self(kind: .correct, day: report.day, expectedRevision: expectedRevision, report: report)
    }
    static func remove(day: String, expectedRevision: Int) -> Self {
        Self(kind: .remove, day: day, expectedRevision: expectedRevision, report: nil)
    }
    func command(actionID: String) throws -> ManualAvailabilityCommand {
        guard report == nil || report!.day == day else {
            throw WorkoutError(
                "invalid-availability", "The draft cannot change its original local date.")
        }
        switch kind {
        case .confirm:
            guard let report else {
                throw WorkoutError(
                    "invalid-availability", "Confirmation needs an explicit full-date report.")
            }
            return try .confirm(
                actionID: actionID, report: report, expectedRevision: expectedRevision)
        case .correct:
            guard let report, let expectedRevision else {
                throw WorkoutError(
                    "invalid-availability", "Correction needs the original report revision.")
            }
            return try .correct(
                actionID: actionID, report: report, expectedRevision: expectedRevision)
        case .remove:
            guard report == nil, let expectedRevision else {
                throw WorkoutError(
                    "invalid-availability", "Removal needs only its original date and revision.")
            }
            return try .remove(actionID: actionID, day: day, expectedRevision: expectedRevision)
        }
    }
}

enum ManualAvailabilityDraftStatus: Equatable, Sendable {
    case idle, rejected, unconfirmed
    case committed(ManualAvailabilityReceipt)
}

@MainActor
final class ManualAvailabilityModel: ObservableObject {
    @Published private(set) var week: ManualAvailabilityWeek?
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var loadError: String?
    @Published private(set) var saveError: String?
    @Published private(set) var committedRefreshError: String?
    @Published private(set) var requiresReload = false

    private let repository: any ManualAvailabilityBridgePort
    private let clock: @Sendable () throws -> String
    private let actionPrefix: String
    private var selectedWeek: RollingTrainingWeek?
    private var loadGeneration = 0
    private struct Attempt {
        let actionID: String; let fingerprint: Data; var outcome: ManualAvailabilityDraftStatus
    }
    private var attempts: [UUID: Attempt] = [:]

    convenience init(file: URL, profileID: String, clock: @escaping @Sendable () throws -> String) {
        let namespace =
            profileID.hasPrefix("pulse-demo.")
            ? "pulse-demo."
            : profileID.hasPrefix("pulse-synthetic-test.")
                ? "pulse-synthetic-test." : "availability."
        let profileKey = availabilityDigest(Data(profileID.utf8)).map { String(format: "%02x", $0) }
            .joined()
        self.init(
            repository: ManualAvailabilityRepository(file: file, profileID: profileID),
            actionPrefix: namespace + "availability-action." + profileKey + ".", clock: clock)
    }
    init(
        repository: any ManualAvailabilityBridgePort, actionPrefix: String,
        clock: @escaping @Sendable () throws -> String
    ) {
        self.repository = repository; self.actionPrefix = actionPrefix; self.clock = clock
    }
    func clearSaveError() { saveError = nil }
    func draftStatus(_ id: UUID) -> ManualAvailabilityDraftStatus { attempts[id]?.outcome ?? .idle }
    func load(_ requested: RollingTrainingWeek) async {
        guard !isSaving else { return }
        loadGeneration += 1; let generation = loadGeneration
        isLoading = true; selectedWeek = requested; loadError = nil; week = nil
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            let source = try await repository.load(requested)
            guard generation == loadGeneration else { return }
            week = source
            requiresReload = false; committedRefreshError = nil
        } catch {
            guard generation == loadGeneration else { return }
            week = nil; requiresReload = true
            loadError = "Availability could not be loaded. " + message(error)
        }
    }
    func save(_ draft: ManualAvailabilityDraft) async -> ManualAvailabilityReceipt? {
        guard !isSaving, !isLoading else { return nil }
        saveError = nil
        let fingerprint: Data
        do {
            fingerprint = try draft.command(actionID: "availability-content-probe").fingerprint
        } catch { saveError = message(error); return nil }
        var attempt: Attempt
        if let prior = attempts[draft.id] {
            if prior.fingerprint == fingerprint {
                if case .committed(let receipt) = prior.outcome { return receipt }
                attempt = prior
            } else {
                switch prior.outcome {
                case .idle, .rejected: attempt = newAttempt(fingerprint)
                case .unconfirmed:
                    saveError =
                        "The earlier operation is unconfirmed. Retry this draft unchanged before editing it."
                    return nil
                case .committed:
                    saveError =
                        "This draft was saved. Reload the date and open a correction instead."
                    return nil
                }
            }
        } else {
            attempt = newAttempt(fingerprint)
        }
        guard let selectedWeek, week != nil, !requiresReload else {
            saveError = "Load the current week before confirming availability."; return nil
        }
        guard selectedWeek.days.contains(draft.day),
            draft.report == nil || draft.report!.timeZone == selectedWeek.timeZone
        else {
            saveError = "Open the draft's original date and named timezone before confirming it.";
            return nil
        }
        let command: ManualAvailabilityCommand, recordedAt: String
        do {
            command = try draft.command(actionID: attempt.actionID)
            recordedAt = try clock(); _ = try EvidenceInstant(recordedAt)
        } catch {
            // A failure before this retry dispatch says nothing about the earlier write.
            // Keep its action identity and uncertainty until its durable receipt is recovered.
            if case .unconfirmed = attempt.outcome {
                saveError =
                    "The original operation is still unconfirmed. " + message(error)
                    + " Retry this unchanged draft to recover its receipt."
            } else {
                attempt.outcome = .rejected
                saveError = message(error)
            }
            attempts[draft.id] = attempt
            return nil
        }
        attempt.outcome = .unconfirmed; attempts[draft.id] = attempt
        loadGeneration += 1
        isSaving = true
        defer { isSaving = false }
        do {
            let receipt = try await repository.apply(command, recordedAt: recordedAt)
            attempt.outcome = .committed(receipt); attempts[draft.id] = attempt
            saveError = nil
            do {
                let fresh = try await repository.load(selectedWeek)
                guard fresh.asOfSequence >= receipt.sequence,
                    let current = fresh.days.first(where: { $0.day == receipt.day })?
                        .latestRevision,
                    current.revision >= receipt.revision
                else {
                    throw WorkoutError(
                        "availability-refresh-behind",
                        "The refreshed source predates the committed operation.")
                }
                week = fresh; loadError = nil; committedRefreshError = nil; requiresReload = false
            } catch {
                week = nil; requiresReload = true
                committedRefreshError =
                    "Availability was saved, but its current source could not refresh. Reload the week; do not confirm this draft again."
            }
            return receipt
        } catch {
            attempt.outcome = definite(error) ? .rejected : .unconfirmed
            attempts[draft.id] = attempt
            if let error = error as? WorkoutError,
                [
                    "stale-availability-revision", "availability-phase-conflict",
                    "availability-action-conflict", "availability-zone-conflict",
                    "availability-week-zone-conflict", "availability-not-found",
                ].contains(error.code)
            {
                requiresReload = true; week = nil
                saveError =
                    "This availability source changed. Reload the week and reopen the date before confirming."
            } else if definite(error) {
                saveError = message(error)
            } else {
                saveError =
                    "The availability operation could not be confirmed. Retry this unchanged draft to recover its receipt."
            }
            return nil
        }
    }
    private func newAttempt(_ fingerprint: Data) -> Attempt {
        Attempt(
            actionID: actionPrefix + UUID().uuidString.lowercased(), fingerprint: fingerprint,
            outcome: .rejected)
    }
    private func message(_ error: Error) -> String {
        (error as? WorkoutError)?.message
            ?? "The local availability source is unavailable. Nothing was reseeded."
    }
    private func definite(_ error: Error) -> Bool {
        guard let code = (error as? WorkoutError)?.code else { return false }
        return code == "invalid-availability" || code.hasPrefix("availability-")
            || code == "stale-availability-revision" || code == "unsupported-availability-schema"
            || ["existing-sqlite-scope", "existing-sqlite-format", "existing-sqlite-sidecar"]
                .contains(code)
    }
}
