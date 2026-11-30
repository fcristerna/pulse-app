import CryptoKit
import Foundation

private func attachmentError(_ code: String, _ message: String) -> WorkoutError {
    WorkoutError(code, message)
}
private func attachmentEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}
private func attachmentDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
private struct AttachmentKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private func attachmentObject(_ decoder: Decoder, keys: Set<String>) throws
    -> KeyedDecodingContainer<AttachmentKey>
{
    let object = try decoder.container(keyedBy: AttachmentKey.self)
    guard Set(object.allKeys.map(\.stringValue)) == keys else {
        throw attachmentError(
            "attachment-format", "The sealed attachment has unsupported or missing fields.")
    }
    return object
}

public enum SealedAttachmentPurpose: String, Codable, Sendable {
    case progressPhotoThumbnail, mealPhotoThumbnail, opaqueAttachment
}
/// Namespacing and purpose are authenticated context, not plaintext envelope metadata.
public struct SealedAttachmentScope: Codable, Equatable, Sendable {
    public let namespace: String
    public let purpose: SealedAttachmentPurpose
    public let objectID: UUID

    public init(namespace: String, purpose: SealedAttachmentPurpose, objectID: UUID) throws {
        guard !namespace.isEmpty, namespace.utf8.count <= 128,
            namespace.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || [45, 46, 95].contains($0)
            })
        else {
            throw attachmentError("attachment-scope", "Use a bounded ASCII namespace token.")
        }
        self.namespace = namespace
        self.purpose = purpose
        self.objectID = objectID
    }
    public init(from decoder: Decoder) throws {
        let object = try attachmentObject(decoder, keys: ["namespace", "purpose", "objectID"])
        try self.init(
            namespace: object.decode(String.self, forKey: AttachmentKey("namespace")),
            purpose: object.decode(SealedAttachmentPurpose.self, forKey: AttachmentKey("purpose")),
            objectID: object.decode(UUID.self, forKey: AttachmentKey("objectID")))
    }
}

/// A caller assertion; this layer neither decodes images nor strips metadata.
public enum SealedAttachmentContentType: String, Codable, Sendable {
    case binary = "application/octet-stream"
    case jpeg = "image/jpeg"
    case png = "image/png"
}
public struct SealedAttachmentReceipt: Codable, Equatable, Sendable {
    public let objectID: UUID
    public let actionID: UUID
    public let payloadDigest: String
    public let payloadBytes: Int
    public let contentType: SealedAttachmentContentType
    public let replay: Bool
}
public struct SealedAttachmentValue: Sendable {
    public let payload: Data
    public let receipt: SealedAttachmentReceipt
}
public enum SealedAttachmentSlotStatus: String, Codable, Sendable {
    case missing, ready, unreadable
}
public struct SealedAttachmentSlotState: Codable, Equatable, Sendable {
    public let status: SealedAttachmentSlotStatus
    /// Current ciphertext identity for an explicit, race-checked erasure decision.
    public let ciphertextDigest: String?
    public let receipt: SealedAttachmentReceipt?
}
public struct SealedAttachmentState: Codable, Equatable, Sendable {
    public let active: SealedAttachmentSlotState
    public let recovery: SealedAttachmentSlotState
    public var hasPayloadSlots: Bool { active.status != .missing || recovery.status != .missing }
}

private struct AttachmentBody: Codable {
    let version: Int
    let actionID: UUID
    let contentType: SealedAttachmentContentType
    let payloadDigest: String
    let payload: Data

    init(actionID: UUID, contentType: SealedAttachmentContentType, payload: Data) {
        version = 1
        self.actionID = actionID
        self.contentType = contentType
        payloadDigest = attachmentDigest(payload)
        self.payload = payload
    }
    init(from decoder: Decoder) throws {
        let c = try attachmentObject(
            decoder, keys: ["version", "actionID", "contentType", "payloadDigest", "payload"])
        version = try c.decode(Int.self, forKey: AttachmentKey("version"))
        actionID = try c.decode(UUID.self, forKey: AttachmentKey("actionID"))
        contentType = try c.decode(
            SealedAttachmentContentType.self, forKey: AttachmentKey("contentType"))
        payloadDigest = try c.decode(String.self, forKey: AttachmentKey("payloadDigest"))
        payload = try c.decode(Data.self, forKey: AttachmentKey("payload"))
        guard version == 1, !payload.isEmpty,
            payload.count <= SealedAttachmentStore.maximumPayloadBytes,
            payloadDigest == attachmentDigest(payload)
        else {
            throw attachmentError(
                "attachment-format", "The authenticated payload metadata or size is invalid.")
        }
    }
}
private struct AttachmentEnvelope: Codable {
    let format: String
    let version: Int
    let algorithm: String
    let sealed: Data
    init(sealed: Data) {
        format = "pulse-sealed-attachment"
        version = 1
        algorithm = "AES-256-GCM"
        self.sealed = sealed
    }
    init(from decoder: Decoder) throws {
        let c = try attachmentObject(decoder, keys: ["format", "version", "algorithm", "sealed"])
        format = try c.decode(String.self, forKey: AttachmentKey("format"))
        version = try c.decode(Int.self, forKey: AttachmentKey("version"))
        algorithm = try c.decode(String.self, forKey: AttachmentKey("algorithm"))
        sealed = try c.decode(Data.self, forKey: AttachmentKey("sealed"))
        guard format == "pulse-sealed-attachment", version == 1, algorithm == "AES-256-GCM" else {
            throw attachmentError(
                "attachment-format", "The sealed attachment envelope is unsupported.")
        }
    }
}

/// One immutable small object in a dedicated private directory. Use one serial owner
/// per instance. Independent processes coordinate through the pinned file boundary.
/// No Keychain, export, image processing, SQLite or automatic backup is performed.
public final class SealedAttachmentStore {
    public static let maximumPayloadBytes = 256 * 1024
    public static let maximumEnvelopeBytes = 512 * 1024
    private static let maximumBodyBytes = 384 * 1024
    public let scope: SealedAttachmentScope
    private var key: SymmetricKey?
    private var files: PilotVaultFiles?

    public init(directory: URL, scope: SealedAttachmentScope, key: SymmetricKey) throws {
        guard key.bitCount == 256 else {
            throw attachmentError("attachment-key", "An injected 256-bit key is required.")
        }
        self.scope = scope
        self.key = key
        files = try PilotVaultFiles(directory: directory)
    }

    public func create(
        payload: Data, contentType: SealedAttachmentContentType,
        actionID: UUID
    ) throws -> SealedAttachmentReceipt {
        try create(
            payload: payload, contentType: contentType, actionID: actionID, beforeCommit: {},
            afterPublish: {})
    }
    /// Same-module generated checks stop publication or simulate a lost acknowledgement.
    func create(
        payload: Data, contentType: SealedAttachmentContentType, actionID: UUID,
        beforeCommit: () throws -> Void, afterPublish: () throws -> Void
    ) throws -> SealedAttachmentReceipt {
        let (files, key) = try opened()
        guard !payload.isEmpty, payload.count <= Self.maximumPayloadBytes else {
            throw attachmentError(
                "attachment-payload-size", "The payload must contain 1 through 262144 bytes.")
        }
        return try files.withLock {
            if let old = try load(.active, files: files, key: key) {
                guard old.actionID == actionID else {
                    throw attachmentError(
                        "attachment-exists",
                        "This object already exists. Create a new object ID for different content.")
                }
                guard old.contentType == contentType,
                    old.payloadDigest == attachmentDigest(payload), old.payload == payload
                else {
                    throw attachmentError(
                        "attachment-action-conflict",
                        "This action ID has different attachment content.")
                }
                return receipt(old, replay: true)
            }
            guard try files.read(.recovery, maxBytes: Self.maximumEnvelopeBytes) == nil else {
                throw attachmentError(
                    "attachment-recovery-present",
                    "Restore or explicitly remove the retained recovery copy before creating an object."
                )
            }
            let body = AttachmentBody(
                actionID: actionID, contentType: contentType, payload: payload)
            try files.publish(
                seal(body, slot: .active, key: key), to: .active, beforeCommit: beforeCommit)
            try afterPublish()
            return receipt(body, replay: false)
        }
    }

    public func readActive() throws -> SealedAttachmentValue? {
        let (files, key) = try opened()
        return try files.withLock {
            guard let body = try load(.active, files: files, key: key) else { return nil }
            return SealedAttachmentValue(
                payload: body.payload, receipt: receipt(body, replay: false))
        }
    }
    public func state() throws -> SealedAttachmentState {
        let (files, key) = try opened()
        return try files.withLock {
            func state(_ slot: PilotVaultFiles.Slot) throws -> SealedAttachmentSlotState {
                guard let bytes = try files.read(slot, maxBytes: Self.maximumEnvelopeBytes) else {
                    return SealedAttachmentSlotState(
                        status: .missing, ciphertextDigest: nil, receipt: nil)
                }
                let digest = attachmentDigest(bytes)
                do {
                    let body = try decode(bytes, slot: slot, key: key)
                    return SealedAttachmentSlotState(
                        status: .ready, ciphertextDigest: digest,
                        receipt: receipt(body, replay: false))
                } catch {
                    return SealedAttachmentSlotState(
                        status: .unreadable, ciphertextDigest: digest, receipt: nil)
                }
            }
            return try SealedAttachmentState(active: state(.active), recovery: state(.recovery))
        }
    }
    public func makeRecovery() throws {
        let (files, key) = try opened()
        try files.withLock {
            guard let body = try load(.active, files: files, key: key) else {
                throw attachmentError("attachment-empty", "There is no active attachment to copy.")
            }
            guard try files.read(.recovery, maxBytes: Self.maximumEnvelopeBytes) == nil else {
                throw attachmentError(
                    "attachment-recovery-exists",
                    "A recovery copy already exists. It was left unchanged.")
            }
            try files.publish(seal(body, slot: .recovery, key: key), to: .recovery)
        }
    }
    public func restoreRecovery() throws -> SealedAttachmentReceipt {
        let (files, key) = try opened()
        return try files.withLock {
            guard try files.read(.active, maxBytes: Self.maximumEnvelopeBytes) == nil else {
                throw attachmentError(
                    "attachment-active-exists",
                    "Restore requires an empty active slot. Existing bytes were left in place.")
            }
            guard let body = try load(.recovery, files: files, key: key) else {
                throw attachmentError("attachment-no-recovery", "There is no recovery copy.")
            }
            try files.publish(seal(body, slot: .active, key: key), to: .active)
            return receipt(body, replay: false)
        }
    }
    /// Erasure is explicit and binds the inspected ciphertext, including unreadable
    /// bounded data. It does not infer ownership from successful decryption.
    @discardableResult
    public func eraseActive(expectedCiphertextDigest: String) throws -> Bool {
        try erase(.active, expectedCiphertextDigest: expectedCiphertextDigest)
    }
    @discardableResult
    public func eraseRecovery(expectedCiphertextDigest: String) throws -> Bool {
        try erase(.recovery, expectedCiphertextDigest: expectedCiphertextDigest)
    }
    private func erase(_ slot: PilotVaultFiles.Slot, expectedCiphertextDigest: String) throws
        -> Bool
    {
        let (files, _) = try opened()
        guard expectedCiphertextDigest.utf8.count == 64,
            expectedCiphertextDigest.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            })
        else {
            throw attachmentError(
                "attachment-erasure-ticket", "Supply the inspected ciphertext digest for this slot."
            )
        }
        return try files.withLock {
            guard let bytes = try files.read(slot, maxBytes: Self.maximumEnvelopeBytes) else {
                return false
            }
            guard attachmentDigest(bytes) == expectedCiphertextDigest else {
                throw attachmentError(
                    "attachment-stale-erasure",
                    "The slot changed after inspection. Inspect it again before erasing.")
            }
            try files.remove(slot)
            return true
        }
    }
    public func close() {
        // Release owned references; this is not a memory-zeroization guarantee.
        files = nil
        key = nil
    }
    private func opened() throws -> (PilotVaultFiles, SymmetricKey) {
        guard let files, let key else {
            throw attachmentError("attachment-closed", "This attachment session is closed.")
        }
        return (files, key)
    }
    private func receipt(_ body: AttachmentBody, replay: Bool) -> SealedAttachmentReceipt {
        SealedAttachmentReceipt(
            objectID: scope.objectID, actionID: body.actionID, payloadDigest: body.payloadDigest,
            payloadBytes: body.payload.count, contentType: body.contentType, replay: replay)
    }
    private func authentication(_ slot: PilotVaultFiles.Slot) throws -> Data {
        struct Context: Encodable {
            let format = "pulse-sealed-attachment"
            let version = 1
            let algorithm = "AES-256-GCM"
            let scope: SealedAttachmentScope
            let role: String
        }
        return try attachmentEncoder().encode(
            Context(scope: scope, role: slot == .active ? "active" : "recovery"))
    }
    private func seal(_ body: AttachmentBody, slot: PilotVaultFiles.Slot, key: SymmetricKey) throws
        -> Data
    {
        let plaintext = try attachmentEncoder().encode(body)
        guard plaintext.count <= Self.maximumBodyBytes else {
            throw attachmentError(
                "attachment-payload-size", "The encoded attachment exceeds the supported bound.")
        }
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: authentication(slot))
        guard let combined = sealed.combined else {
            throw attachmentError("attachment-crypto", "The attachment could not be sealed.")
        }
        let envelope = try attachmentEncoder().encode(AttachmentEnvelope(sealed: combined))
        guard envelope.count <= Self.maximumEnvelopeBytes else {
            throw attachmentError(
                "attachment-payload-size", "The ciphertext envelope exceeds the supported bound.")
        }
        return envelope
    }
    private func decode(_ bytes: Data, slot: PilotVaultFiles.Slot, key: SymmetricKey) throws
        -> AttachmentBody
    {
        do {
            let envelope = try JSONDecoder().decode(AttachmentEnvelope.self, from: bytes)
            guard envelope.sealed.count <= Self.maximumBodyBytes + 28 else {
                throw attachmentError(
                    "attachment-payload-size", "The sealed payload exceeds the supported bound.")
            }
            let box = try AES.GCM.SealedBox(combined: envelope.sealed)
            let plaintext = try AES.GCM.open(box, using: key, authenticating: authentication(slot))
            guard plaintext.count <= Self.maximumBodyBytes else {
                throw attachmentError(
                    "attachment-payload-size", "The opened payload exceeds the supported bound.")
            }
            return try JSONDecoder().decode(AttachmentBody.self, from: plaintext)
        } catch let error as WorkoutError { throw error } catch {
            throw attachmentError(
                "attachment-authentication",
                "The attachment could not be authenticated for this key, scope and slot. Its bytes were left in place."
            )
        }
    }
    private func load(_ slot: PilotVaultFiles.Slot, files: PilotVaultFiles, key: SymmetricKey)
        throws -> AttachmentBody?
    {
        guard let bytes = try files.read(slot, maxBytes: Self.maximumEnvelopeBytes) else {
            return nil
        }
        return try decode(bytes, slot: slot, key: key)
    }
}
