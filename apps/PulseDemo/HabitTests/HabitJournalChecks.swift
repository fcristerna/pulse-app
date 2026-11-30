import Foundation

private struct HabitTestFailure: Error {
    let message: String
}

private func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw HabitTestFailure(message: message) }
}

@MainActor
private func reject(_ code: String, _ operation: @MainActor () async throws -> Void) async throws {
    do {
        try await operation()
        throw HabitTestFailure(message: "Expected rejection " + code)
    } catch let error as WorkoutError {
        try check(error.code == code, "Expected \(code), got \(error.code).")
    }
}

@main
struct HabitJournalChecks {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let file = directory.appendingPathComponent("sample-habits.sqlite")
        let store = try HabitJournalStore(file: file)
        let id = "sample-pages"
        let zone = "America/Mazatlan"
        let day = "2035-02-19"
        let beforeMidnight = "2035-02-20T06:59:59.999999999999999999Z"
        let markedAt = "2035-02-20T07:00:00Z"
        let changedAt = "2035-02-20T09:00:00Z"
        let definition = HabitCommand.define(
            actionID: "sample-define", habitID: id,
            title: "Morning pages", timeZone: zone)
        let created = try await store.apply(definition, recordedAt: beforeMidnight)
        try check(created.revision == 1 && !created.replay, "The definition was not committed.")
        let priorDay = try await store.day("2035-02-18")
        let sameDay = try await store.day(day)
        try check(
            priorDay.isEmpty && sameDay.count == 1 && sameDay[0].completion == nil,
            "Exact local creation or the unknown day was misclassified.")
        let replayDefine = try await store.apply(definition, recordedAt: "2035-02-17T00:00:00Z")
        try check(
            replayDefine.replay && replayDefine.recordedAt == beforeMidnight,
            "Definition replay changed the receipt.")
        try await reject("action_conflict") {
            _ = try await store.apply(
                .define(
                    actionID: "sample-define", habitID: id,
                    title: "Different title", timeZone: zone), recordedAt: markedAt)
        }

        try await reject("habit-recording-order") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "early", habitID: id, day: day,
                    expectedRevision: 0, completed: true), recordedAt: "2035-02-19T23:59:59-07:00")
        }
        try await reject("missing_completion") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "first-clear", habitID: id, day: day,
                    expectedRevision: 0, completed: false), recordedAt: markedAt)
        }
        let mark = HabitCommand.setCompletion(
            actionID: "mark", habitID: id, day: day, expectedRevision: 0, completed: true)
        let firstMark = try await store.apply(mark, recordedAt: markedAt)
        try check(firstMark.revision == 1 && !firstMark.replay, "First completion was unavailable.")
        let repeated = try await store.apply(mark, recordedAt: beforeMidnight)
        try check(
            repeated.replay && repeated.recordedAt == markedAt,
            "Completion replay changed its original acknowledgement.")
        try await reject("stale_revision") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "stale", habitID: id, day: day,
                    expectedRevision: 0, completed: false), recordedAt: changedAt)
        }
        try await reject("unchanged_completion") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "duplicate", habitID: id, day: day,
                    expectedRevision: 1, completed: true), recordedAt: changedAt)
        }
        try await reject("habit-recording-order") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "earlier-clear", habitID: id, day: day,
                    expectedRevision: 1, completed: false), recordedAt: beforeMidnight)
        }
        let cleared = try await store.apply(
            .setCompletion(
                actionID: "clear", habitID: id, day: day,
                expectedRevision: 1, completed: false), recordedAt: changedAt)
        let completionHistory = try await store.completionHistory(habitID: id, day: day)
        try check(
            cleared.revision == 2 && completionHistory.map(\.completed) == [false, true],
            "Clearing the mark discarded its history.")
        let otherDay = try await store.day("2035-02-20")
        try check(
            otherDay.count == 1 && otherDay[0].completion == nil,
            "An unreported day became a cleared mark.")

        _ = try await store.apply(
            .rename(
                actionID: "rename", habitID: id, expectedRevision: 1,
                title: "Páginas de la mañana"), recordedAt: changedAt)
        _ = try await store.apply(
            .archive(actionID: "archive", habitID: id, expectedRevision: 2),
            recordedAt: "2035-02-20T10:00:00Z")
        let prior = try await store.day(day)
        let unobserved = try await store.day("2035-02-20")
        try check(
            prior.count == 1 && prior[0].definition.isArchived
                && prior[0].completion?.completed == false
                && unobserved.isEmpty,
            "Archiving lost recorded history or exposed unobserved dates.")
        try await reject("archived_habit") {
            _ = try await store.apply(
                .setCompletion(
                    actionID: "archived-mark", habitID: id, day: day,
                    expectedRevision: 2, completed: true), recordedAt: "2035-02-20T11:00:00Z")
        }
        let reopened = try HabitJournalStore(file: file)
        let history = try await reopened.definitionHistory(habitID: id)
        try check(
            history.map(\.revision) == [3, 2, 1] && history.last?.title == "Morning pages",
            "Reopening lost the earlier definition.")
        let oldReceipt = try await reopened.apply(mark, recordedAt: changedAt)
        try check(
            oldReceipt.replay && oldReceipt.revision == 1 && oldReceipt.recordedAt == markedAt,
            "An archived habit blocked an old committed receipt.")

        let other = try HabitJournalStore(inMemory: ())
        let spellings = ["é", "e\u{0301}"]
        for (index, spelling) in spellings.enumerated() {
            _ = try await other.apply(
                .define(
                    actionID: "unicode-\(index)", habitID: spelling,
                    title: "Sample \(index)", timeZone: zone), recordedAt: markedAt)
        }
        let distinct = try await other.day("2035-02-20")
        try check(
            Set(distinct.map { Data($0.definition.id.utf8) }).count == 2,
            "Opaque UTF-8 identities merged.")
        try await reject("incomplete_result") { _ = try await other.day("2035-02-20", limit: 1) }

        let foreign = directory.appendingPathComponent("other.sqlite")
        let otherSchema = try SQLiteDatabase(file: foreign)
        try otherSchema.execute("CREATE TABLE other_samples (id TEXT PRIMARY KEY)")
        let original = try Data(contentsOf: foreign)
        try await reject("unexpected_store") { _ = try HabitJournalStore(file: foreign) }
        try check(try Data(contentsOf: foreign) == original, "The incompatible file changed.")

        let result =
            [
                "status": "PASS",
                "groups": [
                    "exact-local-creation-and-unknown", "immutable-receipts",
                    "first-completion-and-recorded-order", "conflicting-and-stale-changes",
                    "cleared-versus-unknown",
                    "rename-archive-and-historical-evidence", "reopen-and-archived-replay",
                    "opaque-identities-and-explicit-bounds", "independent-file-identity",
                ],
            ] as [String: Any]
        try FileHandle.standardOutput.write(
            contentsOf: JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                + Data([10]))
    }
}
