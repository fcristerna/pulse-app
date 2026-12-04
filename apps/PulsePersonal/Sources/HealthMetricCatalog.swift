import Foundation

// Every Health metric Pulse shows is defined once here. Sync, Data health, Trends, the permission
// request and the tests read this list.
// List set on December 3, 2026. Location, routes, ECG and heart alerts, reproductive
// health, medication, symptoms, alcohol and sleep apnea stay out.

enum HealthMetricGroup: String, CaseIterable, Sendable {
    case sleep, recovery, day, workout, movement, body, surroundings

    var title: String {
        switch self {
        case .sleep: "Sleep"
        case .recovery: "Heart and recovery"
        case .day: "Daily activity"
        case .workout: "Workout performance"
        case .movement: "Walking and stairs"
        case .body: "Body"
        case .surroundings: "Sound and daylight"
        }
    }

    var symbol: String {
        switch self {
        case .sleep: "bed.double.fill"
        case .recovery: "heart.fill"
        case .day: "figure.walk"
        case .workout: "stopwatch.fill"
        case .movement: "figure.stairs"
        case .body: "scalemass.fill"
        case .surroundings: "sun.max.fill"
        }
    }

    /// One plain question the group answers.
    var question: String {
        switch self {
        case .sleep: "Did I sleep enough, and at regular hours?"
        case .recovery: "Is my heart recovering as usual?"
        case .day: "How much did I move?"
        case .workout: "How hard was it, and am I improving?"
        case .movement: "Is the way I walk changing?"
        case .body: "How is my body changing?"
        case .surroundings: "How loud and how bright were my days?"
        }
    }
}

/// How one day's value is formed from Apple Health.
enum HealthMetricReading: Sendable, Equatable {
    /// Daily total. HealthKit merges iPhone and Watch so nothing counts twice. Today is incomplete.
    case sum
    /// Daily average, with the lowest and highest sample.
    case average
    /// The last value of the day, for measurements such as weight.
    case latest
    /// Hours of the day with at least one sample of a category, such as stand hours.
    case hours(category: String)
    /// Read through the evidence ledger, sample by sample (the metrics Pulse already read in 0.4.0).
    case evidence(EvidenceFamily)
    /// Derived from the nights built from sleep stages.
    case night(SleepField)
}

enum SleepField: String, Sendable { case asleep, deep, rem, core, awake, bedtime, wake }

/// The chart that fits the metric: bars for totals, lines for averages, points for sparse estimates.
enum HealthMetricChart: Sendable { case bars, line, points, range, sleepStages, sleepTimes }

struct HealthMetric: Identifiable, Sendable {
    let id: String
    let title: String
    let group: HealthMetricGroup
    /// HealthKit identifier (`HKQuantityTypeIdentifier…` without prefix) for quantity metrics.
    let healthKit: String?
    /// HealthKit unit string the value is read in.
    let healthKitUnit: String?
    /// Multiplies the HealthKit value, e.g. 100 for a fraction shown as a percentage.
    let scale: Double
    let unit: String
    let digits: Int
    let reading: HealthMetricReading
    let chart: HealthMetricChart
    let symbol: String
    /// How often a worn watch normally adds a value. Nil when a gap is normal (workouts, a scale).
    let expectedDays: Int?
    /// One sentence on where the value comes from.
    let note: String
    /// Compared with the owner's usual range. Never a medical interpretation.
    let comparable: Bool

    init(
        _ id: String, _ title: String, _ group: HealthMetricGroup, healthKit: String? = nil,
        unit healthKitUnit: String? = nil,
        scale: Double = 1, shows unit: String, digits: Int = 0, _ reading: HealthMetricReading,
        chart: HealthMetricChart,
        symbol: String, every expectedDays: Int? = nil, comparable: Bool = false, _ note: String
    ) {
        self.id = id; self.title = title; self.group = group; self.healthKit = healthKit
        self.healthKitUnit = healthKitUnit; self.scale = scale; self.unit = unit;
        self.digits = digits
        self.reading = reading; self.chart = chart; self.symbol = symbol;
        self.expectedDays = expectedDays
        self.note = note; self.comparable = comparable
    }

    /// Read as daily statistics into the metric store (not the evidence ledger or sleep nights).
    var isDaily: Bool {
        switch reading {
        case .sum, .average, .latest, .hours: true
        case .evidence, .night: false
        }
    }

    /// Today's value can still grow, so it is shown as incomplete and left out of averages.
    var todayIsPartial: Bool {
        switch reading {
        case .sum, .hours: true
        default: false
        }
    }
}

enum HealthMetricCatalog {
    static let all: [HealthMetric] =
        sleep + recovery + day + workout + movement + body + surroundings

    static func metric(_ id: String) -> HealthMetric? { all.first { $0.id == id } }
    static func group(_ group: HealthMetricGroup) -> [HealthMetric] {
        all.filter { $0.group == group }
    }

    /// Sleep stages are a category: one reader builds nights, every field below reads them.
    static let sleepCategory = "SleepAnalysis"
    static let standCategory = "AppleStandHour"

    static let sleep: [HealthMetric] = [
        HealthMetric(
            "sleep.asleep", "Time asleep", .sleep, shows: "h", digits: 1, .night(.asleep),
            chart: .sleepStages,
            symbol: "bed.double.fill", every: 2, comparable: true,
            "Your main sleep of the night, from the app that recorded sleep stages. Naps are counted apart."
        ),
        HealthMetric(
            "sleep.deep", "Deep sleep", .sleep, shows: "h", digits: 1, .night(.deep), chart: .bars,
            symbol: "moon.zzz.fill", "Recorded by Apple Watch when it is worn to bed."),
        HealthMetric(
            "sleep.rem", "REM sleep", .sleep, shows: "h", digits: 1, .night(.rem), chart: .bars,
            symbol: "moon.stars.fill", "Recorded by Apple Watch when it is worn to bed."),
        HealthMetric(
            "sleep.core", "Core sleep", .sleep, shows: "h", digits: 1, .night(.core), chart: .bars,
            symbol: "moon.fill", "Recorded by Apple Watch when it is worn to bed."),
        HealthMetric(
            "sleep.awake", "Awake in the night", .sleep, shows: "min", .night(.awake), chart: .bars,
            symbol: "eye.fill", "Time awake between falling asleep and waking up."),
        HealthMetric(
            "sleep.bedtime", "Fell asleep", .sleep, shows: "time", .night(.bedtime),
            chart: .sleepTimes,
            symbol: "moon.haze.fill", "When your main sleep started."),
        HealthMetric(
            "sleep.wake", "Woke up", .sleep, shows: "time", .night(.wake), chart: .sleepTimes,
            symbol: "sunrise.fill", "When your main sleep ended."),
        HealthMetric(
            "sleep.respiratoryRate", "Breathing rate", .sleep, healthKit: "RespiratoryRate",
            unit: "count/min",
            shows: "breaths/min", digits: 1, .average, chart: .line, symbol: "lungs.fill", every: 3,
            comparable: true,
            "Apple Watch measures it while you sleep."),
        HealthMetric(
            "sleep.oxygen", "Blood oxygen", .sleep, healthKit: "OxygenSaturation", unit: "%",
            scale: 100,
            shows: "%", .average, chart: .line, symbol: "drop.fill", comparable: true,
            "Background readings, mostly at night. They need Blood Oxygen turned on."),
    ]

    static let recovery: [HealthMetric] = [
        HealthMetric(
            "heart.resting", "Resting heart rate", .recovery, shows: "bpm",
            .evidence(.restingHeartRate), chart: .line,
            symbol: "heart.fill", every: 2, comparable: true,
            "Apple Health estimates it from daytime wear."),
        HealthMetric(
            "heart.variability", "Heart rate variability", .recovery, shows: "ms",
            .evidence(.hrvSDNN), chart: .line,
            symbol: "waveform.path.ecg", every: 2, comparable: true,
            "Recorded as SDNN while the watch is worn."),
        HealthMetric(
            "heart.walking", "Walking heart rate", .recovery, healthKit: "WalkingHeartRateAverage",
            unit: "count/min",
            shows: "bpm", .average, chart: .line, symbol: "figure.walk.motion", every: 3,
            comparable: true,
            "Your average heart rate while walking during the day."),
        HealthMetric(
            "heart.range", "Heart rate", .recovery, healthKit: "HeartRate", unit: "count/min",
            shows: "bpm",
            .average, chart: .range, symbol: "heart.text.square.fill", every: 1,
            "Every reading of the day: the bar runs from the lowest to the highest, the mark is the average."
        ),
        HealthMetric(
            "heart.recovery", "Heart rate recovery", .recovery,
            healthKit: "HeartRateRecoveryOneMinute",
            unit: "count/min", shows: "bpm", .average, chart: .points,
            symbol: "arrow.down.heart.fill", comparable: true,
            "How much your heart rate drops in the first minute after a workout. Larger drops usually mean better fitness."
        ),
        HealthMetric(
            "heart.cardioFitness", "Cardio Fitness", .recovery, shows: "VO₂ max", digits: 1,
            .evidence(.vo2Max),
            chart: .points, symbol: "lungs.fill", every: 14,
            "Needs qualifying outdoor walks, runs or hikes."),
    ]

    static let day: [HealthMetric] = [
        HealthMetric(
            "day.steps", "Steps", .day, healthKit: "StepCount", unit: "count", shows: "steps", .sum,
            chart: .bars,
            symbol: "shoeprints.fill", every: 1, comparable: true,
            "iPhone and Apple Watch, counted once."),
        HealthMetric(
            "day.distance", "Walking and running distance", .day,
            healthKit: "DistanceWalkingRunning", unit: "km",
            shows: "km", digits: 1, .sum, chart: .bars,
            symbol: "point.topleft.down.to.point.bottomright.curvepath.fill",
            every: 1, "iPhone and Apple Watch, counted once."),
        HealthMetric(
            "day.activeEnergy", "Active calories", .day, healthKit: "ActiveEnergyBurned",
            unit: "kcal", shows: "kcal",
            .sum, chart: .bars, symbol: "flame.fill", every: 1, comparable: true,
            "Energy burned by moving, above what your body uses at rest."),
        HealthMetric(
            "day.restingEnergy", "Resting calories", .day, healthKit: "BasalEnergyBurned",
            unit: "kcal", shows: "kcal",
            .sum, chart: .bars, symbol: "flame", every: 1,
            "Energy your body uses at rest, estimated by Apple Watch."),
        HealthMetric(
            "day.exercise", "Exercise minutes", .day, healthKit: "AppleExerciseTime", unit: "min",
            shows: "min",
            .sum, chart: .bars, symbol: "figure.run", every: 1, comparable: true,
            "Minutes of brisk activity, the green ring on Apple Watch."),
        HealthMetric(
            "day.stand", "Stand hours", .day, shows: "h", .hours(category: standCategory),
            chart: .bars,
            symbol: "figure.stand", every: 1,
            "Hours with at least one minute standing and moving, the blue ring."),
        HealthMetric(
            "day.flights", "Flights climbed", .day, healthKit: "FlightsClimbed", unit: "count",
            shows: "flights",
            .sum, chart: .bars, symbol: "stairs", "About three meters of climbing each."),
    ]

    static let workout: [HealthMetric] = [
        HealthMetric(
            "workout.effort", "Workout effort", .workout, healthKit: "EstimatedWorkoutEffortScore",
            unit: "appleEffortScore", shows: "of 10", digits: 1, .average, chart: .points,
            symbol: "gauge.with.dots.needle.67percent",
            "Apple Watch's estimate of how hard a workout was, from 1 to 10."),
        HealthMetric(
            "workout.runningSpeed", "Running speed", .workout, healthKit: "RunningSpeed",
            unit: "km/hr",
            shows: "km/h", digits: 1, .average, chart: .points, symbol: "figure.run",
            "Average speed while running."),
        HealthMetric(
            "workout.runningPower", "Running power", .workout, healthKit: "RunningPower", unit: "W",
            shows: "W",
            .average, chart: .points, symbol: "bolt.fill",
            "Effort needed to keep your running speed."),
        HealthMetric(
            "workout.stride", "Running stride length", .workout, healthKit: "RunningStrideLength",
            unit: "m",
            shows: "m", digits: 2, .average, chart: .points, symbol: "ruler.fill",
            "Distance covered by one step while running."),
        HealthMetric(
            "workout.oscillation", "Vertical oscillation", .workout,
            healthKit: "RunningVerticalOscillation",
            unit: "cm", shows: "cm", digits: 1, .average, chart: .points,
            symbol: "arrow.up.and.down",
            "How much you bounce with each running step."),
        HealthMetric(
            "workout.contact", "Ground contact time", .workout,
            healthKit: "RunningGroundContactTime", unit: "ms",
            shows: "ms", .average, chart: .points, symbol: "shoeprints.fill",
            "How long each foot stays on the ground while running."),
        HealthMetric(
            "workout.cyclingDistance", "Cycling distance", .workout, healthKit: "DistanceCycling",
            unit: "km",
            shows: "km", digits: 1, .sum, chart: .bars, symbol: "bicycle", "From cycling workouts."),
        HealthMetric(
            "workout.cyclingSpeed", "Cycling speed", .workout, healthKit: "CyclingSpeed",
            unit: "km/hr",
            shows: "km/h", digits: 1, .average, chart: .points, symbol: "bicycle",
            "Needs a speed sensor or an outdoor ride."),
        HealthMetric(
            "workout.cyclingPower", "Cycling power", .workout, healthKit: "CyclingPower", unit: "W",
            shows: "W",
            .average, chart: .points, symbol: "bolt.fill",
            "Needs a power meter paired with Apple Watch."),
        HealthMetric(
            "workout.cadence", "Cycling cadence", .workout, healthKit: "CyclingCadence",
            unit: "count/min",
            shows: "rpm", .average, chart: .points, symbol: "arrow.triangle.2.circlepath",
            "Needs a cadence sensor."),
        HealthMetric(
            "workout.rowingDistance", "Rowing distance", .workout, healthKit: "DistanceRowing",
            unit: "km",
            shows: "km", digits: 1, .sum, chart: .bars, symbol: "figure.rower",
            "From rowing workouts."),
        HealthMetric(
            "workout.swimmingDistance", "Swimming distance", .workout,
            healthKit: "DistanceSwimming", unit: "m",
            shows: "m", .sum, chart: .bars, symbol: "figure.pool.swim", "From swimming workouts."),
        HealthMetric(
            "workout.strokes", "Swimming strokes", .workout, healthKit: "SwimmingStrokeCount",
            unit: "count",
            shows: "strokes", .sum, chart: .bars, symbol: "figure.pool.swim",
            "From swimming workouts."),
    ]

    static let movement: [HealthMetric] = [
        HealthMetric(
            "walk.speed", "Walking speed", .movement, healthKit: "WalkingSpeed", unit: "km/hr",
            shows: "km/h",
            digits: 1, .average, chart: .line, symbol: "figure.walk", comparable: true,
            "Measured by iPhone in your pocket while you walk on flat ground."),
        HealthMetric(
            "walk.step", "Step length", .movement, healthKit: "WalkingStepLength", unit: "cm",
            shows: "cm",
            .average, chart: .line, symbol: "ruler.fill", comparable: true,
            "Measured by iPhone while you walk."),
        HealthMetric(
            "walk.asymmetry", "Walking asymmetry", .movement,
            healthKit: "WalkingAsymmetryPercentage", unit: "%",
            scale: 100, shows: "%", digits: 1, .average, chart: .line,
            symbol: "arrow.left.and.right",
            "Share of steps where one side is faster or slower than the other."),
        HealthMetric(
            "walk.steadiness", "Walking steadiness", .movement, healthKit: "AppleWalkingSteadiness",
            unit: "%",
            scale: 100, shows: "%", .latest, chart: .points, symbol: "figure.walk.motion",
            "iPhone's estimate of your balance while walking, updated about once a week."),
        HealthMetric(
            "walk.stairsUp", "Stair speed up", .movement, healthKit: "StairAscentSpeed",
            unit: "m/s",
            shows: "m/s", digits: 2, .average, chart: .line, symbol: "figure.stairs",
            "Measured by iPhone on stairs."),
        HealthMetric(
            "walk.stairsDown", "Stair speed down", .movement, healthKit: "StairDescentSpeed",
            unit: "m/s",
            shows: "m/s", digits: 2, .average, chart: .line, symbol: "figure.stairs",
            "Measured by iPhone on stairs."),
    ]

    static let body: [HealthMetric] = [
        HealthMetric(
            "body.weight", "Weight from Health", .body, healthKit: "BodyMass", unit: "kg",
            shows: "kg", digits: 1,
            .latest, chart: .points, symbol: "scalemass.fill",
            "Saved in Apple Health by a scale or another app."),
        HealthMetric(
            "body.fat", "Body fat", .body, healthKit: "BodyFatPercentage", unit: "%", scale: 100,
            shows: "%",
            digits: 1, .latest, chart: .points, symbol: "percent",
            "Saved in Apple Health by a scale or another app."),
    ]

    static let surroundings: [HealthMetric] = [
        HealthMetric(
            "sound.environment", "Environmental sound", .surroundings,
            healthKit: "EnvironmentalAudioExposure",
            unit: "dBASPL", shows: "dB", .average, chart: .line, symbol: "ear.fill",
            "Average sound level around you, measured by Apple Watch."),
        HealthMetric(
            "sound.headphones", "Headphone level", .surroundings,
            healthKit: "HeadphoneAudioExposure",
            unit: "dBASPL", shows: "dB", .average, chart: .line, symbol: "headphones",
            "Average level while using headphones."),
        HealthMetric(
            "light.daylight", "Time in daylight", .surroundings, healthKit: "TimeInDaylight",
            unit: "min",
            shows: "min", .sum, chart: .bars, symbol: "sun.max.fill",
            "Measured by Apple Watch's light sensor."),
    ]
}
