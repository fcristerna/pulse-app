import Foundation

extension WorkoutStore {
    /// Complete, bounded week by event start. The two training sources share this SQLite read snapshot.
    /// The diary lives in its own file and is read independently.
    func weeklyReviewTraining(
        in window: WeeklyReviewWindow, limit: Int = 512,
        capturedAt: Date? = nil,
        betweenSourceReads: () throws -> Void = {}
    ) throws -> WeeklyReviewTrainingInput {
        guard (1...512).contains(limit) else {
            throw WorkoutError(
                "weekly-source-bound", "The weekly training read needs a valid row limit.")
        }
        return try database.transaction(deferred: true) {
            // The workout ledger stores UTC starts with variable fractional width. Local midnight
            // boundaries lie on whole seconds, so a prefix comparison keeps the exact half-open range.
            let workoutBounds: [SQLiteValue] = [
                .text(String(window.start.canonical.prefix(19))),
                .text(String(window.end.canonical.prefix(19))), .integer(limit + 1),
            ]
            let workoutKeys = try database.rows(
                """
                SELECT r.session_id, p.item_id FROM revisions r
                LEFT JOIN training_plan_links p ON p.workout_id = r.session_id
                LEFT JOIN workout_evidence_links l ON l.session_id = r.session_id
                LEFT JOIN evidence_tombstones t ON t.object_key = l.object_key
                WHERE r.started_at >= ? AND r.started_at < ?
                  AND r.version = (SELECT MAX(h.version) FROM revisions h WHERE h.session_id = r.session_id)
                  AND NOT (r.phase = 'review' AND t.object_key IS NOT NULL)
                ORDER BY RTRIM(r.started_at, 'Z'), r.session_id LIMIT ?
                """, workoutBounds
            ) { row -> (String, String?) in
                let plan: String?
                if case .text(let id) = try row.value(1) { plan = id } else { plan = nil }
                return (try row.text(0), plan)
            }
            let observedAt = capturedAt ?? Date()
            guard observedAt.timeIntervalSince1970.isFinite else { throw Self.invalidWeeklyRead }
            let captured = try EvidenceInstant(date: observedAt).canonical
            try betweenSourceReads()
            let planBounds: [SQLiteValue] = [
                .text(window.start.sortKey), .text(window.end.sortKey), .integer(limit + 1),
            ]
            let planKeys = try database.rows(
                """
                SELECT r.item_id FROM training_plan_revisions r
                WHERE r.start_at >= ? AND r.start_at < ?
                  AND r.version = (SELECT MAX(h.version) FROM training_plan_revisions h WHERE h.item_id = r.item_id)
                ORDER BY r.start_at,r.item_id LIMIT ?
                """, planBounds
            ) { try $0.text(0) }
            guard workoutKeys.count <= limit, planKeys.count <= limit else {
                throw WorkoutError(
                    "weekly-source-bound",
                    "The stored training week exceeds the review's safe read limit.")
            }
            let workouts = try workoutKeys.map { id, link -> WeeklyReviewWorkoutRecord in
                guard let entry = try workoutForPlan(id: id) else { throw Self.invalidWeeklyRead }
                return WeeklyReviewWorkoutRecord(entry: entry, linkedPlanID: link)
            }
            let plans = try planKeys.map { id in
                guard let item = try planItem(id: id) else { throw Self.invalidWeeklyRead }
                return item
            }
            return try WeeklyReviewTrainingInput(
                workouts: workouts, plans: plans, capturedAt: captured)
        }
    }

    private static var invalidWeeklyRead: WorkoutError {
        WorkoutError(
            "weekly-source-invalid",
            "Pulse could not verify an entry in the weekly training snapshot.")
    }
}
