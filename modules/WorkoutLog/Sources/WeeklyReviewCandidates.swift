extension WeeklyReviewSnapshot {
    /// Translate verified in-period facts into reviewable workflow candidates.
    func highlightCandidates() -> [WeeklyHighlight] {
        var pending: [WeeklyHighlightReference] = []
        var unlinked: [WeeklyHighlightReference] = []
        var unknownDuration: [WeeklyHighlightReference] = []
        var unreported: [WeeklyHighlightReference] = []
        for day in days where day.isElapsed {
            for workout in day.workouts {
                let source = WeeklyHighlightReference(
                    id: workout.id, day: day.day, revision: workout.revision)
                if workout.phase == .review {
                    pending.append(source)
                } else if workout.durationSeconds == nil {
                    unknownDuration.append(source)
                }
            }
            for plan in day.plans where plan.status == .unlinkedElapsed {
                unlinked.append(
                    WeeklyHighlightReference(id: plan.id, day: day.day, revision: plan.version))
            }
            if day.diaryState == .missing {
                unreported.append(WeeklyHighlightReference(id: "morning:" + day.day, day: day.day))
            }
        }
        let facts = [
            WeeklyHighlight(kind: .pendingWorkouts, evidence: pending),
            WeeklyHighlight(kind: .elapsedUnlinkedPlans, evidence: unlinked),
            WeeklyHighlight(kind: .missingWorkoutDuration, evidence: unknownDuration),
            WeeklyHighlight(kind: .missingDiaryMornings, evidence: unreported),
        ]
        return facts.filter { !$0.evidence.isEmpty }
    }
}
