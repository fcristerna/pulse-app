import Combine
import Foundation

public struct SamplePhotoDraft: Equatable, Sendable {
    public let envelope: SamplePhotoEnvelope
    public let actionID: UUID
    public init(envelope: SamplePhotoEnvelope, actionID: UUID = UUID()) {
        self.envelope = envelope
        self.actionID = actionID
    }
}
public struct SamplePhotoRow: Identifiable, Equatable, Sendable {
    public let object: OwnerAttachmentObject
    public let envelope: SamplePhotoEnvelope?
    public let readError: String?
    public var id: UUID { object.objectID }
}
public struct SamplePhotoJournalState: Equatable, Sendable {
    public let snapshot: OwnerAttachmentSnapshot
    public let rows: [SamplePhotoRow]
    public let reconciliation: OwnerAttachmentReconciliation?
    public let reconciliationError: String?
}

/// Inject a transport boundary without changing the coordinator's durable format.
/// Implementations must preserve the exact draft action/object identity on retry.
public protocol SamplePhotoJournalPort: Sendable {
    func load(reconcile: Bool) async throws -> SamplePhotoJournalState
    func save(_ draft: SamplePhotoDraft) async throws -> OwnerAttachmentReceipt
    func remove(objectID: UUID, revision: Int, actionID: UUID) async throws
        -> OwnerAttachmentReceipt
    func reopen() async throws -> SamplePhotoJournalState
}

/// All coordinator calls run serially here. There is no Photos or Keychain provider.
public actor SamplePhotoJournalAdapter: SamplePhotoJournalPort {
    private let directory: URL
    private var coordinator: OwnerAttachmentCoordinator?
    public init(sampleRoot: URL) throws {
        directory = try SamplePhotoDemoKeyProvider.directory(under: sampleRoot)
    }
    private func opened() throws -> OwnerAttachmentCoordinator {
        if let coordinator { return coordinator }
        let value = try OwnerAttachmentCoordinator(
            directory: directory, namespace: SamplePhotoDemoKeyProvider.namespace,
            journalKey: SamplePhotoDemoKeyProvider.journalKey(),
            objectKey: SamplePhotoDemoKeyProvider.objectKey())
        coordinator = value
        return value
    }
    public func load(reconcile: Bool = false) throws -> SamplePhotoJournalState {
        let value = try opened()
        var reconciliation: OwnerAttachmentReconciliation?
        var reconciliationError: String?
        if reconcile {
            do { reconciliation = try value.reconcile() } catch {
                reconciliationError = Self.message(error)
            }
        }
        let snapshot = try value.snapshot()
        var rows: [SamplePhotoRow] = []
        for object in snapshot.objects where object.status != .removed {
            do {
                guard let content = try value.read(objectID: object.objectID) else {
                    rows.append(
                        SamplePhotoRow(
                            object: object, envelope: nil,
                            readError: object.status == .pending
                                ? "Write pending; no committed image is available."
                                : "The active image is unavailable."))
                    continue
                }
                guard content.contentType == .binary, content.revision == object.revision else {
                    throw WorkoutError(
                        "photo-content",
                        "The stored photo payload is not a supported typed envelope.")
                }
                let envelope = try SamplePhotoEnvelope.decode(
                    content.payload, objectID: object.objectID, purpose: object.purpose)
                rows.append(SamplePhotoRow(object: object, envelope: envelope, readError: nil))
            } catch {
                // A damaged payload remains individually removable by authenticated journal identity.
                rows.append(
                    SamplePhotoRow(object: object, envelope: nil, readError: Self.message(error)))
            }
        }
        rows.sort {
            let left = $0.envelope?.localDay ?? ""
            let right = $1.envelope?.localDay ?? ""
            if left != right { return left > right }
            return $0.id.uuidString < $1.id.uuidString
        }
        return SamplePhotoJournalState(
            snapshot: snapshot, rows: rows, reconciliation: reconciliation,
            reconciliationError: reconciliationError)
    }
    public func save(_ draft: SamplePhotoDraft) throws -> OwnerAttachmentReceipt {
        try opened().put(
            actionID: draft.actionID, objectID: draft.envelope.objectID, expectedRevision: nil,
            purpose: draft.envelope.purpose.attachmentPurpose, contentType: .binary,
            payload: draft.envelope.canonicalData)
    }
    public func remove(objectID: UUID, revision: Int, actionID: UUID) throws
        -> OwnerAttachmentReceipt
    {
        try opened().remove(
            actionID: actionID, objectID: objectID, expectedRevision: revision,
            erasure: .allRegisteredCopies)
    }
    public func close() {
        coordinator?.close()
        coordinator = nil
    }
    public func reopen() throws -> SamplePhotoJournalState {
        close()
        return try load(reconcile: true)
    }
    public static func message(_ error: Error) -> String {
        if let value = error as? WorkoutError { return "\(value.code): \(value.message)" }
        return "The generated photo journal is unavailable. Reopen it before retrying."
    }
}

@MainActor public final class SamplePhotoJournalModel: ObservableObject {
    @Published public private(set) var state: SamplePhotoJournalState?
    @Published public private(set) var draft: SamplePhotoDraft?
    @Published public private(set) var selectedPreview: SamplePhotoEnvelope?
    @Published public private(set) var isWorking = false
    @Published public private(set) var isSaveUnconfirmed = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var actionMessage: String?
    private let port: any SamplePhotoJournalPort
    public let timeZone: String
    public let parent: SamplePhotoParentReference?
    public init(
        sampleRoot: URL, timeZone: String = "America/Mazatlan",
        parent: SamplePhotoParentReference? = nil
    ) throws {
        _ = try SamplePhotoEnvelope.localNoon(day: "2035-02-22", zone: timeZone)
        port = try SamplePhotoJournalAdapter(sampleRoot: sampleRoot)
        self.timeZone = timeZone
        self.parent = parent
    }
    public init(
        port: any SamplePhotoJournalPort, timeZone: String = "America/Mazatlan",
        parent: SamplePhotoParentReference? = nil
    ) throws {
        _ = try SamplePhotoEnvelope.localNoon(day: "2035-02-22", zone: timeZone)
        self.port = port
        self.timeZone = timeZone
        self.parent = parent
    }
    /// Memory-only until Save. A new preview gets a new object/action identity.
    public func preparePreview(purpose: SamplePhotoPurpose, date: Date) {
        guard !isWorking else { return }
        guard !isSaveUnconfirmed else {
            errorMessage =
                "The previous save is unconfirmed. Retry that same image before starting another preview."
            return
        }
        do {
            let envelope = try SamplePhotoEnvelope(
                objectID: UUID(), purpose: purpose,
                localDay: SamplePhotoEnvelope.localDay(for: date, zone: timeZone),
                timeZone: timeZone, parent: parent)
            draft = SamplePhotoDraft(envelope: envelope)
            selectedPreview = envelope
            errorMessage = nil
            actionMessage = "Preview only. Save explicitly to keep this generated image."
        } catch { errorMessage = SamplePhotoJournalAdapter.message(error) }
    }
    public func discardPreview() {
        guard !isWorking else { return }
        guard !isSaveUnconfirmed else {
            errorMessage = "This save is unconfirmed. Keep its preview and retry the same save."
            return
        }
        selectedPreview = nil
        draft = nil
    }
    public func previewSaved(_ row: SamplePhotoRow) {
        guard !isWorking else { return }
        guard !isSaveUnconfirmed else {
            errorMessage = "Resolve the unconfirmed save before opening another image."
            return
        }
        selectedPreview = row.envelope
    }
    public func open() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        state = nil
        if !isSaveUnconfirmed { selectedPreview = nil }
        do {
            state = try await port.reopen()
            errorMessage = nil
            actionMessage =
                isSaveUnconfirmed
                ? "Read completed. The save acknowledgement is still unconfirmed; retry the same image."
                : "Read completed from the separate generated-image journal."
        } catch { errorMessage = SamplePhotoJournalAdapter.message(error) }
    }
    public func savePreview() async {
        guard !isWorking, let draft else { return }
        guard state != nil || isSaveUnconfirmed else {
            errorMessage = "Reopen the sample journal before saving."
            return
        }
        isWorking = true
        defer { isWorking = false }
        // A thrown response can occur after durable commit. Never guess that no
        // bytes were accepted from an error or a missing/unavailable projection.
        let wasAlreadyUnconfirmed = isSaveUnconfirmed
        isSaveUnconfirmed = true
        do {
            let receipt = try await port.save(draft)
            isSaveUnconfirmed = false
            actionMessage =
                receipt.replay
                ? "This generated image was already saved." : "Generated image saved."
            self.draft = nil
            selectedPreview = nil
            do {
                state = try await port.load(reconcile: false)
                errorMessage = nil
            } catch {
                state = nil
                errorMessage =
                    "Save was acknowledged; reading the current journal failed. "
                    + SamplePhotoJournalAdapter.message(error)
            }
        } catch {
            let code = (error as? WorkoutError)?.code
            if !wasAlreadyUnconfirmed
                && (code == "owner-object-bound" || code == "owner-write-bound")
            {
                // These two coordinator guards reject a new action before its
                // intent is saved. Never apply that inference to an uncertain replay.
                isSaveUnconfirmed = false
                errorMessage = "Save was not accepted. " + SamplePhotoJournalAdapter.message(error)
                actionMessage =
                    "The bounded sample journal is full. This unsaved preview can be closed."
            } else {
                errorMessage = "Save is unconfirmed. " + SamplePhotoJournalAdapter.message(error)
                actionMessage =
                    "Retry this same generated image to obtain its save acknowledgement."
                selectedPreview = draft.envelope
            }
            // Keep the exact object/action/content even when refresh is unavailable.
            state = try? await port.load(reconcile: false)
        }
    }
    public func remove(_ row: SamplePhotoRow, actionID: UUID = UUID()) async {
        guard !isWorking else { return }
        guard !isSaveUnconfirmed else {
            errorMessage = "Resolve the unconfirmed save before removing an image."
            return
        }
        guard state != nil else {
            errorMessage = "Reopen the sample journal before removing."
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await port.remove(
                objectID: row.id, revision: row.object.revision, actionID: actionID)
            selectedPreview = nil
            if draft?.envelope.objectID == row.id { draft = nil }
            do {
                state = try await port.load(reconcile: false)
                errorMessage = nil
                actionMessage =
                    state!.snapshot.pendingCleanup == 0
                    ? "Logically removed. Registered sample payload cleanup is complete."
                    : "Logically removed. Registered payload cleanup is still pending; Reopen retries it."
            } catch {
                state = nil
                errorMessage =
                    "Removal was acknowledged; cleanup status is unavailable. "
                    + SamplePhotoJournalAdapter.message(error)
            }
        } catch {
            errorMessage = SamplePhotoJournalAdapter.message(error)
            state = try? await port.load(reconcile: false)
        }
    }
}
