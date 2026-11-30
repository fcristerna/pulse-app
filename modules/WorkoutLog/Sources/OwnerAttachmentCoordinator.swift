import CryptoKit
import Darwin
import Foundation

private func ownerError(_ code: String, _ message: String) -> WorkoutError {
    WorkoutError(code, message)
}
private func ownerID(_ id: UUID) -> String { id.uuidString.lowercased() }
private func ownerEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}
private func ownerHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

public enum OwnerAttachmentStatus: String, Codable, Sendable { case pending, active, removed }
public enum OwnerAttachmentAction: String, Codable, Sendable { case put, remove }
public enum OwnerAttachmentErasure: String, Sendable { case allRegisteredCopies }
public struct OwnerAttachmentReceipt: Codable, Equatable, Sendable {
    public let actionID: UUID
    public let objectID: UUID
    public let revision: Int
    public let kind: OwnerAttachmentAction
    public let payloadDigest: String?
    public let replay: Bool
}
public struct OwnerAttachmentObject: Codable, Equatable, Sendable {
    public let objectID: UUID
    public let purpose: SealedAttachmentPurpose
    public let revision: Int
    public let status: OwnerAttachmentStatus
    public let activeStorageID: UUID?
}
public struct OwnerAttachmentSnapshot: Codable, Equatable, Sendable {
    public let objects: [OwnerAttachmentObject]
    public let registeredStorageIDs: [UUID]
    public let pendingWrites: Int
    public let pendingCleanup: Int
    public let retainedRecoveryCopies: Int
}
public struct OwnerAttachmentValue: Sendable {
    public let objectID: UUID
    public let revision: Int
    public let payload: Data
    public let contentType: SealedAttachmentContentType
}
public struct OwnerAttachmentReconciliation: Codable, Equatable, Sendable {
    public var committedWrites = 0
    public var awaitingPayload = 0
    public var cleanedStorage = 0
    public var blockedCleanup = 0
}
enum OwnerAttachmentCheckpoint {
    case afterPreparedJournal, afterBlobStored, afterLinkedJournal
    case afterLogicalRemoveJournal, afterBlobErased
}
private enum OwnerActionPhase: String, Codable { case prepared, committed, aborted }
private enum OwnerStoragePhase: String, Codable {
    case prepared, active, cleanup, retainedRecovery, erased
}
private struct OwnerObjectRow: Codable {
    let id: UUID
    let purpose: SealedAttachmentPurpose
    var revision: Int
    var status: OwnerAttachmentStatus
    var activeStorageID: UUID?
}
private struct OwnerActionRow: Codable {
    let id: UUID
    let objectID: UUID
    let kind: OwnerAttachmentAction
    let expectedRevision: Int?
    let targetRevision: Int
    let fingerprint: String
    let storageID: UUID?
    var phase: OwnerActionPhase
}
private struct OwnerStorageRow: Codable {
    let id: UUID
    let objectID: UUID
    let actionID: UUID
    let purpose: SealedAttachmentPurpose
    let contentType: SealedAttachmentContentType
    let payloadDigest: String
    let payloadBytes: Int
    var phase: OwnerStoragePhase
    var eraseRecovery: Bool
    var cleanupError: String?
}
private struct OwnerJournal: Codable {
    let version: Int
    let namespace: String
    var objects: [String: OwnerObjectRow]
    var actions: [String: OwnerActionRow]
    var storage: [String: OwnerStorageRow]
    init(namespace: String) {
        version = 1
        self.namespace = namespace
        objects = [:]
        actions = [:]
        storage = [:]
    }
}
private struct OwnerEnvelope: Codable {
    let format: String
    let version: Int
    let sealed: Data
}

/// Bounded generated protocol: the owner lock serializes every journal/blob action.
/// Journal intents precede storage; links precede acknowledgement; terminal unlink
/// precedes cleanup. Metadata, receipts and terminal IDs are encrypted at rest.
public final class OwnerAttachmentCoordinator {
    public static let maximumObjects = 32
    public static let maximumWrites = 128
    private static let maximumJournalBytes = 256 * 1024
    private static let maximumWireBytes = 384 * 1024
    public let namespace: String
    private let directory: URL
    private let objectsDirectory: URL
    private var files: PilotVaultFiles?
    private var objectsGuard: PilotVaultFiles?
    private var journalKey: SymmetricKey?
    private var objectKey: SymmetricKey?

    public init(
        directory: URL, namespace: String, journalKey: SymmetricKey, objectKey: SymmetricKey
    ) throws {
        _ = try SealedAttachmentScope(
            namespace: namespace, purpose: .opaqueAttachment,
            objectID: UUID(uuidString: "00000000-0000-4000-8000-000000000000")!)
        guard journalKey.bitCount == 256, objectKey.bitCount == 256 else {
            throw ownerError("owner-key", "Inject 256-bit journal and object keys.")
        }
        self.directory = directory
        objectsDirectory = directory.appendingPathComponent("objects", isDirectory: true)
        self.namespace = namespace
        self.journalKey = journalKey
        self.objectKey = objectKey
        files = try PilotVaultFiles(directory: directory)
        objectsGuard = try PilotVaultFiles(directory: objectsDirectory)
    }

    public func put(
        actionID: UUID, objectID: UUID, expectedRevision: Int?, purpose: SealedAttachmentPurpose,
        contentType: SealedAttachmentContentType, payload: Data
    ) throws -> OwnerAttachmentReceipt {
        try put(
            actionID: actionID, objectID: objectID, expectedRevision: expectedRevision,
            purpose: purpose,
            contentType: contentType, payload: payload, checkpoint: { _ in })
    }
    func put(
        actionID: UUID, objectID: UUID, expectedRevision: Int?, purpose: SealedAttachmentPurpose,
        contentType: SealedAttachmentContentType, payload: Data,
        checkpoint: (OwnerAttachmentCheckpoint) throws -> Void
    ) throws -> OwnerAttachmentReceipt {
        guard !payload.isEmpty, payload.count <= SealedAttachmentStore.maximumPayloadBytes,
            expectedRevision == nil || (1...Self.maximumWrites).contains(expectedRevision!)
        else {
            throw ownerError(
                "owner-input",
                "Use a bounded payload and an explicit current positive revision for replacement.")
        }
        struct Command: Encodable {
            let kind = "put"
            let actionID: UUID
            let objectID: UUID
            let expectedRevision: Int?
            let purpose: SealedAttachmentPurpose
            let contentType: SealedAttachmentContentType
            let payloadDigest: String
            let payloadBytes: Int
        }
        let hash = ownerHash(
            try ownerEncoder().encode(
                Command(
                    actionID: actionID, objectID: objectID,
                    expectedRevision: expectedRevision, purpose: purpose, contentType: contentType,
                    payloadDigest: ownerHash(payload), payloadBytes: payload.count)))
        let (files, journalKey, objectKey) = try opened()
        return try files.withLock {
            var journal = try load(files: files, key: journalKey)
            _ = try reconcile(
                &journal, files: files, journalKey: journalKey, objectKey: objectKey,
                checkpoint: checkpoint)
            if let existing = journal.actions[ownerID(actionID)] {
                guard existing.fingerprint == hash else {
                    throw ownerError(
                        "owner-action-conflict", "This action ID has different content.")
                }
                if existing.phase == .committed {
                    return receipt(existing, journal: journal, replay: true)
                }
                guard existing.phase != .aborted else {
                    throw ownerError(
                        "owner-object-removed",
                        "This object was permanently removed from the journal.")
                }
            } else {
                if let object = journal.objects[ownerID(objectID)] {
                    guard object.status != .removed else {
                        throw ownerError(
                            "owner-object-removed", "A removed object identity cannot be reused.")
                    }
                    guard object.status == .active else {
                        throw ownerError(
                            "owner-write-pending",
                            "Resume the pending action before replacing this object.")
                    }
                    guard expectedRevision == object.revision else {
                        throw ownerError(
                            "owner-stale-revision", "Reload the current object revision.")
                    }
                    guard purpose == object.purpose else {
                        throw ownerError(
                            "owner-purpose-conflict", "An object's purpose is immutable.")
                    }
                } else {
                    guard expectedRevision == nil else {
                        throw ownerError(
                            "owner-object-missing", "A replacement needs an existing active object."
                        )
                    }
                    guard journal.objects.count < Self.maximumObjects else {
                        throw ownerError(
                            "owner-object-bound", "The bounded object registry is full.")
                    }
                    journal.objects[ownerID(objectID)] = OwnerObjectRow(
                        id: objectID, purpose: purpose, revision: 0,
                        status: .pending, activeStorageID: nil)
                }
                guard journal.storage.count < Self.maximumWrites else {
                    throw ownerError(
                        "owner-write-bound",
                        "The bounded write registry is full; removals remain available.")
                }
                let storageID = UUID()
                let target = (expectedRevision ?? 0) + 1
                journal.actions[ownerID(actionID)] = OwnerActionRow(
                    id: actionID, objectID: objectID, kind: .put,
                    expectedRevision: expectedRevision, targetRevision: target, fingerprint: hash,
                    storageID: storageID, phase: .prepared)
                journal.storage[ownerID(storageID)] = OwnerStorageRow(
                    id: storageID, objectID: objectID, actionID: actionID,
                    purpose: purpose, contentType: contentType, payloadDigest: ownerHash(payload),
                    payloadBytes: payload.count,
                    phase: .prepared, eraseRecovery: false, cleanupError: nil)
                try save(journal, files: files, key: journalKey)
                try checkpoint(.afterPreparedJournal)
            }
            let action = journal.actions[ownerID(actionID)]!
            let storage = journal.storage[ownerID(action.storageID!)]!
            let blob = try blobStore(storage, key: objectKey)
            _ = try blob.create(payload: payload, contentType: contentType, actionID: actionID)
            try checkpoint(.afterBlobStored)
            try verifyBlob(storage, blob: blob)
            try commit(action, journal: &journal)
            try save(journal, files: files, key: journalKey)
            try checkpoint(.afterLinkedJournal)
            _ = try cleanup(
                &journal, files: files, journalKey: journalKey, objectKey: objectKey,
                checkpoint: checkpoint)
            return receipt(journal.actions[ownerID(actionID)]!, journal: journal, replay: false)
        }
    }

    public func remove(
        actionID: UUID, objectID: UUID, expectedRevision: Int,
        erasure: OwnerAttachmentErasure
    ) throws -> OwnerAttachmentReceipt {
        try remove(
            actionID: actionID, objectID: objectID, expectedRevision: expectedRevision,
            erasure: erasure, checkpoint: { _ in })
    }
    func remove(
        actionID: UUID, objectID: UUID, expectedRevision: Int, erasure: OwnerAttachmentErasure,
        checkpoint: (OwnerAttachmentCheckpoint) throws -> Void
    ) throws -> OwnerAttachmentReceipt {
        guard (0...Self.maximumWrites).contains(expectedRevision) else {
            throw ownerError("owner-input", "Use the current bounded object revision.")
        }
        struct Command: Encodable {
            let kind = "remove"
            let actionID: UUID
            let objectID: UUID
            let expectedRevision: Int
            let erasure: String
        }
        let hash = ownerHash(
            try ownerEncoder().encode(
                Command(
                    actionID: actionID, objectID: objectID,
                    expectedRevision: expectedRevision, erasure: erasure.rawValue)))
        let (files, journalKey, objectKey) = try opened()
        return try files.withLock {
            var journal = try load(files: files, key: journalKey)
            if let existing = journal.actions[ownerID(actionID)] {
                guard existing.fingerprint == hash else {
                    throw ownerError(
                        "owner-action-conflict", "This action ID has different content.")
                }
                _ = try cleanup(
                    &journal, files: files, journalKey: journalKey, objectKey: objectKey,
                    checkpoint: checkpoint)
                return receipt(existing, journal: journal, replay: true)
            }
            guard var object = journal.objects[ownerID(objectID)] else {
                throw ownerError("owner-object-missing", "The object is not registered.")
            }
            guard object.status != .removed else {
                throw ownerError("owner-object-removed", "This object is already terminal.")
            }
            guard object.revision == expectedRevision else {
                throw ownerError("owner-stale-revision", "Reload the current object revision.")
            }
            object.revision += 1
            object.status = .removed
            object.activeStorageID = nil
            journal.objects[ownerID(objectID)] = object
            journal.actions[ownerID(actionID)] = OwnerActionRow(
                id: actionID, objectID: objectID, kind: .remove,
                expectedRevision: expectedRevision, targetRevision: object.revision,
                fingerprint: hash, storageID: nil, phase: .committed)
            for key in Array(journal.actions.keys)
            where journal.actions[key]!.objectID == objectID
                && journal.actions[key]!.phase == .prepared
            {
                journal.actions[key]!.phase = .aborted
            }
            for key in Array(journal.storage.keys) where journal.storage[key]!.objectID == objectID
            {
                journal.storage[key]!.phase = .cleanup
                journal.storage[key]!.eraseRecovery = true
            }
            try save(journal, files: files, key: journalKey)
            try checkpoint(.afterLogicalRemoveJournal)
            _ = try cleanup(
                &journal, files: files, journalKey: journalKey, objectKey: objectKey,
                checkpoint: checkpoint)
            return receipt(journal.actions[ownerID(actionID)]!, journal: journal, replay: false)
        }
    }
    public func snapshot() throws -> OwnerAttachmentSnapshot {
        let (files, journalKey, _) = try opened()
        return try files.withLock {
            let state = try load(files: files, key: journalKey)
            return OwnerAttachmentSnapshot(
                objects: state.objects.values.sorted { ownerID($0.id) < ownerID($1.id) }.map {
                    OwnerAttachmentObject(
                        objectID: $0.id, purpose: $0.purpose, revision: $0.revision,
                        status: $0.status, activeStorageID: $0.activeStorageID)
                },
                registeredStorageIDs: state.storage.values.map(\.id).sorted {
                    ownerID($0) < ownerID($1)
                },
                pendingWrites: state.actions.values.filter { $0.phase == .prepared }.count,
                pendingCleanup: state.storage.values.filter { $0.phase == .cleanup }.count,
                retainedRecoveryCopies: state.storage.values.filter {
                    $0.phase == .retainedRecovery
                }.count)
        }
    }
    public func read(objectID: UUID) throws -> OwnerAttachmentValue? {
        let (files, journalKey, objectKey) = try opened()
        return try files.withLock {
            let journal = try load(files: files, key: journalKey)
            guard let object = journal.objects[ownerID(objectID)], object.status == .active,
                let id = object.activeStorageID, let storage = journal.storage[ownerID(id)]
            else { return nil }
            let blob = try existingBlob(storage, key: objectKey)
            guard let blob, let value = try blob.readActive() else {
                throw ownerError("owner-blob-missing", "The active registered payload is missing.")
            }
            try verifyValue(value, storage: storage)
            return OwnerAttachmentValue(
                objectID: objectID, revision: object.revision,
                payload: value.payload, contentType: value.receipt.contentType)
        }
    }
    public func reconcile() throws -> OwnerAttachmentReconciliation {
        let (files, journalKey, objectKey) = try opened()
        return try files.withLock {
            var journal = try load(files: files, key: journalKey)
            return try reconcile(
                &journal, files: files, journalKey: journalKey, objectKey: objectKey,
                checkpoint: { _ in })
        }
    }
    public func close() {
        files = nil
        objectsGuard = nil
        journalKey = nil
        objectKey = nil
    }

    private func opened() throws -> (PilotVaultFiles, SymmetricKey, SymmetricKey) {
        guard let files, let journalKey, let objectKey else {
            throw ownerError("owner-closed", "The owner attachment session is closed.")
        }
        return (files, journalKey, objectKey)
    }
    private func blobDirectory(_ id: UUID) -> URL {
        objectsDirectory.appendingPathComponent(ownerID(id), isDirectory: true)
    }
    private func blobStore(_ storage: OwnerStorageRow, key: SymmetricKey) throws
        -> SealedAttachmentStore
    {
        try SealedAttachmentStore(
            directory: blobDirectory(storage.id),
            scope: SealedAttachmentScope(
                namespace: namespace, purpose: storage.purpose, objectID: storage.id), key: key)
    }
    private func existingBlob(_ storage: OwnerStorageRow, key: SymmetricKey) throws
        -> SealedAttachmentStore?
    {
        guard FileManager.default.fileExists(atPath: blobDirectory(storage.id).path) else {
            return nil
        }
        return try blobStore(storage, key: key)
    }
    private func verifyValue(_ value: SealedAttachmentValue, storage: OwnerStorageRow) throws {
        guard value.receipt.objectID == storage.id, value.receipt.actionID == storage.actionID,
            value.receipt.payloadDigest == storage.payloadDigest,
            value.receipt.payloadBytes == storage.payloadBytes,
            value.receipt.contentType == storage.contentType
        else {
            throw ownerError(
                "owner-blob-conflict",
                "The stored payload does not match its prepared journal intent.")
        }
    }
    private func verifyBlob(_ storage: OwnerStorageRow, blob: SealedAttachmentStore) throws {
        guard let value = try blob.readActive() else {
            throw ownerError("owner-blob-missing", "The prepared payload is missing.")
        }
        try verifyValue(value, storage: storage)
    }
    private func commit(_ action: OwnerActionRow, journal: inout OwnerJournal) throws {
        guard var object = journal.objects[ownerID(action.objectID)], object.status != .removed,
            object.revision == (action.expectedRevision ?? 0), let id = action.storageID
        else {
            throw ownerError(
                "owner-stale-revision",
                "The prepared write no longer belongs to the current object.")
        }
        if let old = object.activeStorageID {
            journal.storage[ownerID(old)]!.phase = .cleanup
            journal.storage[ownerID(old)]!.eraseRecovery = false
        }
        object.status = .active
        object.revision = action.targetRevision
        object.activeStorageID = id
        journal.objects[ownerID(object.id)] = object
        journal.actions[ownerID(action.id)]!.phase = .committed
        journal.storage[ownerID(id)]!.phase = .active
    }
    private func receipt(_ action: OwnerActionRow, journal: OwnerJournal, replay: Bool)
        -> OwnerAttachmentReceipt
    {
        OwnerAttachmentReceipt(
            actionID: action.id, objectID: action.objectID, revision: action.targetRevision,
            kind: action.kind,
            payloadDigest: action.storageID.flatMap { journal.storage[ownerID($0)]?.payloadDigest },
            replay: replay)
    }
    private func reconcile(
        _ journal: inout OwnerJournal, files: PilotVaultFiles, journalKey: SymmetricKey,
        objectKey: SymmetricKey, checkpoint: (OwnerAttachmentCheckpoint) throws -> Void
    ) throws -> OwnerAttachmentReconciliation {
        var report = OwnerAttachmentReconciliation()
        for action in journal.actions.values.filter({ $0.phase == .prepared }).sorted(by: {
            ownerID($0.id) < ownerID($1.id)
        }) {
            let storage = journal.storage[ownerID(action.storageID!)]!
            if let blob = try existingBlob(storage, key: objectKey), try blob.readActive() != nil {
                try verifyBlob(storage, blob: blob)
                try commit(action, journal: &journal)
                try save(journal, files: files, key: journalKey)
                report.committedWrites += 1
            } else {
                report.awaitingPayload += 1
            }
        }
        let cleaned = try cleanup(
            &journal, files: files, journalKey: journalKey, objectKey: objectKey,
            checkpoint: checkpoint)
        report.cleanedStorage = cleaned.cleanedStorage
        report.blockedCleanup = cleaned.blockedCleanup
        return report
    }
    private func cleanup(
        _ journal: inout OwnerJournal, files: PilotVaultFiles, journalKey: SymmetricKey,
        objectKey: SymmetricKey, checkpoint: (OwnerAttachmentCheckpoint) throws -> Void
    ) throws -> OwnerAttachmentReconciliation {
        var report = OwnerAttachmentReconciliation()
        for id in journal.storage.values.filter({ $0.phase == .cleanup }).map(\.id).sorted(by: {
            ownerID($0) < ownerID($1)
        }) {
            var row = journal.storage[ownerID(id)]!
            do {
                if let blob = try existingBlob(row, key: objectKey) {
                    let before = try blob.state()
                    if let ticket = before.active.ciphertextDigest {
                        _ = try blob.eraseActive(expectedCiphertextDigest: ticket)
                    }
                    if row.eraseRecovery, let ticket = before.recovery.ciphertextDigest {
                        _ = try blob.eraseRecovery(expectedCiphertextDigest: ticket)
                    }
                    try checkpoint(.afterBlobErased)
                    row.phase =
                        try blob.state().recovery.status == .missing ? .erased : .retainedRecovery
                } else {
                    try checkpoint(.afterBlobErased)
                    row.phase = .erased
                }
                row.cleanupError = nil
                journal.storage[ownerID(id)] = row
                try save(journal, files: files, key: journalKey)
                report.cleanedStorage += 1
            } catch let error as WorkoutError {
                row.cleanupError = error.code
                journal.storage[ownerID(id)] = row
                try save(journal, files: files, key: journalKey)
                report.blockedCleanup += 1
            }
        }
        return report
    }

    private func aad() throws -> Data {
        struct AAD: Encodable {
            let format = "pulse-owner-attachment-journal"; let version = 1; let namespace: String
        }
        return try ownerEncoder().encode(AAD(namespace: namespace))
    }
    private func validate(_ journal: OwnerJournal) throws {
        func invalid() -> WorkoutError {
            ownerError("owner-journal-state", "The bounded owner journal could not be verified.")
        }
        guard journal.version == 1, journal.namespace == namespace,
            journal.objects.count <= Self.maximumObjects,
            journal.storage.count <= Self.maximumWrites,
            journal.actions.count <= Self.maximumWrites + Self.maximumObjects
        else { throw invalid() }
        var pendingObjects = Set<UUID>()
        for (key, action) in journal.actions {
            guard key == ownerID(action.id), let object = journal.objects[ownerID(action.objectID)],
                action.expectedRevision == nil
                    || (0...Self.maximumWrites).contains(action.expectedRevision!),
                (1...Self.maximumWrites + 1).contains(action.targetRevision),
                action.targetRevision == (action.expectedRevision ?? 0) + 1,
                action.fingerprint.utf8.count == 64,
                action.fingerprint.utf8.allSatisfy({
                    (48...57).contains($0) || (97...102).contains($0)
                })
            else { throw invalid() }
            var identity: [String: Any] = [
                "kind": action.kind.rawValue,
                "actionID": action.id.uuidString, "objectID": action.objectID.uuidString,
            ]
            if let revision = action.expectedRevision { identity["expectedRevision"] = revision }
            if action.kind == .put {
                guard let id = action.storageID, let row = journal.storage[ownerID(id)],
                    row.actionID == action.id, row.objectID == action.objectID,
                    action.expectedRevision == nil || action.expectedRevision! > 0
                else { throw invalid() }
                identity["purpose"] = row.purpose.rawValue
                identity["contentType"] = row.contentType.rawValue
                identity["payloadDigest"] = row.payloadDigest
                identity["payloadBytes"] = row.payloadBytes
                if action.phase == .prepared {
                    guard object.status != .removed,
                        object.revision == (action.expectedRevision ?? 0),
                        row.phase == .prepared, pendingObjects.insert(action.objectID).inserted
                    else { throw invalid() }
                } else if action.phase == .committed {
                    guard action.targetRevision <= object.revision, row.phase != .prepared else {
                        throw invalid()
                    }
                } else {
                    guard object.status == .removed, row.phase != .active && row.phase != .prepared
                    else { throw invalid() }
                }
            } else {
                guard action.phase == .committed, action.storageID == nil,
                    action.expectedRevision != nil, object.status == .removed,
                    object.revision == action.targetRevision
                else { throw invalid() }
                identity["erasure"] = OwnerAttachmentErasure.allRegisteredCopies.rawValue
            }
            guard
                ownerHash(
                    try JSONSerialization.data(
                        withJSONObject: identity, options: [.sortedKeys, .withoutEscapingSlashes]))
                    == action.fingerprint
            else { throw invalid() }
        }
        for (key, object) in journal.objects {
            guard key == ownerID(object.id), (0...Self.maximumWrites + 1).contains(object.revision)
            else { throw invalid() }
            if object.status == .active {
                guard object.revision > 0, let id = object.activeStorageID,
                    let row = journal.storage[ownerID(id)], row.objectID == object.id,
                    row.phase == .active,
                    journal.actions[ownerID(row.actionID)]?.targetRevision == object.revision
                else { throw invalid() }
            } else {
                guard object.activeStorageID == nil,
                    object.status == .pending ? object.revision == 0 : object.revision > 0
                else { throw invalid() }
                if object.status == .pending {
                    guard pendingObjects.contains(object.id) else { throw invalid() }
                }
                if object.status == .removed {
                    guard
                        journal.actions.values.contains(where: {
                            $0.objectID == object.id && $0.kind == .remove
                                && $0.phase == .committed && $0.targetRevision == object.revision
                        })
                    else { throw invalid() }
                }
            }
        }
        for (key, row) in journal.storage {
            guard key == ownerID(row.id), let object = journal.objects[ownerID(row.objectID)],
                object.purpose == row.purpose,
                let action = journal.actions[ownerID(row.actionID)], action.kind == .put,
                action.storageID == row.id,
                row.payloadDigest.utf8.count == 64,
                (1...SealedAttachmentStore.maximumPayloadBytes).contains(row.payloadBytes),
                row.payloadDigest.utf8.allSatisfy({
                    (48...57).contains($0) || (97...102).contains($0)
                }),
                (row.phase == .active) == (object.activeStorageID == row.id)
            else { throw invalid() }
        }
    }
    private func inventory(_ journal: OwnerJournal) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: objectsDirectory.path)
        guard names.count <= Self.maximumWrites else {
            throw ownerError(
                "owner-untracked-storage", "The object directory exceeds its registered bound.")
        }
        for name in names {
            guard journal.storage[name] != nil else {
                throw ownerError(
                    "owner-untracked-storage", "An unregistered artifact was left untouched.")
            }
            var info = stat()
            guard lstat(objectsDirectory.appendingPathComponent(name).path, &info) == 0,
                info.st_uid == geteuid(), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                info.st_mode & 0o777 == 0o700
            else {
                throw ownerError(
                    "owner-file-scope", "A registered object directory could not be verified.")
            }
        }
    }
    private func load(files: PilotVaultFiles, key: SymmetricKey) throws -> OwnerJournal {
        guard try files.read(.recovery, maxBytes: Self.maximumWireBytes) == nil else {
            throw ownerError(
                "owner-journal-recovery-unsupported",
                "An unrecognized journal recovery slot was left untouched.")
        }
        guard let data = try files.read(.active, maxBytes: Self.maximumWireBytes) else {
            let empty = OwnerJournal(namespace: namespace)
            try inventory(empty)
            return empty
        }
        let journal: OwnerJournal
        do {
            guard let outer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                Set(outer.keys) == ["format", "version", "sealed"]
            else { throw ownerError("owner-journal-format", "Unsupported journal framing.") }
            let envelope = try JSONDecoder().decode(OwnerEnvelope.self, from: data)
            guard envelope.format == "pulse-owner-attachment-journal", envelope.version == 1,
                envelope.sealed.count <= Self.maximumJournalBytes + 28
            else { throw ownerError("owner-journal-format", "Unsupported journal framing.") }
            let body = try AES.GCM.open(
                AES.GCM.SealedBox(combined: envelope.sealed), using: key, authenticating: aad())
            guard body.count <= Self.maximumJournalBytes else {
                throw ownerError("owner-journal-bound", "The journal exceeds its supported bound.")
            }
            journal = try JSONDecoder().decode(OwnerJournal.self, from: body)
            let original = try JSONSerialization.data(
                withJSONObject: JSONSerialization.jsonObject(with: body),
                options: [.sortedKeys, .withoutEscapingSlashes])
            let encoded = try ownerEncoder().encode(journal)
            let canonical = try JSONSerialization.data(
                withJSONObject: JSONSerialization.jsonObject(with: encoded),
                options: [.sortedKeys, .withoutEscapingSlashes])
            guard original == canonical else {
                throw ownerError("owner-journal-format", "The journal has unsupported fields.")
            }
        } catch let error as WorkoutError { throw error } catch {
            throw ownerError(
                "owner-journal-authentication",
                "The journal could not be authenticated. Its files were left in place.")
        }
        try validate(journal)
        try inventory(journal)
        return journal
    }
    private func save(_ journal: OwnerJournal, files: PilotVaultFiles, key: SymmetricKey) throws {
        try validate(journal)
        let body = try ownerEncoder().encode(journal)
        guard body.count <= Self.maximumJournalBytes else {
            throw ownerError("owner-journal-bound", "The bounded encrypted journal is full.")
        }
        let sealed = try AES.GCM.seal(body, using: key, authenticating: aad())
        let wire = try ownerEncoder().encode(
            OwnerEnvelope(
                format: "pulse-owner-attachment-journal", version: 1, sealed: sealed.combined!))
        guard wire.count <= Self.maximumWireBytes else {
            throw ownerError(
                "owner-journal-bound", "The journal envelope exceeds its supported bound.")
        }
        try files.publish(wire, to: .active)
    }
}
