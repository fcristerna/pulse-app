import Foundation

enum PulseFormat {
    static let activities: [WorkoutActivity] = [
        .strength, .hybrid, .walk, .run, .stairStepper, .soccer, .other,
    ]
    static let feelings: [WorkoutFeeling] = [.easy, .steady, .hard]

    static func activity(_ value: WorkoutActivity) -> String {
        switch value {
        case .strength: "Strength training"
        case .hybrid: "Hybrid workout"
        case .walk: "Walk"
        case .run: "Run"
        case .stairStepper: "Stair stepper"
        case .soccer: "Soccer"
        case .other: "Other activity"
        }
    }

    static func feeling(_ value: WorkoutFeeling?) -> String {
        switch value {
        case .easy: "Easy"
        case .steady: "Steady"
        case .hard: "Hard"
        case nil: "Not recorded"
        }
    }

    static func source(_ entry: WorkoutHistoryEntry) -> String {
        entry.origin == "apple-watch" ? "Apple Watch" : "Manual"
    }

    static func duration(_ minutes: Int?) -> String {
        minutes.map { "\($0) min" } ?? "Not recorded"
    }

    static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    static func start(_ value: String) -> String {
        guard let date = date(value) else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = .current
        formatter.dateFormat = "MMM d, yyyy, h:mm a zzz"
        return formatter.string(from: date)
    }

    static func load(_ value: Double?) -> String {
        guard let value else { return "Load not recorded" }
        return value.formatted(.number.precision(.fractionLength(0...2))) + " kg"
    }

    static func repetitions(_ value: Int?) -> String {
        value.map { "\($0) reps" } ?? "Reps not recorded"
    }
}
