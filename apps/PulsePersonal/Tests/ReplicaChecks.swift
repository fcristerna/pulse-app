import Foundation
import SQLite3

private func check(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !condition() { throw WorkoutError("scenario-failed", reason) }
}

/// Export checks with generated data: generations, consistency under writes, turning off,
/// and a copy that gives the same numbers as the journal it came from.
enum ReplicaChecks {
    private static func pragma(_ file: URL, _ name: String) -> Int {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
            let connection
        else { return -1 }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "PRAGMA " + name, -1, &statement, nil) == SQLITE_OK
        else { return -1 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : -1
    }

    private static func text(_ file: URL, _ sql: String) -> String? {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
            let connection
        else { return nil }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0)
        else { return nil }
        return String(cString: value)
    }

    private static func generations(_ root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter {
            $0.hasPrefix("gen-")
        }.sorted()
    }

    @MainActor
    static func run(root: URL) async throws -> [String] {
        var passed: [String] = []
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let ns = SyntheticHealthChanges.syntheticNamespace
        let zone = TimeZone(identifier: "America/Mazatlan")!
        let clock = try EvidenceInstant("2026-06-15T20:00:00-07:00").date
        let journal = try PersonalJournal(
            root: root.appendingPathComponent("Phone"), now: { clock }, zone: { zone })
        let changes = SyntheticHealthChanges(
            initial: try SyntheticHealthChanges.sampleHistory(endingAt: clock, zone: zone),
            details: SyntheticHealthChanges.sampleDetails)
        _ = await journal.healthSyncEngine(source: changes).sync(trigger: .test)
        let metrics = SyntheticMetrics()
        let engine = journal.metricEngine(source: metrics)
        _ = await engine.sync(trigger: .test)
        try PersonalDemoSeed.seedTrends(journal)
        let replica = root.appendingPathComponent("Replica")
        func export(force: Bool = false) throws -> ReplicaExport.Outcome {
            try ReplicaExport.export(
                stores: journal.directory, names: PersonalJournal.storeNames, to: replica,
                install: "install-a", app: "0.6.0 (6)", namespace: ns, timeZone: zone.identifier,
                now: clock, force: force)
        }

        // First generation: every store, with digests and schema numbers that match the files.
        guard case .written(let first) = try export() else {
            throw WorkoutError("scenario-failed", "The first export writes.")
        }
        let folder = replica.appendingPathComponent(first.folder ?? "")
        try check(
            first.generation == 1 && first.enabled
                && first.stores.map(\.name) == PersonalJournal.storeNames,
            "The first generation lists every store in order.")
        for store in first.stores {
            let copy = folder.appendingPathComponent(store.name),
                live = journal.directory.appendingPathComponent(store.name)
            try check(
                try ReplicaExport.sha256(copy) == store.sha256,
                "Each digest matches its snapshot file: \(store.name).")
            try check(
                pragma(copy, "application_id") == pragma(live, "application_id")
                    && store.applicationID == pragma(live, "application_id")
                    && pragma(copy, "user_version") == store.userVersion
                    && store.userVersion == pragma(live, "user_version"),
                "Each snapshot keeps its store's identity and schema version: \(store.name).")
            try check(
                text(copy, "PRAGMA integrity_check") == "ok",
                "Each snapshot passes SQLite's integrity check: \(store.name).")
        }
        try check(
            try ReplicaExport.manifest(in: replica) == first,
            "The manifest on disk is the one returned.")
        let attributes = try fm.attributesOfItem(atPath: replica.path)
        try check(
            (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
            "The replica folder is private.")
        passed.append("replica_first_generation")

        // Nothing changed: no new generation. A change: a new one, and only the two newest stay.
        try check(try export() == .unchanged, "Opening Pulse without a change writes nothing.")
        await metrics.set("day.steps", [MetricDay(day: "2026-06-15", value: 4321)])
        _ = await engine.sync(trigger: .test, groups: [.day])
        guard case .written(let second) = try export() else {
            throw WorkoutError("scenario-failed", "A change writes a new generation.")
        }
        try check(
            second.generation == 2 && generations(replica) == ["gen-000001", "gen-000002"],
            "A change adds generation 2 and keeps generation 1 for a copy in progress.")
        try check(
            second.stores.first { $0.name == "metrics.sqlite" }?.sha256
                != first.stores.first { $0.name == "metrics.sqlite" }?.sha256,
            "The changed store has a new digest.")
        guard case .written(let third) = try export(force: true) else {
            throw WorkoutError("scenario-failed", "A forced export writes.")
        }
        try check(
            third.generation == 3 && generations(replica) == ["gen-000002", "gen-000003"],
            "Older generations are removed.")
        passed.append("replica_generations")

        // The copy gives the same numbers as the phone.
        let mac = root.appendingPathComponent("Mac")
        try fm.createDirectory(
            at: mac.appendingPathComponent("PulsePersonal"), withIntermediateDirectories: true)
        for store in third.stores {
            try fm.copyItem(
                at: replica.appendingPathComponent(third.folder!).appendingPathComponent(
                    store.name),
                to: mac.appendingPathComponent("PulsePersonal").appendingPathComponent(store.name))
        }
        let copy = try PersonalJournal(root: mac, now: { clock }, zone: { zone })
        let phoneBoard = try journal.metricBoard(namespace: ns),
            macBoard = try copy.metricBoard(namespace: ns)
        try check(
            phoneBoard.series == macBoard.series && phoneBoard.nights.count == macBoard.nights.count
                && phoneBoard.heartPeak == macBoard.heartPeak && !phoneBoard.series.isEmpty,
            "Every metric series, night and heart peak matches on the copy.")
        let phoneTrends = try journal.trends(namespace: ns),
            macTrends = try copy.trends(namespace: ns)
        try check(
            phoneTrends.weeks == macTrends.weeks && phoneTrends.plan == macTrends.plan
                && phoneTrends.restingHeartRate.days == macTrends.restingHeartRate.days
                && phoneTrends.heartRateVariability.days == macTrends.heartRateVariability.days
                && phoneTrends.energy.days == macTrends.energy.days
                && phoneTrends.fitness.estimates == macTrends.fitness.estimates
                && !phoneTrends.weeks.isEmpty, "Trends match on the copy.")
        try check(
            try journal.history().map(\.id) == copy.history().map(\.id)
                && journal.healthStatus(namespace: ns).map(\.state)
                    == copy.healthStatus(namespace: ns).map(\.state),
            "History and Data health match on the copy.")
        passed.append("replica_same_numbers")

        // A snapshot taken while another connection writes holds whole transactions only.
        let busy = root.appendingPathComponent("Busy")
        try fm.createDirectory(at: busy, withIntermediateDirectories: true)
        let busyFile = busy.appendingPathComponent("busy.sqlite")
        var writer: OpaquePointer?
        guard
            sqlite3_open_v2(
                busyFile.path, &writer,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
                == SQLITE_OK,
            let writer
        else { throw WorkoutError("scenario-failed", "The busy store opens.") }
        sqlite3_busy_timeout(writer, 5_000)
        sqlite3_exec(
            writer, "CREATE TABLE rows(x INTEGER); PRAGMA application_id = 42;", nil, nil, nil)
        nonisolated(unsafe) let handle = writer
        let writing = Task.detached {
            for batch in 0..<300 {
                sqlite3_exec(handle, "BEGIN IMMEDIATE", nil, nil, nil)
                for row in 0..<50 {
                    sqlite3_exec(
                        handle, "INSERT INTO rows VALUES (\(batch * 50 + row))", nil, nil, nil)
                }
                sqlite3_exec(handle, "COMMIT", nil, nil, nil)
            }
        }
        let busyReplica = root.appendingPathComponent("BusyReplica")
        var counts: [Int] = []
        for _ in 0..<12 {
            if case .written(let manifest) = try ReplicaExport.export(
                stores: busy, names: ["busy.sqlite"], to: busyReplica,
                install: "install-a", app: "0.6.0 (6)", namespace: ns,
                timeZone: zone.identifier, now: clock, force: true)
            {
                let file = busyReplica.appendingPathComponent(manifest.folder!)
                    .appendingPathComponent("busy.sqlite")
                try check(
                    text(file, "PRAGMA integrity_check") == "ok",
                    "A snapshot taken during writes is intact.")
                counts.append(Int(text(file, "SELECT COUNT(*) FROM rows") ?? "-1") ?? -1)
            }
        }
        await writing.value
        sqlite3_close(writer)
        try check(
            counts.count == 12 && counts.allSatisfy { $0 >= 0 && $0 % 50 == 0 },
            "Every snapshot taken during writes holds whole transactions: \(counts).")
        try check(
            Set(counts).count > 1 && counts.contains { $0 < 15_000 },
            "The snapshots were taken while writes went on: \(counts).")
        passed.append("replica_consistent_under_writes")

        // A failed export leaves the last good generation and no partial folder.
        let lone = root.appendingPathComponent("Lone")
        try fm.createDirectory(at: lone, withIntermediateDirectories: true)
        try fm.copyItem(at: busyFile, to: lone.appendingPathComponent("busy.sqlite"))
        let before = try ReplicaExport.manifest(in: busyReplica)
        do {
            _ = try ReplicaExport.export(
                stores: lone, names: ["busy.sqlite", "missing.sqlite"], to: busyReplica,
                install: "install-a", app: "0.6.0 (6)", namespace: ns, timeZone: zone.identifier,
                now: clock, force: true)
            throw WorkoutError("scenario-failed", "An export with a missing store fails.")
        } catch let failure as ReplicaExport.Failure {
            try check(
                failure.reason == "store-missing", "The missing store is named as the reason.")
        }
        let leftovers = try fm.contentsOfDirectory(atPath: busyReplica.path).filter {
            $0.hasPrefix(".incoming-")
        }
        try check(
            leftovers.isEmpty && (try ReplicaExport.manifest(in: busyReplica)) == before
                && fm.fileExists(atPath: busyReplica.appendingPathComponent(before.folder!).path),
            "A failed export leaves the last good generation and no partial folder.")
        passed.append("replica_failed_export")

        // Turning the copy off removes every generation and says so; turning it on again starts a new one.
        let off = try ReplicaExport.disable(
            root: replica, install: "install-a", app: "0.6.0 (6)", namespace: ns,
            timeZone: zone.identifier, now: clock)
        try check(
            !off.enabled && off.folder == nil && off.stores.isEmpty && off.generation == 4
                && generations(replica).isEmpty,
            "Turning the copy off removes every generation and leaves a manifest that says it is off."
        )
        guard case .written(let again) = try export() else {
            throw WorkoutError("scenario-failed", "Turning it on again writes.")
        }
        try check(
            again.generation == 5 && generations(replica) == ["gen-000005"],
            "Turning it on again writes generation 5.")
        passed.append("replica_turn_off")

        // A large generated history: the snapshot stays fast enough to run after each sync.
        let large = SyntheticMetrics()
        let bigJournal = try PersonalJournal(
            root: root.appendingPathComponent("Large"), now: { clock }, zone: { zone })
        let bigEngine = bigJournal.metricEngine(source: large)
        _ = await bigEngine.sync(trigger: .test)
        try bigJournal.metrics.database.transaction {
            for offset in 0..<4_000 {
                let day = try SleepEnergyCalendar.nextDay("2026-06-15", adding: -(offset % 1_500))
                try bigJournal.metrics.database.run(
                    "INSERT OR REPLACE INTO days (namespace, metric, day, value) VALUES (?, ?, ?, ?)",
                    [
                        .text(ns), .text("filler.\(offset / 1_500)"), .text(day),
                        .real(Double(offset)),
                    ])
            }
        }
        let started = Date()
        _ = try ReplicaExport.export(
            stores: bigJournal.directory, names: PersonalJournal.storeNames,
            to: root.appendingPathComponent("LargeReplica"), install: "install-a", app: "0.6.0 (6)",
            namespace: ns, timeZone: zone.identifier, now: clock)
        let seconds = Date().timeIntervalSince(started)
        try check(
            seconds < 2, "A large history exports in under 2 seconds on the Mac (took \(seconds)).")
        passed.append("replica_large_history")
        return passed
    }
}
