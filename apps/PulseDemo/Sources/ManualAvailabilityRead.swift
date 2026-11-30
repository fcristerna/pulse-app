import Foundation
import Darwin

/// The trusted caller must bind the exact supported path; never silently follow another URL.
enum ManualAvailabilityLocation {
    static func validate(_ file: URL) throws {
        guard file.isFileURL, file.query == nil, file.fragment == nil, !file.path.utf8.contains(0),
            file.path == file.standardizedFileURL.path
        else {
            throw WorkoutError(
                "availability-location",
                "Bind a canonical dedicated local file URL without symbolic path components. Nothing was created or moved."
            )
        }
        // Foundation preserves /var aliases on macOS; inspect the physical POSIX path.
        // The trusted caller's URL is rejected rather than silently rewritten.
        var current = file.path, missing: [String] = []
        while true {
            var info = stat()
            if lstat(current, &info) == 0 {
                guard
                    Data(URL(fileURLWithPath: current).standardizedFileURL.path.utf8)
                        == Data(current.utf8)
                else {
                    throw WorkoutError(
                        "availability-location",
                        "This path alias is unsupported by the existing-file reader. Bind a dedicated supported owner-state URL before confirming."
                    )
                }
                guard let pointer = realpath(current, nil) else {
                    throw WorkoutError(
                        "availability-location",
                        "The dedicated registry path could not be verified.")
                }
                var canonical = String(cString: pointer); free(pointer)
                for component in missing.reversed() {
                    canonical += (canonical.hasSuffix("/") ? "" : "/") + component
                }
                guard Data(canonical.utf8) == Data(file.path.utf8) else {
                    throw WorkoutError(
                        "availability-location",
                        "Bind the physical dedicated file URL without symbolic path aliases. Nothing was created or moved."
                    )
                }
                return
            }
            guard errno == ENOENT, current != "/" else {
                throw WorkoutError(
                    "availability-location",
                    "The dedicated registry path is unavailable or has an unexpected parent type.")
            }
            let parent = URL(fileURLWithPath: current)
            missing.append(parent.lastPathComponent);
            current = parent.deletingLastPathComponent().path
        }
    }
}

/// Typed schema-1 read projection using the shared existing-file-only SQLite seam.
/// It never initializes a registry, creates directories or opens a writable connection.
enum ManualAvailabilityRead {
    static func unknown(_ week: RollingTrainingWeek) -> ManualAvailabilityWeek {
        ManualAvailabilityWeek(
            week: week,
            days: week.days.map {
                ManualAvailabilityDayState(day: $0, timeZone: week.timeZone, latestRevision: nil)
            },
            confirmations: [], asOf: nil, asOfSequence: 0)
    }
    static func load(file: URL, profileID: String, week: RollingTrainingWeek) throws
        -> ManualAvailabilityWeek
    {
        try availabilityID(profileID)
        try ManualAvailabilityLocation.validate(file)
        let database: SQLiteDatabase
        do { database = try SQLiteDatabase(existingReadOnlyFile: file) } catch let error
            as WorkoutError where error.code == "existing-sqlite-absent"
        { return unknown(week) }
        let decoder = JSONDecoder(), encoder = JSONEncoder();
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try database.transaction(deferred: true) {
            guard
                try database.rows("PRAGMA application_id", map: { $0.integer(0) }).first
                    == ManualAvailabilityStore.applicationID,
                try database.rows("PRAGMA user_version", map: { $0.integer(0) }).first
                    == ManualAvailabilityStore.schemaVersion
            else {
                throw WorkoutError(
                    "unsupported-availability-schema",
                    "This existing file is not a supported availability registry.")
            }
            guard
                try database.rows(
                    "SELECT profile_id FROM availability_profile WHERE singleton=1",
                    map: { availabilitySame(try $0.text(0), profileID) }
                ).first == true
            else {
                throw WorkoutError(
                    "availability-profile-conflict", "This registry belongs to another profile.")
            }
            guard try database.rows("PRAGMA integrity_check", map: { try $0.text(0) }) == ["ok"],
                try database.rows("PRAGMA foreign_key_check", map: { _ in true }).isEmpty
            else {
                throw WorkoutError(
                    "invalid-availability-state",
                    "Availability storage integrity could not be verified.")
            }
            let counts = try database.rows(
                """
                SELECT (SELECT COUNT(*) FROM availability_revisions),(SELECT COUNT(*) FROM availability_receipts),
                    (SELECT COUNT(*) FROM availability_days),(SELECT COUNT(DISTINCT day) FROM availability_revisions),
                    (SELECT COUNT(*) FROM availability_revisions r LEFT JOIN availability_receipts c ON c.sequence=r.sequence WHERE c.sequence IS NULL)
                """
            ) { ($0.integer(0), $0.integer(1), $0.integer(2), $0.integer(3), $0.integer(4)) }.first!
            guard counts.0 == counts.1, counts.2 == counts.3, counts.4 == 0 else {
                throw WorkoutError(
                    "invalid-availability-state", "The registry contains incomplete source history."
                )
            }
            let last = try database.rows(
                "SELECT sequence,recorded_at,recorded_at_key FROM availability_revisions ORDER BY sequence DESC LIMIT 1"
            ) { row in
                let clock = try EvidenceInstant(row.text(1))
                guard clock.sortKey == (try row.text(2)) else {
                    throw WorkoutError(
                        "invalid-availability-state", "Availability capture time is inconsistent.")
                }
                return (row.integer(0), clock)
            }.first
            let days = try week.days.map { day -> ManualAvailabilityDayState in
                let records = try database.rows(
                    """
                    SELECT r.payload,r.revision,r.sequence,r.action_id,r.kind,r.recorded_at,r.recorded_at_key,r.day,d.time_zone,c.command_hash,c.command
                    FROM availability_revisions r JOIN availability_days d ON d.day=r.day
                    JOIN availability_receipts c ON c.sequence=r.sequence
                    WHERE r.day=? ORDER BY r.sequence DESC LIMIT 1
                    """, [.text(day)]
                ) { row -> ManualAvailabilityRevision in
                    let payload = try row.blob(0),
                        report = try decoder.decode(ManualAvailabilityDay.self, from: payload)
                    let clock = try EvidenceInstant(row.text(5)),
                        command = try decoder.decode(
                            ManualAvailabilityCommand.self, from: row.blob(10))
                    guard report.day == day, report.day == (try row.text(7)),
                        report.timeZone == (try row.text(8)), report.timeZone == week.timeZone,
                        row.integer(1) > 0, row.integer(2) > 0, clock.sortKey == (try row.text(6)),
                        let kind = ManualAvailabilityAction(rawValue: try row.text(4)),
                        command.kind == kind,
                        availabilitySame(command.actionID, try row.text(3)), command.day == day,
                        command.fingerprint == (try row.blob(9)),
                        command.expectedRevision == (row.integer(1) == 1 ? nil : row.integer(1) - 1)
                    else {
                        throw WorkoutError(
                            "invalid-availability-state",
                            "The source date, timezone or receipt is inconsistent. Nothing was rewritten."
                        )
                    }
                    if let request = command.report {
                        guard try encoder.encode(request) == payload else {
                            throw WorkoutError(
                                "invalid-availability-state",
                                "The current source report differs from its request.")
                        }
                    } else {
                        guard kind == .remove, row.integer(1) > 1,
                            try database.rows(
                                "SELECT payload FROM availability_revisions WHERE day=? AND revision=?",
                                [.text(day), .integer(row.integer(1) - 1)], map: { try $0.blob(0) }
                            ).first == payload
                        else {
                            throw WorkoutError(
                                "invalid-availability-state",
                                "The removed source report has no matching predecessor.")
                        }
                    }
                    return ManualAvailabilityRevision(
                        report: report, revision: row.integer(1), sequence: row.integer(2),
                        actionID: try row.text(3), kind: kind, recordedAt: clock)
                }
                return ManualAvailabilityDayState(
                    day: day, timeZone: week.timeZone, latestRevision: records.first)
            }
            var confirmed: [ConfirmedTrainingWindow] = []
            for state in days {
                guard let report = state.report, let revision = state.latestRevision else {
                    continue
                }
                for window in report.windows {
                    let identity = availabilityDigest(
                        availabilityBytes([
                            "profileID": profileID, "day": report.day, "timeZone": report.timeZone,
                            "windowID": window.id,
                        ]))
                    let id =
                        "manual-availability."
                        + identity.map { String(format: "%02x", $0) }.joined()
                    confirmed.append(
                        try ConfirmedTrainingWindow(
                            id: id, revision: revision.revision, start: window.start,
                            end: window.end, timeZone: report.timeZone, kinds: window.kinds))
                }
            }
            guard confirmed.count <= 18 else {
                throw WorkoutError(
                    "invalid-availability-state",
                    "The existing weekly source exceeds its supported window bound.")
            }
            confirmed.sort { a, b in
                a.start == b.start
                    ? a.id.utf8.lexicographicallyPrecedes(b.id.utf8) : a.start < b.start
            }
            return ManualAvailabilityWeek(
                week: week, days: days, confirmations: confirmed, asOf: last?.1,
                asOfSequence: last?.0 ?? 0)
        }
    }
}
