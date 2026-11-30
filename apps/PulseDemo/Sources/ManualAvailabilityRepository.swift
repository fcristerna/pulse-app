import Foundation

protocol ManualAvailabilityBridgePort: Sendable {
    func load(_ week: RollingTrainingWeek) async throws -> ManualAvailabilityWeek
    func apply(_ command: ManualAvailabilityCommand, recordedAt: String) async throws
        -> ManualAvailabilityReceipt
}

/// Explicit actions are the only route to the original registry writer. No seeding or calendar methods.
actor ManualAvailabilityRepository: ManualAvailabilityBridgePort {
    let file: URL
    let profileID: String
    init(file: URL, profileID: String) { self.file = file; self.profileID = profileID }

    func load(_ week: RollingTrainingWeek) throws -> ManualAvailabilityWeek {
        try ManualAvailabilityRead.load(file: file, profileID: profileID, week: week)
    }
    func apply(_ command: ManualAvailabilityCommand, recordedAt: String) throws
        -> ManualAvailabilityReceipt
    {
        _ = try EvidenceInstant(recordedAt)
        try availabilityID(profileID)
        try ManualAvailabilityLocation.validate(file)
        do { try ExistingSQLitePrimary.validate(file) } catch let error as WorkoutError
            where error.code == "existing-sqlite-absent"
        {
            // Validation already checked that this is a bound standardized local URL.
            // Directory creation is authorized only by this explicit action.
            let parent = file.deletingLastPathComponent()
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: parent.path, isDirectory: &directory) {
                guard directory.boolValue else {
                    throw WorkoutError(
                        "availability-location", "The dedicated registry parent is not a directory."
                    )
                }
            } else {
                try FileManager.default.createDirectory(
                    at: parent, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            }
        }
        let writer = try ManualAvailabilityStore(file: file, profileID: profileID)
        return try writer.apply(command, recordedAt: recordedAt)
    }
}
