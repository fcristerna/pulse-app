import Foundation

/// A missing existing primary is not a successfully queried empty journal.
enum BodyWeightExistingRead: Sendable {
    case absent
    case snapshot(BodyWeightSnapshot)
}

enum BodyWeightExistingReader {
    /// Caller supplies its already-bound primary URL; this does not search or choose paths.
    static func read(file: URL, fromDay: String, throughDay: String) throws
        -> BodyWeightExistingRead
    {
        try BodyWeightCalendar.validate(day: fromDay)
        try BodyWeightCalendar.validate(day: throughDay)
        guard fromDay <= throughDay else {
            throw WorkoutError(
                "invalid-body-weight-range", "The requested weight dates are reversed.")
        }
        do {
            let reader = try BodyWeightStore(existingReadOnlyFile: file)
            return .snapshot(try reader.snapshot(fromDay: fromDay, throughDay: throughDay))
        } catch let error as WorkoutError where error.code == "existing-sqlite-absent" {
            return .absent
        }
    }
}
