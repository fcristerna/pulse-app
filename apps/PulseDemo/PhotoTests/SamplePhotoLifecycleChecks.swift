import CryptoKit
import Foundation
import ImageIO

private struct PhotoCheckFailure: Error { let message: String }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try value() else { throw PhotoCheckFailure(message: message) }
}
private func reject(_ body: () throws -> Void) throws {
    do { try body() } catch is WorkoutError { return }
    throw PhotoCheckFailure(message: "Expected a validated photo/coordinator refusal")
}
private func owner(_ root: URL) throws -> OwnerAttachmentCoordinator {
    try OwnerAttachmentCoordinator(
        directory: SamplePhotoDemoKeyProvider.directory(under: root),
        namespace: SamplePhotoDemoKeyProvider.namespace,
        journalKey: SamplePhotoDemoKeyProvider.journalKey(),
        objectKey: SamplePhotoDemoKeyProvider.objectKey())
}
private func fixture(
    _ purpose: SamplePhotoPurpose = .meal, day: String = "2035-02-22",
    parent: SamplePhotoParentReference? = nil
) throws -> SamplePhotoDraft {
    SamplePhotoDraft(
        envelope: try SamplePhotoEnvelope(
            objectID: UUID(), purpose: purpose,
            localDay: day, timeZone: "America/Mazatlan", parent: parent))
}
private func storageFile(_ root: URL, _ storageID: UUID) throws -> URL {
    try SamplePhotoDemoKeyProvider.directory(under: root)
        .appendingPathComponent("objects/\(storageID.uuidString.lowercased())/active.pulsevault")
}
private func contents(_ root: URL) throws -> [String: Data] {
    guard
        let iterator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey])
    else { return [:] }
    var result: [String: Data] = [:]
    for case let file as URL in iterator
    where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        result[file.path] = try Data(contentsOf: file)
    }
    return result
}

/// Fault transport delegates every accepted write to the real coordinator first.
/// Read loss and a later bounded preflight refusal are independent controls.
private actor PhotoAcknowledgementPort: SamplePhotoJournalPort {
    let base: SamplePhotoJournalAdapter
    private var loseNextAcknowledgement = true
    private var readsUnavailable = false
    private var nextPreflightCode: String?
    private var attemptedDrafts: [SamplePhotoDraft] = []
    private var storedReceipts: [OwnerAttachmentReceipt] = []
    init(sampleRoot: URL) throws { base = try SamplePhotoJournalAdapter(sampleRoot: sampleRoot) }
    func load(reconcile: Bool) async throws -> SamplePhotoJournalState {
        guard !readsUnavailable else {
            throw WorkoutError("photo-test-read-unavailable", "Generated read outage.")
        }
        return try await base.load(reconcile: reconcile)
    }
    func reopen() async throws -> SamplePhotoJournalState {
        guard !readsUnavailable else {
            throw WorkoutError("photo-test-read-unavailable", "Generated reopen outage.")
        }
        return try await base.reopen()
    }
    func save(_ draft: SamplePhotoDraft) async throws -> OwnerAttachmentReceipt {
        attemptedDrafts.append(draft)
        if let code = nextPreflightCode {
            nextPreflightCode = nil
            throw WorkoutError(code, "Controlled replay preflight refusal.")
        }
        let receipt = try await base.save(draft)
        storedReceipts.append(receipt)
        if loseNextAcknowledgement {
            loseNextAcknowledgement = false
            readsUnavailable = true
            throw WorkoutError(
                "photo-test-acknowledgement-lost",
                "Generated response loss after actual durable commit.")
        }
        return receipt
    }
    func remove(objectID: UUID, revision: Int, actionID: UUID) async throws
        -> OwnerAttachmentReceipt
    {
        try await base.remove(objectID: objectID, revision: revision, actionID: actionID)
    }
    func setReadsUnavailable(_ value: Bool) { readsUnavailable = value }
    func refuseNextSave(_ code: String) { nextPreflightCode = code }
    func attempts() -> [SamplePhotoDraft] { attemptedDrafts }
    func receipts() -> [OwnerAttachmentReceipt] { storedReceipts }
}

@main struct SamplePhotoLifecycleChecks {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var groups: [String] = []
        for purpose in SamplePhotoPurpose.allCases {
            let source = CGImageSourceCreateWithData(purpose.generatedPNG as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            try require(image.width == 64 && image.height == 64, "Generated PNG dimensions changed")
            try require(purpose.generatedPNG.count < 512, "Fixture unexpectedly grew")
        }
        let composed = try SamplePhotoParentReference(kind: .meal, id: "caf\u{e9}", revision: 2)
        let decomposed = try SamplePhotoParentReference(kind: .meal, id: "cafe\u{301}", revision: 2)
        try require(composed != decomposed, "Parent IDs lost exact UTF-8 identity")
        let earlier = try SamplePhotoParentReference(kind: .meal, id: composed.id, revision: 1)
        let otherKind = try SamplePhotoParentReference(
            kind: .bodyWeight, id: composed.id, revision: 2)
        try require(
            earlier != composed && earlier.refersToSameEntry(as: composed),
            "A revision hid the same journal entry")
        try require(
            !composed.refersToSameEntry(as: decomposed)
                && !composed.refersToSameEntry(as: otherKind),
            "Photo scope crossed a byte-distinct identity or entry kind")
        let draft = try fixture(parent: composed)
        let encoded = try draft.envelope.canonicalData
        try require(
            SamplePhotoEnvelope.decode(
                encoded, objectID: draft.envelope.objectID, purpose: .mealPhotoThumbnail)
                == draft.envelope,
            "Typed canonical envelope did not roundtrip")
        try reject {
            _ = try SamplePhotoEnvelope.decode(
                encoded, objectID: UUID(), purpose: .mealPhotoThumbnail)
        }
        try reject {
            _ = try SamplePhotoEnvelope.decode(
                encoded, objectID: draft.envelope.objectID, purpose: .progressPhotoThumbnail)
        }
        try reject { _ = try fixture(.progress, parent: composed) }
        try reject { _ = try fixture(day: "2035-02-30") }
        try reject {
            _ = try SamplePhotoEnvelope.localNoon(day: "2011-12-30", zone: "Pacific/Apia")
        }
        try reject { _ = try SamplePhotoEnvelope.localNoon(day: "2035-02-22", zone: "-07:00") }
        var changed = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        changed["extra"] = "not accepted"
        try reject {
            _ = try SamplePhotoEnvelope.decode(
                JSONSerialization.data(
                    withJSONObject: changed, options: [.sortedKeys, .withoutEscapingSlashes]),
                objectID: draft.envelope.objectID, purpose: .mealPhotoThumbnail)
        }
        changed.removeValue(forKey: "extra")
        changed["png"] = Data("not a generated PNG".utf8).base64EncodedString()
        try reject {
            _ = try SamplePhotoEnvelope.decode(
                JSONSerialization.data(
                    withJSONObject: changed, options: [.sortedKeys, .withoutEscapingSlashes]),
                objectID: draft.envelope.objectID, purpose: .mealPhotoThumbnail)
        }
        groups.append(
            "generated-png-dimensions-exact-parent-bytes-strict-envelope-and-calendar-validation")

        let previewRoot = root.appendingPathComponent("preview")
        let model = try SamplePhotoJournalModel(sampleRoot: previewRoot)
        let date = try SamplePhotoEnvelope.localNoon(day: "2035-02-22", zone: model.timeZone)
        model.preparePreview(purpose: .meal, date: date)
        try require(
            !FileManager.default.fileExists(atPath: previewRoot.path),
            "Preview created persistent state")
        await model.savePreview()
        try require(
            model.state == nil && model.errorMessage != nil && model.draft != nil,
            "Unopened model silently saved")
        await model.open()
        let beforePreview = try contents(previewRoot)
        model.preparePreview(purpose: .progress, date: date)
        try require(
            contents(previewRoot) == beforePreview && model.state?.rows.isEmpty == true,
            "Preview wrote to the journal")
        model.discardPreview()
        try require(
            model.draft == nil && model.selectedPreview == nil
                && contents(previewRoot) == beforePreview, "Discard changed persistent state")
        model.preparePreview(purpose: .meal, date: date)
        await model.savePreview()
        try require(
            model.errorMessage == nil && model.draft == nil && model.state?.rows.count == 1,
            "Explicit model save failed")
        await model.open()
        try require(
            model.state?.rows.count == 1 && model.state?.rows[0].envelope?.localDay == "2035-02-22",
            "Model reopen lost its dated photo")
        groups.append("preview-and-discard-memory-only-explicit-save-and-model-reopen")

        let pairedRoot = root.appendingPathComponent("paired")
        try FileManager.default.createDirectory(at: pairedRoot, withIntermediateDirectories: true)
        let sentinel = pairedRoot.appendingPathComponent("parent-journal-sentinel")
        try Data("UNCHANGED_PARENT_ENTITY".utf8).write(to: sentinel)
        let adapter = try SamplePhotoJournalAdapter(sampleRoot: pairedRoot)
        let meal = try fixture(parent: composed)
        let progress = try fixture(.progress, day: "2035-02-21")
        let first = try await adapter.save(meal)
        let replay = try await adapter.save(meal)
        _ = try await adapter.save(progress)
        try require(
            !first.replay && replay.replay && first.actionID == replay.actionID,
            "Exact save replay changed receipt identity")
        await adapter.close()
        let reopened = try await adapter.reopen()
        try require(
            reopened.rows.count == 2 && reopened.rows[0].id == meal.envelope.objectID
                && reopened.rows[0].envelope?.parent?.id.utf8.elementsEqual(composed.id.utf8)
                    == true,
            "Reopen lost purpose/day/parent exact identity")
        _ = try await adapter.remove(
            objectID: meal.envelope.objectID, revision: 1, actionID: UUID())
        let afterRemove = try await adapter.reopen()
        try require(
            afterRemove.rows.map(\.id) == [progress.envelope.objectID]
                && afterRemove.snapshot.pendingCleanup == 0,
            "Scoped removal changed another image or hid cleanup")
        try require(
            Data(contentsOf: sentinel) == Data("UNCHANGED_PARENT_ENTITY".utf8),
            "Photo removal touched a parent journal")
        do {
            _ = try await adapter.save(SamplePhotoDraft(envelope: meal.envelope));
            throw PhotoCheckFailure(message: "Removed ID reused")
        } catch let error as WorkoutError {
            try require(error.code == "owner-object-removed", "Wrong terminal refusal")
        }
        groups.append(
            "two-dated-purposes-exact-save-replay-reopen-scoped-delete-and-terminal-no-reuse")

        let blockedRoot = root.appendingPathComponent("blocked")
        let blockedModel = try SamplePhotoJournalModel(sampleRoot: blockedRoot)
        await blockedModel.open()
        blockedModel.preparePreview(purpose: .progress, date: date)
        await blockedModel.savePreview()
        let blockedRow = blockedModel.state!.rows[0]
        let blockedFile = try storageFile(blockedRoot, blockedRow.object.activeStorageID!)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: blockedFile.path)
        await blockedModel.remove(blockedRow)
        try require(
            blockedModel.state?.rows.isEmpty == true
                && blockedModel.state?.snapshot.pendingCleanup == 1
                && blockedModel.actionMessage?.contains("still pending") == true
                && FileManager.default.fileExists(atPath: blockedFile.path),
            "Model claimed physical removal while cleanup was blocked")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: blockedFile.path)
        await blockedModel.open()
        try require(
            blockedModel.state?.snapshot.pendingCleanup == 0
                && !FileManager.default.fileExists(atPath: blockedFile.path),
            "Explicit reopen did not retry registered cleanup")
        groups.append("logical-removal-visible-during-blocked-cleanup-and-explicit-reopen-recovery")

        let pendingRoot = root.appendingPathComponent("corrupt-pending")
        let pendingOwner = try owner(pendingRoot)
        let pending = try fixture()
        do {
            _ = try pendingOwner.put(
                actionID: pending.actionID, objectID: pending.envelope.objectID,
                expectedRevision: nil,
                purpose: .mealPhotoThumbnail, contentType: .binary,
                payload: pending.envelope.canonicalData,
                checkpoint: { point in
                    if point == .afterBlobStored {
                        throw PhotoCheckFailure(message: "Generated process-stop boundary")
                    }
                })
        } catch is PhotoCheckFailure {}
        let pendingID = try pendingOwner.snapshot().registeredStorageIDs[0]
        try Data("invalid generated ciphertext".utf8).write(to: storageFile(pendingRoot, pendingID))
        pendingOwner.close()
        let pendingAdapter = try SamplePhotoJournalAdapter(sampleRoot: pendingRoot)
        let pendingState = try await pendingAdapter.reopen()
        try require(
            pendingState.reconciliationError != nil && pendingState.rows.count == 1
                && pendingState.rows[0].envelope == nil
                && pendingState.rows[0].object.revision == 0,
            "Recovery error hid a removable pending journal identity")
        _ = try await pendingAdapter.remove(
            objectID: pending.envelope.objectID, revision: 0, actionID: UUID())
        let clearedPending = try await pendingAdapter.reopen()
        try require(
            clearedPending.rows.isEmpty && clearedPending.snapshot.pendingCleanup == 0,
            "Corrupt pending write could not be terminally removed")
        groups.append("unreadable-pending-payload-visible-with-recovery-error-and-scoped-remove")

        let malformedRoot = root.appendingPathComponent("malformed")
        let malformedOwner = try owner(malformedRoot)
        let malformedID = UUID()
        _ = try malformedOwner.put(
            actionID: UUID(), objectID: malformedID, expectedRevision: nil,
            purpose: .mealPhotoThumbnail, contentType: .binary,
            payload: Data("NOT_A_TYPED_PHOTO".utf8))
        malformedOwner.close()
        let malformed = try SamplePhotoJournalAdapter(sampleRoot: malformedRoot)
        let malformedState = try await malformed.reopen()
        try require(
            malformedState.rows.count == 1 && malformedState.rows[0].envelope == nil
                && malformedState.rows[0].readError != nil,
            "Unavailable image was silently omitted or displayed as a valid photo")
        _ = try await malformed.remove(objectID: malformedID, revision: 1, actionID: UUID())
        let malformedAfterRemove = try await malformed.reopen()
        try require(
            malformedAfterRemove.rows.isEmpty, "Malformed image was not individually removable")
        groups.append(
            "unsupported-active-payload-is-unavailable-and-removable-not-an-empty-journal")

        let unavailableRoot = root.appendingPathComponent("unavailable")
        let unavailableDirectory = try SamplePhotoDemoKeyProvider.directory(under: unavailableRoot)
        try FileManager.default.createDirectory(
            at: unavailableDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755])
        let unavailableModel = try SamplePhotoJournalModel(sampleRoot: unavailableRoot)
        await unavailableModel.open()
        try require(
            unavailableModel.state == nil && unavailableModel.errorMessage != nil,
            "Unavailable root appeared as a successfully read empty journal")
        groups.append("insecure-root-unavailable-distinct-from-read-empty-no-silent-reset")

        let lostRoot = root.appendingPathComponent("actual-commit-lost-ack")
        let lostPort = try PhotoAcknowledgementPort(sampleRoot: lostRoot)
        let lostModel = try SamplePhotoJournalModel(port: lostPort, parent: composed)
        await lostModel.open()
        lostModel.preparePreview(purpose: .meal, date: date)
        let exactDraft = lostModel.draft!
        await lostModel.savePreview()
        try require(
            lostModel.isSaveUnconfirmed && lostModel.state == nil && lostModel.draft == exactDraft
                && lostModel.selectedPreview == exactDraft.envelope,
            "Committed/lost acknowledgement did not retain its exact operation")
        let lostOwner = try owner(lostRoot)
        let durableValue = try lostOwner.read(objectID: exactDraft.envelope.objectID)
        try require(
            lostOwner.snapshot().objects.count == 1
                && durableValue?.payload == exactDraft.envelope.canonicalData,
            "Lost-ack control did not actually commit the typed image before throwing")
        lostOwner.close()
        lostModel.discardPreview()
        lostModel.preparePreview(purpose: .progress, date: date)
        try require(
            lostModel.isSaveUnconfirmed && lostModel.draft == exactDraft
                && lostModel.selectedPreview == exactDraft.envelope,
            "Discard or new preview forgot the unconfirmed identity")
        await lostModel.open()
        try require(
            lostModel.isSaveUnconfirmed && lostModel.state == nil && lostModel.draft == exactDraft
                && lostModel.selectedPreview == exactDraft.envelope,
            "Unavailable reopen discarded the in-memory exact retry")
        await lostPort.setReadsUnavailable(false)
        await lostModel.open()
        try require(
            lostModel.isSaveUnconfirmed && lostModel.state?.rows.count == 1
                && lostModel.draft == exactDraft
                && lostModel.selectedPreview == exactDraft.envelope
                && lostModel.actionMessage?.contains("still unconfirmed") == true,
            "Readable reopen falsely inferred acknowledgement or failed to preserve resumable preview"
        )
        let savedRow = lostModel.state!.rows[0]
        lostModel.previewSaved(savedRow)
        await lostModel.remove(savedRow)
        try require(
            lostModel.isSaveUnconfirmed && lostModel.draft == exactDraft
                && lostModel.state?.rows.count == 1,
            "Another read/removal bypassed unconfirmed save resolution")
        groups.append(
            "actual-durable-commit-lost-ack-blocks-discard-new-preview-and-preserves-exact-reopen")

        // A code that is definitive for an initial submission cannot retrospectively
        // prove that a prior uncertain attempt was never accepted.
        await lostPort.refuseNextSave("owner-write-bound")
        await lostModel.savePreview()
        try require(
            lostModel.isSaveUnconfirmed && lostModel.draft == exactDraft,
            "A replay preflight code cleared an earlier uncertain acceptance")
        await lostPort.setReadsUnavailable(true)
        await lostModel.open()
        try require(
            lostModel.state == nil && lostModel.isSaveUnconfirmed,
            "Replay outage control did not make projection unavailable")
        await lostModel.savePreview()
        try require(
            !lostModel.isSaveUnconfirmed && lostModel.draft == nil
                && lostModel.selectedPreview == nil && lostModel.state == nil
                && lostModel.errorMessage?.contains("Save was acknowledged") == true,
            "Exact retry was blocked by unavailable projection or ACK conflated with refresh failure"
        )
        let attempts = await lostPort.attempts()
        let storedReceipts = await lostPort.receipts()
        try require(
            attempts.count == 3 && attempts.allSatisfy { $0 == exactDraft }
                && storedReceipts.count == 2 && !storedReceipts[0].replay
                && storedReceipts[1].replay,
            "Unconfirmed retry issued a new identity/content or did not replay real durable storage"
        )
        await lostPort.setReadsUnavailable(false)
        await lostModel.open()
        try require(
            !lostModel.isSaveUnconfirmed && lostModel.state?.rows.count == 1
                && lostModel.state?.snapshot.registeredStorageIDs.count == 1
                && lostModel.state?.rows[0].object.revision == 1,
            "Resolving the acknowledgement duplicated its logical or storage identity")
        groups.append(
            "exact-retry-works-with-unavailable-projection-uncertain-bound-does-not-clear-and-ack-read-failure-is-distinct"
        )

        let boundRoot = root.appendingPathComponent("actual-first-object-bound")
        let boundAdapter = try SamplePhotoJournalAdapter(sampleRoot: boundRoot)
        for _ in 0..<OwnerAttachmentCoordinator.maximumObjects {
            _ = try await boundAdapter.save(fixture())
        }
        let boundModel = try SamplePhotoJournalModel(port: boundAdapter)
        await boundModel.open()
        boundModel.preparePreview(purpose: .meal, date: date)
        let neverAccepted = boundModel.draft!
        await boundModel.savePreview()
        try require(
            !boundModel.isSaveUnconfirmed && boundModel.draft == neverAccepted
                && boundModel.errorMessage?.contains("owner-object-bound") == true
                && boundModel.state?.snapshot.objects.count
                    == OwnerAttachmentCoordinator.maximumObjects,
            "Actual initial capacity guard was latched as uncertain or persisted another object")
        boundModel.discardPreview()
        try require(
            boundModel.draft == nil && boundModel.selectedPreview == nil,
            "Definitively never-accepted preview could not be closed")
        groups.append("actual-initial-object-capacity-refusal-remains-definitive-and-discardable")

        let writeBoundRoot = root.appendingPathComponent("actual-first-write-bound")
        let writeBoundOwner = try owner(writeBoundRoot)
        let repeated = try fixture()
        for revision in 0..<OwnerAttachmentCoordinator.maximumWrites {
            _ = try writeBoundOwner.put(
                actionID: UUID(), objectID: repeated.envelope.objectID,
                expectedRevision: revision == 0 ? nil : revision, purpose: .mealPhotoThumbnail,
                contentType: .binary, payload: repeated.envelope.canonicalData)
        }
        writeBoundOwner.close()
        let writeBoundModel = try SamplePhotoJournalModel(sampleRoot: writeBoundRoot)
        await writeBoundModel.open()
        writeBoundModel.preparePreview(purpose: .meal, date: date)
        await writeBoundModel.savePreview()
        try require(
            !writeBoundModel.isSaveUnconfirmed
                && writeBoundModel.errorMessage?.contains("owner-write-bound") == true
                && writeBoundModel.state?.snapshot.objects.count == 1
                && writeBoundModel.state?.snapshot.registeredStorageIDs.count
                    == OwnerAttachmentCoordinator.maximumWrites,
            "Actual initial write bound was latched as uncertain or persisted its unsaved reservation"
        )
        writeBoundModel.discardPreview()
        try require(
            writeBoundModel.draft == nil, "Initial write capacity refusal could not be discarded")
        groups.append(
            "actual-initial-write-capacity-refusal-does-not-save-a-new-object-reservation")

        for folder in [
            previewRoot, pairedRoot, blockedRoot, pendingRoot, malformedRoot, lostRoot, boundRoot,
            writeBoundRoot,
        ] {
            let directory = try SamplePhotoDemoKeyProvider.directory(under: folder)
            for (path, bytes) in try contents(directory) where !path.hasSuffix(".vault.lock") {
                let wire = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
                try require(
                    Set(wire.keys).isSubset(of: ["format", "version", "algorithm", "sealed"]),
                    "Unsealed metadata sidecar appeared")
                try require(
                    bytes.range(of: Data("2035-02-22".utf8)) == nil
                        && bytes.range(of: Data("NOT_A_TYPED_PHOTO".utf8)) == nil,
                    "Cleartext typed content appeared on disk")
            }
        }
        groups.append("typed-payload-and-journal-metadata-encrypted-no-plaintext-sidecars")
        let report: [String: Any] = [
            "status": "PASS", "groups": groups, "synthetic_only": true,
            "keychain_operations": 0, "photo_library_operations": 0,
            "physical_protection_tested": false,
            "ui_execution": "not run; authored tests require host integration",
        ]
        print(
            String(
                data: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
                encoding: .utf8)!)
    }
}
