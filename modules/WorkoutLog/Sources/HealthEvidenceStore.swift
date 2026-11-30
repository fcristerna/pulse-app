import CryptoKit
import Foundation

extension WorkoutStore {
    static let evidenceSchemaV3 = """
        CREATE TABLE evidence_feeds (
            id TEXT PRIMARY KEY NOT NULL,
            payload BLOB NOT NULL,
            checkpoint TEXT,
            last_sequence INTEGER NOT NULL DEFAULT 0 CHECK(last_sequence >= 0),
            last_applied_at REAL
        );
        CREATE TABLE evidence_pages (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            feed_id TEXT NOT NULL REFERENCES evidence_feeds(id),
            page_id TEXT NOT NULL,
            page_hash BLOB NOT NULL CHECK(length(page_hash) = 32),
            previous_checkpoint TEXT,
            next_checkpoint TEXT,
            accepted_at REAL NOT NULL,
            payload BLOB NOT NULL,
            receipt BLOB NOT NULL,
            UNIQUE(feed_id,page_id),
            UNIQUE(feed_id,next_checkpoint)
        );
        CREATE TABLE evidence_objects (
            object_key TEXT PRIMARY KEY NOT NULL,
            namespace TEXT NOT NULL,
            family TEXT NOT NULL,
            object_id TEXT NOT NULL,
            occurred_at TEXT NOT NULL,
            normalized BLOB NOT NULL,
            raw BLOB NOT NULL,
            semantic_hash BLOB NOT NULL CHECK(length(semantic_hash) = 32),
            first_sequence INTEGER NOT NULL REFERENCES evidence_pages(sequence),
            daily_key TEXT,
            daily_revision INTEGER,
            UNIQUE(namespace,family,object_id),
            UNIQUE(daily_key,daily_revision),
            CHECK((daily_key IS NULL AND daily_revision IS NULL) OR
                  (daily_key IS NOT NULL AND daily_revision > 0))
        );
        CREATE INDEX evidence_occurrence ON evidence_objects(family,occurred_at);
        CREATE INDEX evidence_window ON evidence_objects(occurred_at,object_key);
        CREATE TABLE evidence_tombstones (
            object_key TEXT PRIMARY KEY NOT NULL,
            key_payload BLOB NOT NULL,
            first_sequence INTEGER NOT NULL REFERENCES evidence_pages(sequence),
            replaced_by TEXT
        );
        CREATE TABLE workout_evidence_links (
            session_id TEXT PRIMARY KEY NOT NULL REFERENCES sessions(id),
            object_key TEXT NOT NULL UNIQUE REFERENCES evidence_objects(object_key),
            timing BLOB NOT NULL
        );
        """
}

private func evidenceHash(_ hex: String) -> Data {
    // Domain fingerprints are canonical SHA-256 hex strings.
    Data(
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        })
}

private func evidenceNumber(_ row: SQLiteStatement, _ column: Int32) throws -> Double {
    switch try row.value(column) {
    case .real(let value): return value
    case .integer(let value): return Double(value)
    default:
        throw WorkoutError("invalid-state", "An evidence timestamp has an invalid storage type.")
    }
}

private func evidenceOptionalText(_ row: SQLiteStatement, _ column: Int32) throws -> String? {
    switch try row.value(column) {
    case .null: return nil
    case .text(let value): return value
    default: throw WorkoutError("invalid-state", "An evidence cursor has an invalid storage type.")
    }
}

extension WorkoutStore {
    public func evidenceCheckpoint(feedID: String) throws -> String? {
        try database.rows("SELECT checkpoint FROM evidence_feeds WHERE id = ?", [.text(feedID)]) {
            try evidenceOptionalText($0, 0)
        }.first ?? nil
    }

    public func applyEvidencePage(_ page: EvidencePage, acceptedAt: Date) throws
        -> EvidencePageReceipt
    {
        try applyEvidencePage(
            page, acceptedAt: acceptedAt, afterOperation: { _ in }, beforeCommit: {})
    }

    // Same-module native tests use these boundaries for real process interruption.
    func applyEvidencePage(
        _ page: EvidencePage, acceptedAt: Date,
        afterOperation: (Int) throws -> Void,
        beforeCommit: () throws -> Void
    ) throws -> EvidencePageReceipt {
        let acceptedInstant = try EvidenceInstant(date: acceptedAt)
        let bytes = try encoder.encode(page)
        guard bytes.count <= 1024 * 1024, page.operations.count <= 512 else {
            throw WorkoutError("page-too-large", "The synthetic evidence page exceeds its bounds.")
        }
        let fingerprint = evidenceHash(page.canonicalFingerprint)
        return try database.transaction {
            if let replay = try database.rows(
                "SELECT page_hash,receipt FROM evidence_pages WHERE feed_id = ? AND page_id = ?",
                [.text(page.feed.id), .text(page.pageID)],
                map: { row -> EvidencePageReceipt in
                    guard try row.blob(0) == fingerprint else {
                        throw WorkoutError(
                            "page-conflict", "This accepted page ID belongs to different content.")
                    }
                    let prior = try decoder.decode(EvidencePageReceipt.self, from: row.blob(1))
                    return EvidencePageReceipt(
                        feedID: prior.feedID, pageID: prior.pageID,
                        checkpoint: prior.checkpoint, acceptedAt: prior.acceptedAt,
                        acceptedSequence: prior.acceptedSequence, added: prior.added,
                        existing: prior.existing, replaced: prior.replaced, removed: prior.removed,
                        replay: true)
                }
            ).first {
                return replay
            }

            if let old = try database.rows(
                "SELECT payload FROM evidence_feeds WHERE id = ?", [.text(page.feed.id)],
                map: {
                    try decoder.decode(EvidenceFeed.self, from: $0.blob(0))
                }
            ).first {
                guard compatibleFeed(old, page.feed) else {
                    throw WorkoutError(
                        "feed-conflict",
                        "This feed ID has another namespace or query configuration.")
                }
            } else {
                try database.run(
                    "INSERT INTO evidence_feeds(id,payload) VALUES (?,?)",
                    [.text(page.feed.id), .blob(try encoder.encode(page.feed))])
            }
            guard try evidenceCheckpoint(feedID: page.feed.id) == page.expectedCheckpoint else {
                throw WorkoutError(
                    "stale-checkpoint",
                    "The evidence feed has advanced. Read its current checkpoint before retrying.")
            }
            if let next = page.nextCheckpoint {
                guard next != page.expectedCheckpoint,
                    try database.rows(
                        "SELECT 1 FROM evidence_pages WHERE feed_id = ? AND next_checkpoint = ?",
                        [.text(page.feed.id), .text(next)], map: { $0.integer(0) }
                    ).isEmpty
                else {
                    throw WorkoutError(
                        "reused-checkpoint", "An evidence cursor cannot be reused for a new page.")
                }
            } else if !page.operations.isEmpty {
                throw WorkoutError(
                    "invalid-page", "A page with operations requires a new checkpoint.")
            }
            try database.run(
                """
                INSERT INTO evidence_pages(feed_id,page_id,page_hash,previous_checkpoint,next_checkpoint,accepted_at,payload,receipt)
                VALUES (?,?,?,?,?,?,?,?)
                """,
                [
                    .text(page.feed.id), .text(page.pageID), .blob(fingerprint),
                    page.expectedCheckpoint.map(SQLiteValue.text) ?? .null,
                    page.nextCheckpoint.map(SQLiteValue.text) ?? .null,
                    .real(acceptedAt.timeIntervalSince1970), .blob(bytes), .blob(Data()),
                ])
            let sequence = try database.rows("SELECT last_insert_rowid()") { $0.integer(0) }.first!
            var added = 0, existing = 0, removed = 0, replaced = 0
            for (index, operation) in page.operations.enumerated() {
                switch operation {
                case .upsert(let observation):
                    let outcome = try storeEvidence(
                        observation, sequence: sequence, acceptedAt: acceptedAt)
                    added += outcome.added; existing += outcome.existing; removed += outcome.removed
                case .remove(let key):
                    removed += try retireEvidence(key, sequence: sequence, replacement: nil) ? 1 : 0
                case .replace(let old, let new):
                    guard old.storageKey != new.key.storageKey else {
                        throw WorkoutError(
                            "invalid-replacement", "A replacement must use a new source identity.")
                    }
                    try validateReplacement(old: old, new: new)
                    removed +=
                        try retireEvidence(old, sequence: sequence, replacement: new.key) ? 1 : 0
                    let outcome = try storeEvidence(new, sequence: sequence, acceptedAt: acceptedAt)
                    added += outcome.added; existing += outcome.existing; removed += outcome.removed
                    replaced += 1
                }
                try afterOperation(index)
            }
            let checkpoint = page.nextCheckpoint ?? page.expectedCheckpoint
            let receipt = EvidencePageReceipt(
                feedID: page.feed.id, pageID: page.pageID,
                checkpoint: checkpoint, acceptedAt: acceptedInstant, acceptedSequence: sequence,
                added: added, existing: existing, replaced: replaced, removed: removed,
                replay: false)
            try database.run(
                "UPDATE evidence_pages SET receipt = ? WHERE sequence = ?",
                [.blob(try encoder.encode(receipt)), .integer(sequence)])
            try database.run(
                "UPDATE evidence_feeds SET checkpoint = ?,last_sequence = ?,last_applied_at = ? WHERE id = ?",
                [
                    checkpoint.map(SQLiteValue.text) ?? .null, .integer(sequence),
                    .real(acceptedAt.timeIntervalSince1970), .text(page.feed.id),
                ])
            try beforeCommit()
            return receipt
        }
    }

    private func compatibleFeed(_ a: EvidenceFeed, _ b: EvidenceFeed) -> Bool {
        a.id == b.id && a.namespace == b.namespace && a.family == b.family
            && a.configurationVersion == b.configurationVersion
            && a.window.timeZone == b.window.timeZone
            && a.window.start.canonical == b.window.start.canonical
            && a.window.end.canonical == b.window.end.canonical
    }

    private func storeEvidence(
        _ observation: EvidenceObservation, sequence: Int,
        acceptedAt: Date
    ) throws -> (added: Int, existing: Int, removed: Int) {
        let key = observation.key.storageKey
        let hash = evidenceHash(observation.canonicalFingerprint)
        if let prior = try database.rows(
            "SELECT semantic_hash,raw FROM evidence_objects WHERE object_key = ?",
            [.text(key)], map: { (try $0.blob(0), try $0.blob(1)) }
        ).first {
            guard prior.0 == hash else {
                throw WorkoutError(
                    "evidence-conflict", "An immutable evidence identity has different facts.")
            }
            return (0, 1, 0)
        }
        if let snapshotKey = observation.snapshotKey, let revision = observation.snapshotRevision {
            guard
                try database.rows(
                    "SELECT 1 FROM evidence_objects WHERE daily_key = ? AND daily_revision = ?",
                    [.text(snapshotKey), .integer(revision)], map: { $0.integer(0) }
                ).isEmpty
            else {
                throw WorkoutError(
                    "snapshot-conflict",
                    "This daily snapshot revision already belongs to another identity.")
            }
        }
        let raw = try encoder.encode(observation)
        try database.run(
            """
            INSERT INTO evidence_objects(object_key,namespace,family,object_id,occurred_at,normalized,raw,semantic_hash,first_sequence,daily_key,daily_revision)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                .text(key), .text(observation.key.namespace),
                .text(observation.key.family.rawValue),
                .text(observation.key.sourceID), .text(observation.occurredAt.sortKey),
                .blob(observation.canonicalData), .blob(raw), .blob(hash), .integer(sequence),
                observation.snapshotKey.map(SQLiteValue.text) ?? .null,
                observation.snapshotRevision.map(SQLiteValue.integer) ?? .null,
            ])
        var removed = 0
        if let dailyKey = observation.snapshotKey, let revision = observation.snapshotRevision {
            let others = try database.rows(
                "SELECT raw,daily_revision FROM evidence_objects WHERE daily_key = ? AND object_key != ?",
                [.text(dailyKey), .text(key)]
            ) {
                (try decoder.decode(EvidenceObservation.self, from: $0.blob(0)), $0.integer(1))
            }
            for (other, oldRevision) in others where oldRevision < revision {
                if try !evidenceIsRetired(other.key.storageKey) {
                    removed +=
                        try retireEvidence(
                            other.key, sequence: sequence, replacement: observation.key) ? 1 : 0
                }
            }
            if let newer = others.filter({ $0.1 > revision }).max(by: { $0.1 < $1.1 }) {
                removed +=
                    try retireEvidence(
                        observation.key, sequence: sequence, replacement: newer.0.key) ? 1 : 0
            }
        }
        if case .workout(let workout) = observation.payload {
            try linkEvidenceWorkout(observation, workout: workout, acceptedAt: acceptedAt)
        }
        return (1, 0, removed)
    }

    private func evidenceIsRetired(_ key: String) throws -> Bool {
        try !database.rows(
            "SELECT 1 FROM evidence_tombstones WHERE object_key = ?", [.text(key)],
            map: { $0.integer(0) }
        ).isEmpty
    }

    private func validateReplacement(old: EvidenceObjectKey, new: EvidenceObservation) throws {
        guard old.namespace == new.key.namespace, old.family == new.key.family,
            old.storageKey != new.key.storageKey
        else {
            throw WorkoutError(
                "invalid-replacement",
                "A replacement requires distinct identities in the same source family.")
        }
        // A retired successor cannot be made current by pointing another object at it.
        guard try !evidenceIsRetired(new.key.storageKey) else {
            throw WorkoutError(
                "invalid-replacement",
                "A retired identity cannot be used as a replacement successor.")
        }
        if old.family == .dailySteps {
            guard
                let prior = try database.rows(
                    "SELECT raw FROM evidence_objects WHERE object_key = ?",
                    [.text(old.storageKey)],
                    map: {
                        try decoder.decode(EvidenceObservation.self, from: $0.blob(0))
                    }
                ).first, prior.snapshotKey == new.snapshotKey,
                let before = prior.snapshotRevision, let after = new.snapshotRevision,
                after > before
            else {
                throw WorkoutError(
                    "invalid-replacement",
                    "A daily replacement must advance a known snapshot in the same day and aggregation policy."
                )
            }
        }
    }

    @discardableResult
    private func retireEvidence(
        _ key: EvidenceObjectKey, sequence: Int,
        replacement: EvidenceObjectKey?
    ) throws -> Bool {
        if let prior = try database.rows(
            "SELECT replaced_by FROM evidence_tombstones WHERE object_key = ?",
            [.text(key.storageKey)], map: { try evidenceOptionalText($0, 0) }
        ).first {
            if let replacement, prior != replacement.storageKey {
                // Keep the first explicit retirement relationship; no last-arrival fork winner.
                throw WorkoutError(
                    "replacement-conflict",
                    "The source identity already has a different replacement.")
            }
            return false
        }
        try database.run(
            "INSERT INTO evidence_tombstones(object_key,key_payload,first_sequence,replaced_by) VALUES (?,?,?,?)",
            [
                .text(key.storageKey), .blob(try encoder.encode(key)), .integer(sequence),
                replacement.map { .text($0.storageKey) } ?? .null,
            ])
        return true
    }

    private func linkEvidenceWorkout(
        _ observation: EvidenceObservation, workout: EvidenceWorkout,
        acceptedAt: Date
    ) throws {
        let timing = try WorkoutEvidenceTiming(
            key: observation.key, sourceStartedAt: workout.start.original,
            sourceEndedAt: workout.end.original,
            durationSeconds: workout.activeDurationSeconds?.canonical)
        let identity: (session: String, external: String)
        if observation.key.namespace == "pulse-demo.synthetic.p3d.v1",
            let uuid = UUID(uuidString: observation.key.sourceID)
        {
            identity = (
                SyntheticWorkoutReader.sessionID(for: uuid),
                SyntheticWorkoutReader.externalID(for: uuid)
            )
        } else {
            identity = (
                observation.key.namespace + ".workout." + observation.key.storageKey,
                observation.key.namespace + ".apple-watch." + observation.key.storageKey
            )
        }
        let existing = try database.rows(
            "SELECT id,observation FROM sessions WHERE source = 'apple-watch' AND external_id = ?",
            [.text(identity.external)]
        ) {
            (try $0.text(0), try decoder.decode(WatchObservation.self, from: $0.blob(1)))
        }.first
        let sessionID: String
        let original: WatchObservation
        if let existing {
            sessionID = existing.0; original = existing.1
            guard original.activity == workout.mappedActivity,
                try EvidenceInstant(original.startedAt).canonical == workout.start.canonical
            else {
                throw WorkoutError(
                    "workout-link-conflict",
                    "The legacy workout has different source timing or activity.")
            }
            if let minutes = original.durationMinutes, let duration = workout.activeDurationSeconds
            {
                guard duration.decimalValue == Decimal(minutes) * 60 else {
                    throw WorkoutError(
                        "workout-link-conflict",
                        "The legacy workout has a different known duration.")
                }
            }
        } else {
            sessionID = identity.session
            original = try WatchObservation(
                externalId: identity.external, activity: workout.mappedActivity,
                startedAt: workout.start.original,
                durationMinutes: timing.compatibilityDurationMinutes)
        }
        let command = try WorkoutCommand.receive(
            commandId: observation.key.namespace + ".receive." + observation.key.storageKey,
            sessionId: sessionID, observation: original)
        _ = try applyWithinTransaction(command, recordedAt: acceptedAt.timeIntervalSince1970)
        try database.run(
            "INSERT INTO workout_evidence_links(session_id,object_key,timing) VALUES (?,?,?)",
            [
                .text(sessionID), .text(observation.key.storageKey),
                .blob(try encoder.encode(timing)),
            ])
    }

    func workoutEvidenceState(sessionID: String) throws -> (
        timing: WorkoutEvidenceTiming?, removed: Bool
    ) {
        try database.rows(
            """
            SELECT l.timing,t.object_key FROM workout_evidence_links l
            LEFT JOIN evidence_tombstones t ON t.object_key = l.object_key WHERE l.session_id = ?
            """, [.text(sessionID)]
        ) {
            let removed = try evidenceOptionalText($0, 1) != nil
            return (
                removed ? nil : try decoder.decode(WorkoutEvidenceTiming.self, from: $0.blob(0)),
                removed
            )
        }.first ?? (nil, false)
    }
}

extension WorkoutStore {
    public func evidenceSnapshot(in window: EvidenceWindow, asOfSequence: Int? = nil) throws
        -> EvidenceSnapshot
    {
        // All queries share one read transaction so concurrent writers cannot split the snapshot.
        try database.transaction {
            // Acceptance time is shared by all records in a page. Keep conversion
            // local to this consistent snapshot; source timestamps still decode exactly.
            var acceptanceTimes: [UInt64: EvidenceInstant] = [:]
            func acceptedInstant(_ timestamp: Double) throws -> EvidenceInstant {
                if let existing = acceptanceTimes[timestamp.bitPattern] { return existing }
                let value = try EvidenceInstant(date: Date(timeIntervalSince1970: timestamp))
                acceptanceTimes[timestamp.bitPattern] = value
                return value
            }
            let maximum = try database.rows("SELECT COALESCE(MAX(sequence),0) FROM evidence_pages")
            { $0.integer(0) }.first!
            let cutoff = asOfSequence ?? maximum
            guard cutoff >= 0, cutoff <= maximum else {
                throw WorkoutError(
                    "invalid-cutoff", "The evidence cutoff is outside the accepted history.")
            }
            let observations = try database.rows(
                """
                SELECT o.raw,p.accepted_at,o.first_sequence,
                       (SELECT t.key_payload FROM evidence_tombstones t
                        WHERE t.replaced_by = o.object_key AND t.first_sequence <= ? ORDER BY t.first_sequence LIMIT 1)
                FROM evidence_objects o JOIN evidence_pages p ON p.sequence = o.first_sequence
                WHERE o.first_sequence <= ? AND o.occurred_at >= ? AND o.occurred_at < ?
                  AND NOT EXISTS (SELECT 1 FROM evidence_tombstones t
                                  WHERE t.object_key = o.object_key AND t.first_sequence <= ?)
                  AND (o.daily_key IS NULL OR NOT EXISTS (
                      SELECT 1 FROM evidence_objects newer WHERE newer.daily_key = o.daily_key
                      AND newer.daily_revision > o.daily_revision AND newer.first_sequence <= ?))
                ORDER BY o.occurred_at,o.object_key
                """,
                [
                    .integer(cutoff), .integer(cutoff), .text(window.start.sortKey),
                    .text(window.end.sortKey), .integer(cutoff), .integer(cutoff),
                ]
            ) { row in
                let observation = try decoder.decode(EvidenceObservation.self, from: row.blob(0))
                let replacement = try row.optionalBlob(3).map {
                    try decoder.decode(EvidenceObjectKey.self, from: $0)
                }
                return EvidenceRecord(
                    observation: observation,
                    acceptedAt: try acceptedInstant(evidenceNumber(row, 1)),
                    acceptedSequence: row.integer(2), replacementFor: replacement)
            }
            let tombstones = try database.rows(
                """
                SELECT t.key_payload,p.accepted_at,t.first_sequence,n.raw,o.occurred_at
                FROM evidence_tombstones t JOIN evidence_pages p ON p.sequence = t.first_sequence
                LEFT JOIN evidence_objects n ON n.object_key = t.replaced_by AND n.first_sequence <= ?
                LEFT JOIN evidence_objects o ON o.object_key = t.object_key AND o.first_sequence <= ?
                WHERE t.first_sequence <= ? ORDER BY t.first_sequence,t.object_key
                """, [.integer(cutoff), .integer(cutoff), .integer(cutoff)]
            ) { row -> EvidenceTombstone? in
                if let occurrence = try evidenceOptionalText(row, 4),
                    occurrence < window.start.sortKey || occurrence >= window.end.sortKey
                {
                    return nil
                }
                return EvidenceTombstone(
                    key: try decoder.decode(EvidenceObjectKey.self, from: row.blob(0)),
                    acceptedAt: try acceptedInstant(evidenceNumber(row, 1)),
                    acceptedSequence: row.integer(2),
                    replacementKey: try row.optionalBlob(3).map {
                        try decoder.decode(EvidenceObservation.self, from: $0).key
                    })
            }.compactMap { $0 }
            let applied = try database.rows(
                """
                SELECT f.payload,p.accepted_at FROM evidence_feeds f
                JOIN evidence_pages p ON p.sequence = (
                    SELECT MAX(h.sequence) FROM evidence_pages h WHERE h.feed_id = f.id AND h.sequence <= ?)
                """, [.integer(cutoff)]
            ) {
                (try decoder.decode(EvidenceFeed.self, from: $0.blob(0)), try evidenceNumber($0, 1))
            }.filter {
                $0.0.window.start.sortKey < window.end.sortKey
                    && $0.0.window.end.sortKey > window.start.sortKey
            }
            let families: [EvidenceFamily] = [
                .workout, .vo2Max, .heartRate, .restingHeartRate, .hrvSDNN, .dailySteps,
            ]
            let coverage = try families.compactMap { family -> EvidenceCoverage? in
                let records = observations.filter { $0.observation.key.family == family }
                let reads = applied.filter { $0.0.family == family }.map(\.1)
                guard !records.isEmpty || !reads.isEmpty else { return nil }
                return EvidenceCoverage(
                    family: family, observationCount: records.count,
                    latestOccurrence: records.max(by: {
                        $0.observation.occurredAt.sortKey < $1.observation.occurredAt.sortKey
                    })?.observation.occurredAt,
                    lastAppliedRead: try reads.max().map { try acceptedInstant($0) })
            }
            return EvidenceSnapshot(
                window: window, asOfSequence: cutoff, observations: observations,
                tombstones: tombstones, coverage: coverage)
        }
    }
}

/// Structural and semantic validation used before exporting and before restore commits.
/// It checks a closed local ledger; a checksum is not evidence of external authenticity.
enum HealthEvidencePersistence {
    static func validate(database: SQLiteDatabase) throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func invalid(_ message: String) -> WorkoutError { WorkoutError("invalid-archive", message) }
        let feeds = try database.rows(
            "SELECT id,payload,checkpoint,last_sequence,last_applied_at FROM evidence_feeds"
        ) { row in
            (
                try row.text(0), try decoder.decode(EvidenceFeed.self, from: row.blob(1)),
                try evidenceOptionalText(row, 2), row.integer(3), try row.value(4)
            )
        }
        var feedMap: [String: EvidenceFeed] = [:]
        for (id, feed, _, _, _) in feeds {
            guard id == feed.id else { throw invalid("An evidence feed differs from its index.") }
            feedMap[id] = feed
        }
        let pages = try database.rows(
            "SELECT sequence,feed_id,page_id,page_hash,previous_checkpoint,next_checkpoint,accepted_at,payload,receipt FROM evidence_pages ORDER BY sequence"
        ) { row in
            (
                row.integer(0), try row.text(1), try row.text(2), try row.blob(3),
                try evidenceOptionalText(row, 4), try evidenceOptionalText(row, 5),
                try evidenceNumber(row, 6),
                try decoder.decode(EvidencePage.self, from: row.blob(7)),
                try decoder.decode(EvidencePageReceipt.self, from: row.blob(8))
            )
        }
        var pageMap: [Int: EvidencePage] = [:]
        var checkpoints: [String: String] = [:]
        var last: [String: (Int, Double)] = [:]
        for (sequence, feedID, id, hash, previous, next, accepted, page, receipt) in pages {
            guard sequence > 0, accepted.isFinite, let feed = feedMap[feedID],
                page.feed.id == feedID, page.feed.namespace == feed.namespace,
                page.feed.family == feed.family,
                page.feed.configurationVersion == feed.configurationVersion,
                page.feed.window.start.canonical == feed.window.start.canonical,
                page.feed.window.end.canonical == feed.window.end.canonical,
                page.feed.window.timeZone == feed.window.timeZone,
                page.pageID == id, page.expectedCheckpoint == previous, page.nextCheckpoint == next,
                hash == evidenceHash(page.canonicalFingerprint), checkpoints[feedID] == previous,
                receipt.feedID == feedID, receipt.pageID == id,
                receipt.acceptedSequence == sequence,
                receipt.acceptedAt.canonical
                    == (try EvidenceInstant(date: Date(timeIntervalSince1970: accepted))).canonical,
                receipt.checkpoint == (next ?? previous), !receipt.replay,
                receipt.added >= 0, receipt.existing >= 0, receipt.replaced >= 0,
                receipt.removed >= 0
            else {
                throw invalid("An evidence page, receipt or checkpoint chain is inconsistent.")
            }
            checkpoints[feedID] = next ?? previous
            last[feedID] = (sequence, accepted)
            pageMap[sequence] = page
        }
        for (id, _, checkpoint, sequence, timestamp) in feeds {
            guard checkpoint == checkpoints[id], sequence == (last[id]?.0 ?? 0) else {
                throw invalid("The current evidence checkpoint differs from accepted pages.")
            }
            switch (timestamp, last[id]) {
            case (.null, nil): break
            case (.real(let time), .some(let prior)) where time == prior.1: break
            case (.integer(let time), .some(let prior)) where Double(time) == prior.1: break
            default: throw invalid("The evidence read time differs from accepted pages.")
            }
        }
        var objects: [String: EvidenceObservation] = [:]
        var objectSequences: [String: Int] = [:]
        let rows = try database.rows(
            "SELECT object_key,namespace,family,object_id,occurred_at,normalized,raw,semantic_hash,first_sequence,daily_key,daily_revision FROM evidence_objects"
        ) { row in
            (
                try row.text(0), try row.text(1), try row.text(2), try row.text(3), try row.text(4),
                try row.blob(5), try row.blob(6), try row.blob(7), row.integer(8),
                try evidenceOptionalText(row, 9), try row.value(10)
            )
        }
        for (
            key, namespace, family, id, occurred, normalized, raw, hash, sequence, dailyKey,
            dailyRevision
        ) in rows {
            let observation = try decoder.decode(EvidenceObservation.self, from: raw)
            let revision: Int?
            switch dailyRevision {
            case .null: revision = nil;
            case .integer(let x): revision = x;
            default: throw invalid("Invalid daily revision storage.")
            }
            guard observation.key.storageKey == key, observation.key.namespace == namespace,
                observation.key.family.rawValue == family, observation.key.sourceID == id,
                observation.occurredAt.sortKey == occurred, normalized == observation.canonicalData,
                hash == evidenceHash(observation.canonicalFingerprint),
                dailyKey == observation.snapshotKey,
                revision == observation.snapshotRevision, let page = pageMap[sequence]
            else {
                throw invalid("An evidence object differs from its immutable index.")
            }
            let candidates = page.operations.compactMap { operation -> EvidenceObservation? in
                switch operation {
                case .upsert(let x): return x;
                case .replace(_, let x): return x;
                case .remove: return nil
                }
            }
            guard let first = candidates.first(where: { $0.key.storageKey == key }),
                try encoder.encode(first) == raw
            else {
                throw invalid("An evidence object's first payload is not in its accepted page.")
            }
            objects[key] = observation
            objectSequences[key] = sequence
        }
        let tombstones = try database.rows(
            "SELECT object_key,key_payload,first_sequence,replaced_by FROM evidence_tombstones"
        ) {
            (
                try $0.text(0), try decoder.decode(EvidenceObjectKey.self, from: $0.blob(1)),
                $0.integer(2), try evidenceOptionalText($0, 3)
            )
        }
        for (storedKey, key, sequence, replacement) in tombstones {
            guard key.storageKey == storedKey, let page = pageMap[sequence] else {
                throw invalid("An evidence tombstone has no accepted parent.")
            }
            var justified = false
            for operation in page.operations {
                switch operation {
                case .remove(let old):
                    if old.storageKey == storedKey && replacement == nil { justified = true }
                case .replace(let old, let new):
                    if old.storageKey == storedKey && replacement == new.key.storageKey {
                        justified = true
                    }
                case .upsert:
                    break
                }
            }
            if !justified, let observation = objects[storedKey], let replacement,
                let newer = objects[replacement], observation.snapshotKey != nil,
                observation.snapshotKey == newer.snapshotKey,
                (observation.snapshotRevision ?? 0) < (newer.snapshotRevision ?? 0)
            {
                justified = page.operations.contains { op in
                    switch op {
                    case .upsert(let x), .replace(_, let x):
                        return x.key.storageKey == storedKey || x.key.storageKey == replacement;
                    case .remove: return false
                    }
                }
            }
            guard justified else {
                throw invalid("An evidence retirement is not justified by its accepted page.")
            }
        }
        let replacementEdges = Dictionary(
            uniqueKeysWithValues: tombstones.compactMap { item -> (String, String)? in
                item.3.map { (item.0, $0) }
            })
        for (key, old, sequence, successor) in tombstones {
            if let successor {
                guard let next = objects[successor],
                    (objectSequences[successor] ?? Int.max) <= sequence,
                    next.key.namespace == old.namespace, next.key.family == old.family
                else {
                    throw invalid("An evidence replacement has an invalid successor.")
                }
                var visited = Set<String>()
                var cursor: String? = key
                while let current = cursor {
                    guard visited.insert(current).inserted else {
                        throw invalid("An evidence replacement chain contains a cycle.")
                    }
                    cursor = replacementEdges[current]
                }
            }
        }
        let removalSequences = Dictionary(uniqueKeysWithValues: tombstones.map { ($0.0, $0.2) })
        for (sequence, _, _, _, _, _, _, page, receipt) in pages {
            var upserts = 0, replacementCount = 0
            for operation in page.operations {
                switch operation {
                case .upsert(let observation):
                    upserts += 1
                    guard let stored = objects[observation.key.storageKey],
                        stored.canonicalFingerprint == observation.canonicalFingerprint,
                        (objectSequences[observation.key.storageKey] ?? Int.max) <= sequence
                    else {
                        throw invalid("An accepted upsert is absent from the evidence ledger.")
                    }
                case .remove(let key):
                    guard (removalSequences[key.storageKey] ?? Int.max) <= sequence else {
                        throw invalid("An accepted removal has no durable tombstone.")
                    }
                case .replace(let old, let new):
                    upserts += 1; replacementCount += 1
                    if old.family == .dailySteps {
                        guard let prior = objects[old.storageKey],
                            prior.snapshotKey == new.snapshotKey,
                            (objectSequences[old.storageKey] ?? Int.max) < sequence,
                            (prior.snapshotRevision ?? Int.max) < (new.snapshotRevision ?? 0)
                        else {
                            throw invalid(
                                "A daily replacement does not advance its known source snapshot.")
                        }
                    }
                    guard let stored = objects[new.key.storageKey],
                        stored.canonicalFingerprint == new.canonicalFingerprint,
                        (objectSequences[new.key.storageKey] ?? Int.max) <= sequence,
                        (removalSequences[old.storageKey] ?? Int.max) <= sequence
                    else {
                        throw invalid("An accepted replacement is incomplete.")
                    }
                }
            }
            let added = objectSequences.values.filter { $0 == sequence }.count
            let removed = removalSequences.values.filter { $0 == sequence }.count
            guard receipt.added == added, receipt.existing == upserts - added,
                receipt.removed == removed, receipt.replaced == replacementCount
            else {
                throw invalid(
                    "An evidence receipt does not describe its accepted lifecycle writes.")
            }
        }
        let links = try database.rows(
            "SELECT session_id,object_key,timing FROM workout_evidence_links"
        ) {
            (
                try $0.text(0), try $0.text(1),
                try decoder.decode(WorkoutEvidenceTiming.self, from: $0.blob(2))
            )
        }
        for (sessionID, objectKey, timing) in links {
            guard let observation = objects[objectKey],
                case .workout(let workout) = observation.payload,
                timing.key == observation.key,
                try EvidenceInstant(timing.sourceStartedAt).canonical == workout.start.canonical,
                try EvidenceInstant(timing.sourceEndedAt).canonical == workout.end.canonical,
                timing.durationSeconds == workout.activeDurationSeconds?.canonical,
                let blob = try database.rows(
                    "SELECT observation FROM sessions WHERE id = ? AND origin = 'apple-watch'",
                    [.text(sessionID)], map: { try $0.blob(0) }
                ).first
            else {
                throw invalid("A precise workout link is inconsistent.")
            }
            let legacy = try decoder.decode(WatchObservation.self, from: blob)
            guard legacy.activity == workout.mappedActivity,
                try EvidenceInstant(legacy.startedAt).canonical == workout.start.canonical
            else {
                throw invalid("A workout link disagrees with its legacy source facts.")
            }
            if let minutes = legacy.durationMinutes, let seconds = workout.activeDurationSeconds {
                guard Decimal(minutes) * 60 == seconds.decimalValue else {
                    throw invalid("A workout link changes a known duration.")
                }
            }
        }
        guard
            links.count
                == objects.values.filter({ if case .workout = $0.payload { true } else { false } })
                .count
        else {
            throw invalid("An evidence workout is missing its durable handoff link.")
        }
    }
}
