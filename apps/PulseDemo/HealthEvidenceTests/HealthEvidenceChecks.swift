import Darwin
import Foundation

struct EvidenceCheckFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ value: @autoclosure () throws -> Bool, _ description: String) throws {
    guard try value() else { throw EvidenceCheckFailure(description: description) }
}

func expectRejection(_ operation: () throws -> Void) throws {
    do { try operation() } catch is WorkoutError { return } catch is DecodingError { return }
    throw EvidenceCheckFailure(description: "Expected evidence operation to be rejected")
}

func applyScenario(_ scenario: SampleEvidenceScenario, to store: WorkoutStore) throws
    -> [EvidencePageReceipt]
{
    try scenario.requests().compactMap { request in
        guard case .page(let page) = request else { return nil }
        return try store.applyEvidencePage(page, acceptedAt: scenario.now)
    }
}

func familyPages(_ scenario: SampleEvidenceScenario, feedID: String) throws -> [EvidencePage] {
    try scenario.requests().compactMap { request in
        guard case .page(let page) = request, page.feed.id == feedID else { return nil }
        return page
    }
}

func accept(
    _ store: WorkoutStore, _ page: EvidencePage, _ time: Date = SampleHealthEvidence.initialNow
) throws -> EvidencePageReceipt {
    try store.applyEvidencePage(page, acceptedAt: time)
}

func printEvidenceResult(_ result: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

@main
private struct HealthEvidenceChecks {
    static func interruptPage() throws -> EvidencePage {
        let sample = try SampleHealthEvidence.initialPages().first { $0.feed.id == "workouts-1" }!
        guard case .upsert(let original) = sample.operations[0] else {
            throw EvidenceCheckFailure(description: "Missing workout fixture operation")
        }
        let secondKey = try EvidenceObjectKey(
            namespace: original.key.namespace, family: .workout,
            sourceID: "workout-interruption-extra")
        let second = try EvidenceObservation(
            key: secondKey, occurredAt: original.occurredAt,
            source: original.source, payload: original.payload)
        return try EvidencePage(
            feed: sample.feed, pageID: sample.pageID, expectedCheckpoint: nil,
            nextCheckpoint: sample.nextCheckpoint, operations: sample.operations + [.upsert(second)]
        )
    }

    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3 else {
            throw EvidenceCheckFailure(
                description: "Supply the scratch directory and pinned archive")
        }
        if arguments[1] == "interrupt" {
            let stage = arguments[2]
            let file = URL(fileURLWithPath: arguments[3])
            let store = try WorkoutStore(file: file)
            _ = try store.applyEvidencePage(
                interruptPage(), acceptedAt: SampleHealthEvidence.initialNow,
                afterOperation: { index in if stage == "midway", index == 0 { _exit(72) } },
                beforeCommit: { if stage == "precommit" { _exit(72) } })
            if stage == "after-commit" { _exit(72) }
            throw EvidenceCheckFailure(description: "Unexpected interrupt stage")
        }

        if arguments[1] == "race" {
            let file = URL(fileURLWithPath: arguments[2])
            let encoded = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
            let contender = try JSONDecoder().decode(EvidencePage.self, from: encoded)
            do { _ = try accept(WorkoutStore(file: file), contender); _exit(74) } catch let error
                as WorkoutError where error.code == "stale-checkpoint"
            { _exit(73) }
        }

        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let oldArchive = URL(fileURLWithPath: arguments[2])
        try checkEvidenceWire()
        let counts = try checkEvidenceLifecycle(root)
        try checkInterruption(root)
        try checkCompatibility(root, oldArchive: oldArchive)
        try printEvidenceResult([
            "status": "PASS", "groups": (counts + ["E11", "E13", "E14"]).sorted(),
            "strict_wire": "PASS",
        ])
        if arguments.contains("--benchmark") { try measureEvidence(root) }
    }

    static func checkInterruption(_ root: URL) throws {
        let page = try interruptPage()
        for stage in ["midway", "precommit", "after-commit"] {
            let file = root.appendingPathComponent("interrupt-\(stage).sqlite")
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["interrupt", stage, file.path]
            try child.run()
            child.waitUntilExit()
            try expect(child.terminationStatus == 72, "Interrupt child must reach \(stage)")
            let reopened = try WorkoutStore(file: file)
            let committed = stage == "after-commit"
            let previous = try reopened.evidenceSnapshot(in: SampleHealthEvidence.window)
            try expect(
                previous.observations.count == (committed ? 2 : 0),
                "Unexpected records after \(stage)")
            try expect(
                previous.coverage.count == (committed ? 1 : 0),
                "Unexpected checkpoint after \(stage)")
            try expect(
                reopened.log().inbox.count == (committed ? 2 : 0), "Unexpected link after \(stage)")
            let receipt = try accept(reopened, page)
            try expect(receipt.replay == committed, "Only a committed interruption should replay")
            try expect(
                reopened.log().inbox.count == 2, "Retry should leave exactly two pending workouts")
            try expect(
                reopened.evidenceSnapshot(in: SampleHealthEvidence.window).observations.count == 2,
                "Retry should leave exactly two active objects")
            try reopened.verifyIntegrity()
        }
    }

    static func checkCompatibility(_ root: URL, oldArchive: URL) throws {
        let oldFile = root.appendingPathComponent("legacy.sqlite")
        let legacyRows = try rawSnapshot(oldFile)
        let migrated = try WorkoutStore(file: oldFile, syntheticMaintenance: .integrationTests)
        try expect(
            rawSnapshot(oldFile) == legacyRows, "Migration changed existing rows or receipt bytes")
        try expect(
            SQLiteDatabase(file: oldFile).rows("PRAGMA user_version") { $0.integer(0) }.first
                == WorkoutStore.currentSchemaVersion,
            "Migration must reach the current workout schema")
        let oldDestinationFile = root.appendingPathComponent("old-restore.sqlite")
        let oldDestination = try WorkoutStore(
            file: oldDestinationFile, syntheticMaintenance: .integrationTests)
        try oldDestination.restoreArchive(Data(contentsOf: oldArchive))
        try expect(
            rawSnapshot(oldDestinationFile) == legacyRows,
            "Format 1 restore must retain legacy rows exactly")
        for command in try fixtureCommands() {
            try expect(
                migrated.apply(command).replay && oldDestination.apply(command).replay,
                "Legacy commands must replay in both paths")
        }

        _ = try applyScenario(.initial, to: migrated)
        let baseline = try migrated.evidenceSnapshot(in: SampleHealthEvidence.window)
        _ = try applyScenario(.lateAndReplacement, to: migrated)
        _ = try applyScenario(.deleteLatest, to: migrated)
        let latest = try migrated.evidenceSnapshot(in: SampleHealthEvidence.window)
        let archive = try migrated.exportArchive()
        let independent = root.appendingPathComponent("independent.pulsearchive")
        try archive.write(to: independent)
        let restoredFile = root.appendingPathComponent("new-restore.sqlite")
        let restored = try WorkoutStore(file: restoredFile, syntheticMaintenance: .integrationTests)
        try expectRejection { try restored.restoreArchive(Data("corrupt".utf8)) }
        let wrongScope = try WorkoutStore(
            file: root.appendingPathComponent("wrong-scope.sqlite"),
            syntheticMaintenance: .pulseDemo)
        try expectRejection { try wrongScope.restoreArchive(archive) }
        try restored.restoreArchive(archive)
        let reopened = try WorkoutStore(file: restoredFile, syntheticMaintenance: .integrationTests)
        try expect(
            reopened.exportArchive() == archive,
            "The current archive must survive exact export after reopening")
        let asOf = try reopened.evidenceSnapshot(
            in: SampleHealthEvidence.window, asOfSequence: baseline.asOfSequence)
        let projected = try reopened.evidenceSnapshot(in: SampleHealthEvidence.window)
        try expect(
            asOf == baseline && projected == latest,
            "The current archive must retain historical and current projections")
        try expectRejection { try reopened.restoreArchive(archive) }
        for receipt in try applyScenario(.replay, to: reopened) {
            try expect(receipt.replay, "Replayed evidence receipt must survive restore")
        }
        try expect(
            reopened.evidenceSnapshot(in: SampleHealthEvidence.window) == latest,
            "Replay changed restored projections")
        try expectRejection { try reopened.clearSyntheticWorkouts() }
        try reopened.clearSyntheticData()
        let cleared = try WorkoutStore(file: restoredFile, syntheticMaintenance: .integrationTests)
        try expect(
            cleared.log().history.isEmpty && cleared.log().inbox.isEmpty,
            "Clear must remove all workouts")
        let empty = try cleared.evidenceSnapshot(in: SampleHealthEvidence.window)
        try expect(
            empty.observations.isEmpty && empty.coverage.isEmpty && empty.tombstones.isEmpty,
            "Clear must remove evidence, checkpoints, and tombstones")
        try expect(
            Data(contentsOf: independent) == archive, "Clear changed the independent archive")
        try cleared.verifyIntegrity()
    }
}
