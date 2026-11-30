import Foundation

/// A deterministic source fixture for the isolated simulator walkthrough.
enum WeeklyReviewFixture {
    static func seed(_ store: WorkoutStore) throws {
        let strength = try TrainingPlanSession(
            id: "demo-plan-strength", activity: .strength,
            start: "2035-02-19T10:00:00-07:00", end: "2035-02-19T11:00:00-07:00",
            strengthFocus: "push")
        let hybrid = try TrainingPlanSession(
            id: "demo-plan-hybrid", activity: .hybrid,
            start: "2035-02-20T17:30:00-07:00", end: "2035-02-20T18:30:00-07:00")
        let future = try TrainingPlanSession(
            id: "demo-plan-future", activity: .walk,
            start: "2035-02-23T07:30:00-07:00", end: "2035-02-23T08:00:00-07:00")
        for plan in [strength, hybrid, future] {
            _ = try store.applyPlanCommand(.accept(actionID: plan.id + ".accept", session: plan))
        }
        let press = try WorkoutExercise(
            name: "Dumbbell Bench Press", loadKg: nil, reps: nil, catalogID: "dumbbell-bench-press")
        let trained = try WorkoutCommand.saveManual(
            commandId: "demo-workout-strength.save",
            sessionId: "demo-workout-strength", activity: .strength,
            startedAt: "2035-02-19T10:05:00-07:00",
            durationMinutes: 45, exercises: [press], feeling: .steady)
        _ = try store.apply(trained)
        _ = try store.applyPlanCommand(
            .linkExisting(
                actionID: "demo-plan-strength.finish",
                itemID: strength.id, expectedVersion: 1, workoutID: trained.sessionId))
        _ = try store.apply(
            .saveManual(
                commandId: "demo-workout-walk.save", sessionId: "demo-workout-walk",
                activity: .walk, startedAt: "2035-02-21T07:30:00-07:00", durationMinutes: 25,
                exercises: [], feeling: .easy))
        let sample = try WatchObservation(
            externalId: "demo-watch-sample", activity: .stairStepper,
            startedAt: "2035-02-22T14:44:00-07:00", durationMinutes: 25)
        _ = try store.apply(
            .receive(
                commandId: "demo-workout-pending.receive",
                sessionId: "demo-workout-pending", observation: sample))
    }
}
