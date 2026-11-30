import CryptoKit
import Darwin
import Foundation

private struct PrivacyCheckFailure: Error { let message: String }
private let fixtureKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
private let wrongKey = SymmetricKey(data: Data(repeating: 0x43, count: 32))
private let action = UUID(uuidString: "40000000-0000-4000-8000-000000000001")!
private let object = UUID(uuidString: "30000000-0000-4000-8000-000000000001")!
private let marker = Data("PULSE_SYNTHETIC_ATTACHMENT_MARKER_2035_NO_OWNER_DATA".utf8)
private func scope(_ purpose: SealedAttachmentPurpose = .opaqueAttachment) throws
    -> SealedAttachmentScope
{
    try SealedAttachmentScope(namespace: "fixture.profile", purpose: purpose, objectID: object)
}
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw PrivacyCheckFailure(message: message) }
}
private func reject(_ code: String? = nil, _ body: () throws -> Void) throws {
    do { try body() } catch let error as WorkoutError {
        try check(
            code == nil || code == error.code,
            "Expected \(code ?? "rejection"), received \(error.code)")
        return
    }
    throw PrivacyCheckFailure(message: "Invalid operation succeeded")
}
private func emit(_ value: [String: Any]) throws {
    try FileHandle.standardOutput.write(
        contentsOf: JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            + Data([10]))
}
private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
private func write(_ bytes: Data, _ url: URL) throws {
    try bytes.write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}
private func ciphertextOnly(_ directory: URL) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    try check(
        Set(names).isSubset(of: [
            ".vault.lock", ".vault.pending", "active.pulsevault", "recovery.pulsevault",
        ]),
        "Unexpected persistent sidecar")
    for name in names {
        let file = directory.appendingPathComponent(name)
        let bytes = try Data(contentsOf: file)
        let info = try FileManager.default.attributesOfItem(atPath: file.path)
        try check(
            (info[.posixPermissions] as? NSNumber)?.intValue == 0o600, "A file is not owner-only")
        if name == ".vault.lock" { try check(bytes.isEmpty, "Lock file contains data"); continue }
        try check(bytes.range(of: marker) == nil, "Plaintext marker persisted")
        let envelope = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        try check(
            Set(envelope.keys) == ["format", "version", "algorithm", "sealed"],
            "Private metadata escaped the ciphertext")
    }
}
// Independent format fixture, using declared AAD fields rather than the implementation encoder.
private func authenticatedFixture(body: [String: Any]) throws -> Data {
    let context: [String: Any] = [
        "format": "pulse-sealed-attachment", "version": 1, "algorithm": "AES-256-GCM",
        "role": "active",
        "scope": [
            "namespace": "fixture.profile", "purpose": "opaqueAttachment",
            "objectID": object.uuidString,
        ],
    ]
    let aad = try JSONSerialization.data(
        withJSONObject: context, options: [.sortedKeys, .withoutEscapingSlashes])
    let plaintext = try JSONSerialization.data(
        withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    let box = try AES.GCM.seal(plaintext, using: fixtureKey, authenticating: aad)
    return try JSONSerialization.data(
        withJSONObject: [
            "format": "pulse-sealed-attachment", "version": 1,
            "algorithm": "AES-256-GCM", "sealed": box.combined!.base64EncodedString(),
        ], options: [.sortedKeys])
}

@main struct SealedAttachmentChecks {
    static func main() throws {
        let args = CommandLine.arguments
        let mode = args[1], root = URL(fileURLWithPath: args[2], isDirectory: true)
        let directory = root.appendingPathComponent("attachment", isDirectory: true)
        if mode == "crash-worker" {
            let boundary = args[3]
            let store = try SealedAttachmentStore(
                directory: directory, scope: scope(), key: fixtureKey)
            func stop() throws {
                try Data(boundary.utf8).write(to: root.appendingPathComponent("checkpoint"))
                while true { Thread.sleep(forTimeInterval: 0.02) }
            }
            _ = try store.create(
                payload: marker, contentType: .binary, actionID: action,
                beforeCommit: { if boundary == "before-publish" { try stop() } },
                afterPublish: { if boundary == "after-publish-before-ack" { try stop() } })
            throw PrivacyCheckFailure(message: "Crash worker unexpectedly acknowledged")
        }
        if mode == "verify-crash" {
            let committed = args[3] == "after-publish-before-ack"
            let store = try SealedAttachmentStore(
                directory: directory, scope: scope(), key: fixtureKey)
            let before = try store.state()
            try check(
                before.active.status == (committed ? .ready : .missing),
                "Interrupted publication exposed wrong state")
            let receipt = try store.create(payload: marker, contentType: .binary, actionID: action)
            try check(
                receipt.replay == committed && store.readActive()?.payload == marker,
                "Lost acknowledgement did not reconcile")
            try ciphertextOnly(directory)
            try emit(["status": "PASS", "replay": receipt.replay, "active": "ready"])
            return
        }
        if mode == "race-worker" {
            let label = args[3]
            let id = UUID(
                uuidString: label == "left"
                    ? "40000000-0000-4000-8000-000000000002"
                    : "40000000-0000-4000-8000-000000000005")!
            let payload = marker + Data(label.utf8)
            let store = try SealedAttachmentStore(
                directory: directory, scope: scope(), key: fixtureKey)
            try Data().write(to: root.appendingPathComponent("ready-" + label))
            while !FileManager.default.fileExists(atPath: root.appendingPathComponent("go").path) {
                Thread.sleep(forTimeInterval: 0.002)
            }
            do {
                let receipt = try store.create(payload: payload, contentType: .binary, actionID: id)
                try emit([
                    "outcome": "accepted", "label": label, "action_id": receipt.actionID.uuidString,
                ])
            } catch let error as WorkoutError {
                try emit(["outcome": "rejected", "code": error.code, "label": label])
            }
            return
        }
        if mode == "verify-race" {
            let store = try SealedAttachmentStore(
                directory: directory, scope: scope(), key: fixtureKey)
            let value = try store.readActive()!
            let left = value.receipt.actionID.uuidString == "40000000-0000-4000-8000-000000000002"
            let expected = marker + Data((left ? "left" : "right").utf8)
            try check(value.payload == expected, "Race lost or mixed content")
            try ciphertextOnly(directory)
            try emit(["status": "PASS", "one_immutable_object": true])
            return
        }
        guard mode == "checks" else { throw PrivacyCheckFailure(message: "Unknown mode") }
        var groups: [String] = []
        let store = try SealedAttachmentStore(directory: directory, scope: scope(), key: fixtureKey)
        try check(
            store.state().active.status == .missing && store.readActive() == nil,
            "Empty state was not explicit")
        let receipt = try store.create(payload: marker, contentType: .binary, actionID: action)
        let active = directory.appendingPathComponent("active.pulsevault")
        let recovery = directory.appendingPathComponent("recovery.pulsevault")
        let original = try Data(contentsOf: active)
        let replay = try store.create(payload: marker, contentType: .binary, actionID: action)
        try check(
            !receipt.replay && replay.replay && replay.actionID == receipt.actionID
                && original == Data(contentsOf: active) && store.readActive()?.payload == marker,
            "Exact retry changed ciphertext or logical receipt")
        try reject("attachment-action-conflict") {
            _ = try store.create(
                payload: marker + Data([1]), contentType: .binary, actionID: action)
        }
        try reject("attachment-exists") {
            _ = try store.create(payload: marker, contentType: .binary, actionID: UUID())
        }
        try check(original == Data(contentsOf: active), "Conflicting create changed active bytes")
        groups.append("immutable-create-logical-receipt-and-ciphertext-replay")

        try store.makeRecovery()
        let backup = try Data(contentsOf: recovery)
        try check(
            backup != original && store.state().recovery.status == .ready,
            "Recovery was not independently resealed")
        try reject("attachment-recovery-exists") { try store.makeRecovery() }
        try reject("attachment-active-exists") { _ = try store.restoreRecovery() }
        try check(
            original == Data(contentsOf: active) && backup == Data(contentsOf: recovery),
            "Blocked recovery operation mutated a slot")
        groups.append("opt-in-independent-recovery-and-no-overwrite")

        let otherScopes = [
            try SealedAttachmentScope(
                namespace: "other.profile", purpose: .opaqueAttachment, objectID: object),
            try SealedAttachmentScope(
                namespace: "fixture.profile", purpose: .mealPhotoThumbnail, objectID: object),
            try SealedAttachmentScope(
                namespace: "fixture.profile", purpose: .opaqueAttachment, objectID: UUID()),
        ]
        for other in otherScopes {
            let foreign = try SealedAttachmentStore(
                directory: directory, scope: other, key: fixtureKey)
            try reject("attachment-authentication") { _ = try foreign.readActive() }
            try check(
                foreign.state().active.status == .unreadable,
                "Foreign scope exposed attachment metadata")
        }
        let wrong = try SealedAttachmentStore(directory: directory, scope: scope(), key: wrongKey)
        try reject("attachment-authentication") {
            _ = try wrong.create(payload: marker, contentType: .binary, actionID: action)
        }
        try reject("attachment-authentication") { try wrong.makeRecovery() }
        try check(
            wrong.state().active.receipt == nil && original == Data(contentsOf: active)
                && backup == Data(contentsOf: recovery),
            "Wrong-key operation exposed a receipt or changed approved bytes")
        groups.append("key-object-purpose-and-namespace-authentication")

        try write(backup, active)
        try reject("attachment-authentication") { _ = try store.readActive() }
        let reflected = try store.state()
        try check(
            reflected.active.status == .unreadable && reflected.recovery.status == .ready,
            "Slot reflection authenticated or blocked independent backup inspection")
        try reject("attachment-stale-erasure") {
            _ = try store.eraseActive(expectedCiphertextDigest: hash(original))
        }
        try check(
            store.eraseActive(expectedCiphertextDigest: reflected.active.ciphertextDigest!),
            "Explicit unreadable-slot erasure failed")
        try check(
            store.state().active.status == .missing && store.state().recovery.status == .ready,
            "Active erasure removed recovery")
        try reject("attachment-recovery-present") {
            _ = try wrong.create(payload: marker, contentType: .binary, actionID: UUID())
        }
        try reject("attachment-authentication") { _ = try wrong.restoreRecovery() }
        let restored = try store.restoreRecovery()
        try check(
            restored.actionID == receipt.actionID && store.readActive()?.payload == marker
                && backup == Data(contentsOf: recovery),
            "Restore altered original receipt/content or consumed recovery")
        groups.append("slot-role-binding-stale-erasure-and-independent-restore")

        var body: [String: Any] = [
            "version": 1, "actionID": action.uuidString, "contentType": "application/octet-stream",
            "payloadDigest": hash(marker), "payload": marker.base64EncodedString(),
        ]
        body["payloadDigest"] = String(repeating: "0", count: 64)
        try write(authenticatedFixture(body: body), active)
        try reject("attachment-format") { _ = try store.readActive() }
        try check(
            store.state().active.status == .unreadable,
            "Authenticated inconsistent body was accepted")
        try write(original, active)
        var envelope = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        envelope["algorithm"] = "unsupported"
        let malformed = try JSONSerialization.data(withJSONObject: envelope)
        try write(malformed, active)
        try reject("attachment-format") { _ = try store.readActive() }
        try check(malformed == Data(contentsOf: active), "Malformed envelope changed on read")
        try write(original, active)
        groups.append("strict-envelope-and-independent-authenticated-body-validation")

        let faultDirectory = root.appendingPathComponent("fault")
        let fault = try SealedAttachmentStore(
            directory: faultDirectory, scope: scope(), key: fixtureKey)
        do {
            _ = try fault.create(
                payload: marker, contentType: .binary, actionID: action,
                beforeCommit: { throw PrivacyCheckFailure(message: "before publication") },
                afterPublish: {})
            throw PrivacyCheckFailure(message: "Fault did not fire")
        } catch is PrivacyCheckFailure {}
        try check(
            fault.state().active.status == .missing
                && !FileManager.default.fileExists(
                    atPath: faultDirectory.appendingPathComponent(".vault.pending").path),
            "Failed publication left an approved slot or temporary payload")
        do {
            _ = try fault.create(
                payload: marker, contentType: .binary, actionID: action,
                beforeCommit: {},
                afterPublish: { throw PrivacyCheckFailure(message: "lost acknowledgement") })
        } catch is PrivacyCheckFailure {}
        try check(
            fault.create(payload: marker, contentType: .binary, actionID: action).replay,
            "An unacknowledged committed write did not replay")
        groups.append("prepublish-rollback-and-lost-acknowledgement-replay")

        let maximum = try SealedAttachmentStore(
            directory: root.appendingPathComponent("maximum"), scope: scope(), key: fixtureKey)
        let full = Data(repeating: 0x57, count: SealedAttachmentStore.maximumPayloadBytes)
        _ = try maximum.create(payload: full, contentType: .binary, actionID: action)
        try check(
            maximum.readActive()?.payload == full, "Maximum supported payload did not roundtrip")
        let limitStore = try SealedAttachmentStore(
            directory: root.appendingPathComponent("limit"), scope: scope(), key: fixtureKey)
        try reject("attachment-payload-size") {
            _ = try limitStore.create(payload: Data(), contentType: .binary, actionID: action)
        }
        try reject("attachment-payload-size") {
            _ = try limitStore.create(
                payload: full + Data([1]), contentType: .binary, actionID: action)
        }
        try check(
            limitStore.state().active.status == .missing,
            "An unsupported payload created active data")
        groups.append("bounded-256kib-roundtrip-and-fail-before-publication")

        try ciphertextOnly(directory)
        try ciphertextOnly(faultDirectory)
        let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
        try check(
            (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700, "Root is not owner-only")
        groups.append("owner-only-root-and-ciphertext-only-persistent-files")

        let insecure = root.appendingPathComponent("insecure")
        try FileManager.default.createDirectory(at: insecure, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: insecure.path)
        try reject("pilot-file-scope") {
            _ = try SealedAttachmentStore(directory: insecure, scope: scope(), key: fixtureKey)
        }
        let target = root.appendingPathComponent("alias-target")
        try FileManager.default.createDirectory(
            at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        try reject("pilot-file-scope") {
            _ = try SealedAttachmentStore(
                directory: alias.appendingPathComponent("child"), scope: scope(), key: fixtureKey)
        }
        try check(
            try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty,
            "Ancestor link redirected writes")
        groups.append("insecure-root-and-ancestor-symlink-refused")

        let external = root.appendingPathComponent("external")
        try write(Data("outside sentinel".utf8), external)
        for kind in ["symlink", "hardlink", "fifo"] {
            let folder = root.appendingPathComponent("unsafe-" + kind)
            let unsafe = try SealedAttachmentStore(
                directory: folder, scope: scope(), key: fixtureKey)
            let path = folder.appendingPathComponent("active.pulsevault")
            if kind == "symlink" {
                try FileManager.default.createSymbolicLink(at: path, withDestinationURL: external)
            } else if kind == "hardlink" {
                try FileManager.default.linkItem(at: external, to: path)
            } else {
                try check(mkfifo(path.path, 0o600) == 0, "Could not construct FIFO fixture")
            }
            try reject("pilot-file-scope") { _ = try unsafe.readActive() }
            try reject("pilot-file-scope") {
                _ = try unsafe.eraseActive(
                    expectedCiphertextDigest: String(repeating: "0", count: 64))
            }
            try check(
                try Data(contentsOf: external) == Data("outside sentinel".utf8),
                "Unsafe slot changed external content")
        }
        groups.append("payload-symlink-hardlink-fifo-refused-without-external-mutation")

        let oversized = try SealedAttachmentStore(
            directory: root.appendingPathComponent("oversized"), scope: scope(), key: fixtureKey)
        let oversizedFile = root.appendingPathComponent("oversized/active.pulsevault")
        try write(
            Data(repeating: 0x44, count: SealedAttachmentStore.maximumEnvelopeBytes + 1),
            oversizedFile)
        try reject("pilot-file-too-large") { _ = try oversized.state() }
        try check(
            try Data(contentsOf: oversizedFile).count == SealedAttachmentStore.maximumEnvelopeBytes
                + 1,
            "Oversized untrusted slot was truncated or treated as empty")
        groups.append("oversized-untrusted-slot-fails-closed")

        let activeTicket = try store.state().active.ciphertextDigest!
        try check(
            store.eraseActive(expectedCiphertextDigest: activeTicket), "Active erasure failed")
        try check(
            !store.eraseActive(expectedCiphertextDigest: activeTicket),
            "Repeated active erasure was not harmless")
        let backupTicket = try store.state().recovery.ciphertextDigest!
        try check(
            store.eraseRecovery(expectedCiphertextDigest: backupTicket)
                && !store.state().hasPayloadSlots,
            "Independent erasure left a payload slot")
        store.close()
        store.close()
        try reject("attachment-closed") { _ = try store.state() }
        try reject("attachment-closed") {
            _ = try store.create(payload: marker, contentType: .binary, actionID: action)
        }
        try reject("attachment-closed") {
            _ = try store.eraseRecovery(expectedCiphertextDigest: backupTicket)
        }
        groups.append("explicit-independent-erasure-retry-and-closed-lifecycle")

        try reject("attachment-key") {
            _ = try SealedAttachmentStore(
                directory: root.appendingPathComponent("bad-key"), scope: scope(),
                key: SymmetricKey(size: .bits128))
        }
        try reject("attachment-scope") {
            _ = try SealedAttachmentScope(
                namespace: "../profile", purpose: .opaqueAttachment, objectID: object)
        }
        try check(
            !FileManager.default.fileExists(atPath: root.appendingPathComponent("bad-key").path),
            "Invalid key created storage")
        groups.append("invalid-key-and-namespace-rejected-before-storage")
        try emit([
            "status": "PASS", "synthetic_only": true, "groups": groups,
            "maximum_payload_bytes": SealedAttachmentStore.maximumPayloadBytes,
            "keychain_operations": 0, "physical_protection_tested": false,
        ])
    }
}
