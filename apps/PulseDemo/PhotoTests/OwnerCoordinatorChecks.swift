import CryptoKit
import Foundation

private struct CoordinatorFailure: Error { let message: String }
private let journalKey = SymmetricKey(data: Data(repeating: 0x61, count: 32))
private let objectKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
private let objectID = UUID(uuidString: "50000000-0000-4000-8000-000000000001")!
private let createID = UUID(uuidString: "60000000-0000-4000-8000-000000000001")!
private let removeID = UUID(uuidString: "60000000-0000-4000-8000-000000000002")!
private let marker = Data("OWNER_COORDINATOR_GENERATED_PAYLOAD_NO_PERSONAL_DATA".utf8)
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw CoordinatorFailure(message: message) }
}
private func reject(_ code: String, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError {
        try check(error.code == code, "Expected \(code), received \(error.code)"); return
    }
    throw CoordinatorFailure(message: "Expected rejection: " + code)
}
private func opened(_ root: URL) throws -> OwnerAttachmentCoordinator {
    try OwnerAttachmentCoordinator(
        directory: root.appendingPathComponent("owner"), namespace: "fixture.owner",
        journalKey: journalKey, objectKey: objectKey)
}
private func put(
    _ store: OwnerAttachmentCoordinator, action: UUID = createID, object: UUID = objectID,
    expected: Int? = nil, payload: Data = marker
) throws -> OwnerAttachmentReceipt {
    try store.put(
        actionID: action, objectID: object, expectedRevision: expected, purpose: .opaqueAttachment,
        contentType: .binary, payload: payload)
}
private func erased(_ root: URL, ids: [UUID]) -> Bool {
    ids.allSatisfy { id in
        let folder = root.appendingPathComponent("owner/objects/" + id.uuidString.lowercased())
        return !FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("active.pulsevault").path)
            && !FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("recovery.pulsevault").path)
    }
}
private func emit(_ value: [String: Any]) throws {
    try FileHandle.standardOutput.write(
        contentsOf: JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            + Data([10]))
}
private func cipherOnly(_ root: URL) throws {
    let walker = FileManager.default.enumerator(
        at: root.appendingPathComponent("owner"), includingPropertiesForKeys: [.isRegularFileKey])!
    while let url = walker.nextObject() as? URL {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        if values.isRegularFile == true {
            let data = try Data(contentsOf: url)
            try check(data.range(of: marker) == nil, "Payload escaped to a persistent sidecar")
            if url.lastPathComponent == ".vault.lock" {
                try check(data.isEmpty, "Lock contains metadata"); continue
            }
            let framing = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            try check(
                Set(framing.keys).isSubset(of: ["format", "version", "algorithm", "sealed"]),
                "Unsealed registry metadata appeared")
        }
    }
}

@main struct OwnerCoordinatorChecks {
    static func main() throws {
        let args = CommandLine.arguments
        let mode = args[1], root = URL(fileURLWithPath: args[2], isDirectory: true)
        if mode == "crash-worker" {
            let boundary = args[3]
            let store = try opened(root)
            func stop(_ point: OwnerAttachmentCheckpoint) throws {
                let matches =
                    boundary == "after-blob-before-link" && point == .afterBlobStored
                    || boundary == "after-unlink-before-cleanup"
                        && point == .afterLogicalRemoveJournal
                    || boundary == "after-erase-before-cleanup-journal" && point == .afterBlobErased
                if matches {
                    try Data(boundary.utf8).write(to: root.appendingPathComponent("checkpoint"))
                    while true { Thread.sleep(forTimeInterval: 0.02) }
                }
            }
            if boundary == "after-blob-before-link" {
                _ = try store.put(
                    actionID: createID, objectID: objectID, expectedRevision: nil,
                    purpose: .opaqueAttachment, contentType: .binary, payload: marker,
                    checkpoint: stop)
            } else {
                _ = try put(store)
                _ = try store.remove(
                    actionID: removeID, objectID: objectID, expectedRevision: 1,
                    erasure: .allRegisteredCopies, checkpoint: stop)
            }
            throw CoordinatorFailure(message: "Worker acknowledged before its controlled stop")
        }
        if mode == "verify-crash" {
            let boundary = args[3], store = try opened(root)
            let before = try store.snapshot()
            try check(
                store.read(objectID: objectID) == nil,
                "Unlinked or terminal content was exposed before reconciliation")
            let report = try store.reconcile()
            let after = try store.snapshot()
            if boundary == "after-blob-before-link" {
                try check(
                    before.objects[0].status == .pending && report.committedWrites == 1
                        && after.objects[0].status == .active && put(store).replay
                        && store.read(objectID: objectID)?.payload == marker,
                    "Stored/unlinked payload did not reconcile exactly once")
            } else {
                try check(
                    before.objects[0].status == .removed && after.objects[0].status == .removed
                        && after.pendingCleanup == 0
                        && erased(root, ids: after.registeredStorageIDs),
                    "Terminal unlink or unacknowledged physical erase was lost")
                try check(
                    put(store).replay && store.read(objectID: objectID) == nil,
                    "Old create acknowledgement resurrected a removed object")
                try reject("owner-object-removed") { _ = try put(store, action: UUID()) }
            }
            try cipherOnly(root)
            try emit([
                "status": "PASS", "boundary": boundary, "committed_writes": report.committedWrites,
                "cleaned_storage": report.cleanedStorage,
                "terminal": after.objects[0].status == .removed,
            ])
            return
        }
        if mode == "seed" {
            _ = try put(opened(root))
            try emit(["status": "PASS"])
            return
        }
        if mode == "remove" {
            _ = try opened(root).remove(
                actionID: removeID, objectID: objectID, expectedRevision: 1,
                erasure: .allRegisteredCopies)
            try emit(["status": "PASS"])
            return
        }
        if mode == "stale-worker" || mode == "race-worker" {
            let store = try opened(root), label = args[3]
            let oldRevision = try store.snapshot().objects[0].revision
            try Data().write(to: root.appendingPathComponent("ready-" + label))
            while !FileManager.default.fileExists(atPath: root.appendingPathComponent("go").path) {
                Thread.sleep(forTimeInterval: 0.002)
            }
            do {
                let receipt = try put(
                    store, action: UUID(), expected: oldRevision, payload: marker + Data(label.utf8)
                )
                try emit(["outcome": "accepted", "revision": receipt.revision, "label": label])
            } catch let error as WorkoutError {
                try emit(["outcome": "rejected", "code": error.code, "label": label])
            }
            return
        }
        if mode == "verify-terminal" {
            let store = try opened(root), state = try store.snapshot()
            try check(
                state.objects[0].status == .removed && store.read(objectID: objectID) == nil
                    && erased(root, ids: state.registeredStorageIDs),
                "A stale process resurrected removed content")
            try emit(["status": "PASS", "revision": state.objects[0].revision])
            return
        }
        if mode == "verify-race" {
            let store = try opened(root), state = try store.snapshot()
            try check(
                state.objects[0].revision == 2 && state.registeredStorageIDs.count == 2
                    && state.pendingWrites == 0 && state.pendingCleanup == 0
                    && store.read(objectID: objectID)?.revision == 2,
                "Revision race lost or duplicated an update")
            try cipherOnly(root)
            try emit(["status": "PASS", "revision": 2])
            return
        }
        guard mode == "checks" else { throw CoordinatorFailure(message: "Unknown mode") }
        var groups: [String] = []
        let store = try opened(root)
        let first = try put(store)
        let retry = try put(store)
        try check(
            first.revision == 1 && !first.replay && retry.replay, "Create receipt did not reconcile"
        )
        let correction = try put(store, action: UUID(), expected: 1, payload: marker + Data([2]))
        try check(
            correction.revision == 2
                && store.read(objectID: objectID)?.payload == marker + Data([2]),
            "Replacement lost exact payload or revision")
        try reject("owner-stale-revision") { _ = try put(store, action: UUID(), expected: 1) }
        try reject("owner-action-conflict") { _ = try put(store, payload: marker + Data([3])) }
        let current = try store.snapshot()
        try check(
            current.registeredStorageIDs.count == 2 && current.pendingCleanup == 0,
            "Replacement did not retire old storage")
        _ = try store.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 2,
            erasure: .allRegisteredCopies)
        try check(
            store.snapshot().objects[0].revision == 3
                && erased(root, ids: current.registeredStorageIDs),
            "Registered files remained after successful cleanup")
        try check(
            put(store).replay && store.read(objectID: objectID) == nil,
            "Old action replay reactivated an object")
        try reject("owner-object-removed") { _ = try put(store, action: UUID()) }
        let replayRemove = try store.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 2,
            erasure: .allRegisteredCopies)
        try check(replayRemove.replay, "Terminal removal receipt did not replay")
        groups.append("stable-identity-revisions-receipts-and-terminal-no-reuse")

        let backupRoot = root.appendingPathComponent("backup-case")
        let backupOwner = try opened(backupRoot)
        _ = try put(backupOwner)
        let oldStorage = try backupOwner.snapshot().objects[0].activeStorageID!
        let raw = try SealedAttachmentStore(
            directory: backupRoot.appendingPathComponent(
                "owner/objects/" + oldStorage.uuidString.lowercased()),
            scope: SealedAttachmentScope(
                namespace: "fixture.owner", purpose: .opaqueAttachment, objectID: oldStorage),
            key: objectKey)
        try raw.makeRecovery()
        _ = try put(backupOwner, action: UUID(), expected: 1, payload: marker + Data([4]))
        try check(
            backupOwner.snapshot().retainedRecoveryCopies == 1
                && raw.state().active.status == .missing
                && raw.state().recovery.status == .ready,
            "Replacement silently destroyed independent recovery")
        _ = try backupOwner.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 2,
            erasure: .allRegisteredCopies)
        try check(
            backupOwner.snapshot().retainedRecoveryCopies == 0
                && erased(backupRoot, ids: backupOwner.snapshot().registeredStorageIDs),
            "Explicit all-registered-copy erasure missed a retained backup")
        groups.append("replacement-preserves-recovery-until-explicit-all-copy-removal")

        let pendingRoot = root.appendingPathComponent("pending-case")
        let pendingOwner = try opened(pendingRoot)
        do {
            _ = try pendingOwner.put(
                actionID: createID, objectID: objectID, expectedRevision: nil,
                purpose: .opaqueAttachment, contentType: .binary, payload: marker,
                checkpoint: { point in
                    if point == .afterPreparedJournal {
                        throw CoordinatorFailure(message: "prepared interruption")
                    }
                })
        } catch is CoordinatorFailure {}
        try check(
            pendingOwner.snapshot().pendingWrites == 1
                && pendingOwner.reconcile().awaitingPayload == 1,
            "A prepared action invented missing payload bytes")
        _ = try pendingOwner.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 0,
            erasure: .allRegisteredCopies)
        try reject("owner-object-removed") { _ = try put(pendingOwner) }
        try check(
            pendingOwner.snapshot().objects[0].status == .removed
                && pendingOwner.snapshot().pendingWrites == 0,
            "Deleting an uncommitted pending object did not abort its creator")
        groups.append("missing-prepared-payload-stays-pending-and-can-be-terminally-aborted")

        let damagedRoot = root.appendingPathComponent("damaged-case")
        let damaged = try opened(damagedRoot)
        do {
            _ = try damaged.put(
                actionID: createID, objectID: objectID, expectedRevision: nil,
                purpose: .opaqueAttachment, contentType: .binary, payload: marker,
                checkpoint: { point in
                    if point == .afterBlobStored {
                        throw CoordinatorFailure(message: "stored interruption")
                    }
                })
        } catch is CoordinatorFailure {}
        let damagedID = try damaged.snapshot().registeredStorageIDs[0]
        let blobFile = damagedRoot.appendingPathComponent(
            "owner/objects/" + damagedID.uuidString.lowercased() + "/active.pulsevault")
        let bytes = try Data(contentsOf: blobFile)
        try Data("invalid ciphertext fixture".utf8).write(to: blobFile)
        do {
            _ = try damaged.reconcile(); throw CoordinatorFailure(message: "Corruption reconciled")
        } catch is WorkoutError {}
        try check(damaged.snapshot().objects[0].status == .pending, "Unverified storage was linked")
        try bytes.write(to: blobFile)
        try check(
            damaged.reconcile().committedWrites == 1
                && damaged.read(objectID: objectID)?.payload == marker,
            "Restoring the exact generated ciphertext did not recover its prepared action")
        groups.append("unverified-storage-never-links-and-exact-repair-reconciles")

        let unreadableRoot = root.appendingPathComponent("unreadable-pending-delete")
        let unreadable = try opened(unreadableRoot)
        do {
            _ = try unreadable.put(
                actionID: createID, objectID: objectID, expectedRevision: nil,
                purpose: .opaqueAttachment, contentType: .binary, payload: marker,
                checkpoint: { point in
                    if point == .afterBlobStored {
                        throw CoordinatorFailure(message: "stored interruption")
                    }
                })
        } catch is CoordinatorFailure {}
        let unreadableID = try unreadable.snapshot().registeredStorageIDs[0]
        let unreadableFile = unreadableRoot.appendingPathComponent(
            "owner/objects/" + unreadableID.uuidString.lowercased() + "/active.pulsevault")
        try Data("invalid generated ciphertext".utf8).write(to: unreadableFile)
        _ = try unreadable.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 0,
            erasure: .allRegisteredCopies)
        try check(
            unreadable.snapshot().objects[0].status == .removed
                && unreadable.snapshot().pendingCleanup == 0
                && !FileManager.default.fileExists(atPath: unreadableFile.path),
            "An unreadable prepared payload blocked terminal removal or was activated first")
        try reject("owner-object-removed") { _ = try put(unreadable) }
        groups.append("terminal-removal-cancels-unreadable-prepared-write-without-activation")

        let foreignKey = SymmetricKey(data: Data(repeating: 0x62, count: 32))
        let wrong = try OwnerAttachmentCoordinator(
            directory: damagedRoot.appendingPathComponent("owner"), namespace: "fixture.owner",
            journalKey: foreignKey, objectKey: objectKey)
        try reject("owner-journal-authentication") { _ = try wrong.snapshot() }
        let other = try OwnerAttachmentCoordinator(
            directory: damagedRoot.appendingPathComponent("owner"), namespace: "other.owner",
            journalKey: journalKey, objectKey: objectKey)
        try reject("owner-journal-authentication") { _ = try other.snapshot() }
        let unknown = damagedRoot.appendingPathComponent("owner/objects/unregistered")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: false)
        try reject("owner-untracked-storage") { _ = try damaged.reconcile() }
        try check(
            FileManager.default.fileExists(atPath: unknown.path), "Unregistered storage was removed"
        )
        try FileManager.default.removeItem(at: unknown)
        try check(
            damaged.read(objectID: objectID)?.payload == marker,
            "Foreign inventory refusal changed registered content")
        groups.append("wrong-journal-key-namespace-and-unregistered-inventory-fail-closed")

        let blockedRoot = root.appendingPathComponent("blocked-cleanup")
        let blocked = try opened(blockedRoot)
        _ = try put(blocked)
        let blockedID = try blocked.snapshot().objects[0].activeStorageID!
        let blockedFile = blockedRoot.appendingPathComponent(
            "owner/objects/" + blockedID.uuidString.lowercased() + "/active.pulsevault")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: blockedFile.path)
        let removed = try blocked.remove(
            actionID: removeID, objectID: objectID, expectedRevision: 1,
            erasure: .allRegisteredCopies)
        try check(
            removed.kind == .remove && blocked.snapshot().objects[0].status == .removed
                && blocked.snapshot().pendingCleanup == 1 && blocked.read(objectID: objectID) == nil
                && FileManager.default.fileExists(atPath: blockedFile.path),
            "Logical removal hid a blocked physical cleanup or exposed terminal data")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: blockedFile.path)
        try check(
            blocked.reconcile().cleanedStorage == 1 && blocked.snapshot().pendingCleanup == 0
                && !FileManager.default.fileExists(atPath: blockedFile.path),
            "Scoped cleanup did not recover after fixture repair")
        groups.append("terminal-logical-delete-separate-from-blocked-physical-cleanup")

        let journalFile = damagedRoot.appendingPathComponent("owner/active.pulsevault")
        let journalBytes = try Data(contentsOf: journalFile)
        try FileManager.default.removeItem(at: journalFile)
        try reject("owner-untracked-storage") {
            _ = try reopenedMissingJournal(damagedRoot).snapshot()
        }
        try check(
            !FileManager.default.fileExists(atPath: journalFile.path),
            "A missing registry was silently reinitialized around existing blobs")
        try journalBytes.write(to: journalFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: journalFile.path)
        try check(
            damaged.read(objectID: objectID)?.payload == marker,
            "Exact journal recovery lost its registered payload")
        groups.append("missing-journal-cannot-reset-existing-storage-or-terminal-identity-universe")

        let capacityRoot = root.appendingPathComponent("capacity-case")
        let capacity = try opened(capacityRoot)
        _ = try put(capacity)
        for revision in 1..<OwnerAttachmentCoordinator.maximumWrites {
            _ = try put(
                capacity, action: UUID(), expected: revision,
                payload: marker + Data(String(revision).utf8))
        }
        try reject("owner-write-bound") {
            _ = try put(
                capacity, action: UUID(), expected: OwnerAttachmentCoordinator.maximumWrites)
        }
        _ = try capacity.remove(
            actionID: removeID, objectID: objectID,
            expectedRevision: OwnerAttachmentCoordinator.maximumWrites,
            erasure: .allRegisteredCopies)
        try check(
            capacity.snapshot().objects[0].status == .removed
                && capacity.snapshot().pendingCleanup == 0,
            "Write exhaustion prevented a reserved terminal removal")
        groups.append("bounded-write-capacity-reserves-terminal-removal-and-keeps-receipts")

        let beforeClose = try damaged.snapshot()
        damaged.close()
        try reject("owner-closed") { _ = try damaged.snapshot() }
        let reopened = try opened(damagedRoot)
        try check(
            reopened.snapshot() == beforeClose
                && reopened.read(objectID: objectID)?.payload == marker,
            "Reopen lost encrypted registry or active generation")
        try cipherOnly(root)
        try cipherOnly(backupRoot)
        try cipherOnly(capacityRoot)
        groups.append("encrypted-registry-no-cleartext-sidecars-and-reopen")
        try emit([
            "status": "PASS", "synthetic_only": true, "groups": groups,
            "maximum_objects": OwnerAttachmentCoordinator.maximumObjects,
            "maximum_writes": OwnerAttachmentCoordinator.maximumWrites,
            "keychain_operations": 0, "physical_protection_tested": false,
        ])
    }
}

private func reopenedMissingJournal(_ root: URL) throws -> OwnerAttachmentCoordinator {
    try opened(root)
}
