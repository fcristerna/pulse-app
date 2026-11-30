import Foundation

private struct AvailabilityArchiveRecord: Codable {
    let command: Data
    let payload: Data
    let sequence: Int
    let revision: Int
    let recordedAt: String
    init(command: Data, payload: Data, sequence: Int, revision: Int, recordedAt: String) {
        self.command = command; self.payload = payload; self.sequence = sequence;
        self.revision = revision; self.recordedAt = recordedAt
    }
    init(from decoder: Decoder) throws {
        let c = try availabilityObject(
            decoder, required: ["command", "payload", "sequence", "revision", "recordedAt"])
        command = try c.decode(Data.self, forKey: AvailabilityKey("command"));
        payload = try c.decode(Data.self, forKey: AvailabilityKey("payload"))
        sequence = try c.decode(Int.self, forKey: AvailabilityKey("sequence"));
        revision = try c.decode(Int.self, forKey: AvailabilityKey("revision"))
        recordedAt = try c.decode(String.self, forKey: AvailabilityKey("recordedAt"))
        guard command.count <= 32 * 1024, payload.count <= 32 * 1024, sequence > 0, revision > 0
        else {
            throw availabilityError(
                "invalid-availability-archive", "Invalid availability archive record bounds.")
        }
    }
}
private struct AvailabilityArchiveBody: Codable {
    let records: [AvailabilityArchiveRecord]
    init(records: [AvailabilityArchiveRecord]) { self.records = records }
    init(from decoder: Decoder) throws {
        let c = try availabilityObject(decoder, required: ["records"])
        var array = try c.nestedUnkeyedContainer(forKey: AvailabilityKey("records"))
        var records: [AvailabilityArchiveRecord] = []
        while !array.isAtEnd {
            guard records.count < 10_000 else {
                throw availabilityError(
                    "availability-archive-too-large",
                    "The availability archive has too many operations.")
            }
            records.append(try array.decode(AvailabilityArchiveRecord.self))
        }
        self.records = records
    }
}
private struct AvailabilityArchiveEnvelope: Codable {
    let format: String
    let archiveVersion: Int
    let storeVersion: Int
    let profileID: String
    let payload: Data
    let sha256: Data
    init(profileID: String, payload: Data) {
        format = "pulse-synthetic-manual-availability"; archiveVersion = 1; storeVersion = 1
        self.profileID = profileID; self.payload = payload; sha256 = availabilityDigest(payload)
    }
    init(from decoder: Decoder) throws {
        let c = try availabilityObject(
            decoder,
            required: [
                "format", "archiveVersion", "storeVersion", "profileID", "payload", "sha256",
            ])
        format = try c.decode(String.self, forKey: AvailabilityKey("format"));
        archiveVersion = try c.decode(Int.self, forKey: AvailabilityKey("archiveVersion"))
        storeVersion = try c.decode(Int.self, forKey: AvailabilityKey("storeVersion"));
        profileID = try c.decode(String.self, forKey: AvailabilityKey("profileID"))
        payload = try c.decode(Data.self, forKey: AvailabilityKey("payload"));
        sha256 = try c.decode(Data.self, forKey: AvailabilityKey("sha256"))
    }
}

extension ManualAvailabilityStore {
    /// A bounded, checksummed synthetic archive with a separate lifecycle from workout/plan archives.
    public func exportArchive() throws -> Data {
        try authorizeAvailabilityMaintenance()
        return try database.transaction(deferred: true) {
            try validateInside()
            let count = try database.rows("SELECT COUNT(*) FROM availability_revisions") {
                $0.integer(0)
            }.first!
            guard count <= 10_000 else {
                throw availabilityError(
                    "availability-archive-too-large",
                    "The availability archive has too many operations.")
            }
            let size = try database.rows(
                "SELECT COALESCE(SUM(length(c.command)+length(r.payload)),0) FROM availability_receipts c JOIN availability_revisions r ON r.sequence=c.sequence"
            ) { $0.integer(0) }.first!
            guard size <= 2 * 1024 * 1024 else {
                throw availabilityError(
                    "availability-archive-too-large",
                    "The availability archive exceeds its local payload bound.")
            }
            let records = try database.rows(
                """
                SELECT c.command,r.payload,r.sequence,r.revision,r.recorded_at,c.action_id
                FROM availability_receipts c JOIN availability_revisions r ON r.sequence=c.sequence ORDER BY r.sequence
                """
            ) { row in
                try requireSyntheticAction(row.text(5))
                return AvailabilityArchiveRecord(
                    command: try row.blob(0), payload: try row.blob(1), sequence: row.integer(2),
                    revision: row.integer(3), recordedAt: try row.text(4))
            }
            let payload = try encoder.encode(AvailabilityArchiveBody(records: records))
            guard payload.count <= 3 * 1024 * 1024 else {
                throw availabilityError(
                    "availability-archive-too-large",
                    "The availability archive payload is too large.")
            }
            let bytes = try encoder.encode(
                AvailabilityArchiveEnvelope(profileID: profileID, payload: payload))
            guard bytes.count <= 4 * 1024 * 1024 else {
                throw availabilityError(
                    "availability-archive-too-large", "The availability archive file is too large.")
            }
            return bytes
        }
    }
    /// Atomic restore only into a clean dedicated registry with the same explicit profile.
    public func restoreArchive(_ bytes: Data) throws {
        try authorizeAvailabilityMaintenance()
        guard bytes.count <= 4 * 1024 * 1024 else {
            throw availabilityError(
                "availability-archive-too-large", "The availability archive file is too large.")
        }
        let envelope = try decoder.decode(AvailabilityArchiveEnvelope.self, from: bytes)
        guard envelope.format == "pulse-synthetic-manual-availability",
            envelope.archiveVersion == 1, envelope.storeVersion == 1
        else {
            throw availabilityError(
                "unsupported-availability-archive",
                "This availability archive version is unsupported.")
        }
        guard availabilitySame(envelope.profileID, profileID) else {
            throw availabilityError(
                "availability-profile-conflict",
                "The archive belongs to another availability profile.")
        }
        guard envelope.payload.count <= 3 * 1024 * 1024,
            envelope.sha256 == availabilityDigest(envelope.payload)
        else {
            throw availabilityError(
                "invalid-availability-archive",
                "The availability archive checksum or payload bound is invalid.")
        }
        let body = try decoder.decode(AvailabilityArchiveBody.self, from: envelope.payload)
        try database.transaction {
            guard
                try database.rows(
                    "SELECT (SELECT COUNT(*) FROM availability_days)+(SELECT COUNT(*) FROM availability_revisions)+(SELECT COUNT(*) FROM availability_receipts)",
                    map: { $0.integer(0) }
                ).first == 0
            else {
                throw availabilityError(
                    "availability-restore-not-empty",
                    "Restore requires a clean dedicated availability registry. Existing decisions were not replaced."
                )
            }
            for (offset, record) in body.records.enumerated() {
                guard record.sequence == offset + 1 else {
                    throw availabilityError(
                        "invalid-availability-archive",
                        "The archive operation order is incomplete or duplicated.")
                }
                let command = try decoder.decode(
                    ManualAvailabilityCommand.self, from: record.command)
                try requireSyntheticAction(command.actionID)
                let receipt = try applyInside(
                    command, recordedAt: EvidenceInstant(record.recordedAt),
                    originalCommand: record.command)
                guard !receipt.replay, receipt.sequence == record.sequence,
                    receipt.revision == record.revision,
                    try database.rows(
                        "SELECT payload FROM availability_revisions WHERE sequence=?",
                        [.integer(record.sequence)], map: { try $0.blob(0) }
                    ).first == record.payload
                else {
                    throw availabilityError(
                        "invalid-availability-archive",
                        "The restored raw report or operation receipt differs from the archive.")
                }
            }
            try validateInside()
        }
    }
    private func authorizeAvailabilityMaintenance() throws {
        guard syntheticMaintenance,
            profileID.hasPrefix("pulse-demo.") || profileID.hasPrefix("pulse-synthetic-test.")
        else {
            throw availabilityError(
                "availability-maintenance-not-authorized",
                "Synthetic availability maintenance was not enabled for this explicitly named sample profile."
            )
        }
    }
    private func requireSyntheticAction(_ action: String) throws {
        let prefix = profileID.hasPrefix("pulse-demo.") ? "pulse-demo." : "pulse-synthetic-test."
        guard action.hasPrefix(prefix) else {
            throw availabilityError(
                "availability-synthetic-scope",
                "The availability action is outside the declared synthetic namespace.")
        }
    }
}
