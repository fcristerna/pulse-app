import Foundation
import SwiftUI

@main
struct PulseDemoApp: App {
    @StateObject private var model: WorkoutLogModel
    @StateObject private var diary: SleepEnergyLogModel
    @StateObject private var pilot: PilotRehearsalModel
    @StateObject private var weeklyReview: WeeklyReviewModel
    @StateObject private var bodyProgress: BodyProgressModel
    @StateObject private var meals: MealJournalModel
    @StateObject private var habits: HabitJournalModel
    @StateObject private var assistant: FactualAssistantModel
    @StateObject private var availability: ManualAvailabilityModel

    init() {
        let model = Self.makeModel()
        let diary = Self.makeDiary()
        _model = StateObject(wrappedValue: model)
        _diary = StateObject(wrappedValue: diary)
        _pilot = StateObject(wrappedValue: Self.makePilot())
        _weeklyReview = StateObject(
            wrappedValue: WeeklyReviewModel(
                workout: model, diary: diary,
                showUnavailableDiary: Self.testUnavailableDiary))
        let bodyProgress = Self.makeBodyProgress()
        _bodyProgress = StateObject(wrappedValue: bodyProgress)
        _assistant = StateObject(
            wrappedValue: FactualAssistantModel(
                port: .sample(
                    workout: model, diary: diary, body: bodyProgress
                )))
        _meals = StateObject(wrappedValue: Self.makeMeals())
        _habits = StateObject(wrappedValue: Self.makeHabits())
        _availability = StateObject(wrappedValue: Self.makeAvailability())
    }

    var body: some Scene {
        WindowGroup {
            content
                .environment(\.locale, Locale(identifier: "en_US"))
                .preferredColorScheme(previewAppearance)
                .task { await model.load() }
                .task { await diary.load() }
        }
    }

    @ViewBuilder private var content: some View {
        let root = WorkoutLogView(
            model: model, diaryModel: diary, pilotModel: pilot,
            weeklyReviewModel: weeklyReview, bodyProgressModel: bodyProgress,
            mealJournalModel: meals, habitJournalModel: habits, assistantModel: assistant,
            photoRoot: Self.photoRoot, availabilityModel: availability)
        #if DEBUG
            if CommandLine.arguments.contains("--ui-test-accessibility-text") {
                root.dynamicTypeSize(.accessibility5)
            } else {
                root
            }
        #else
            root
        #endif
    }

    private var previewAppearance: ColorScheme? {
        #if DEBUG
            if CommandLine.arguments.contains("--ui-test-dark") { return .dark }
        #endif
        return nil
    }

    private static func makeModel() -> WorkoutLogModel {
        if let file = testStore(suffix: "sqlite") {
            return WorkoutLogModel(
                file: file,
                includeSeedWorkouts: !CommandLine.arguments.contains("--ui-test-empty-log"),
                includeWeeklyReviewFixture: CommandLine.arguments.contains(
                    "--ui-test-weekly-fixture"))
        }
        return WorkoutLogModel()
    }

    private static func makeDiary() -> SleepEnergyLogModel {
        if let file = testStore(suffix: "sleep.sqlite") {
            return SleepEnergyLogModel(
                file: file,
                seedExample: !CommandLine.arguments.contains("--ui-test-empty-diary"))
        }
        return SleepEnergyLogModel()
    }

    private static func makePilot() -> PilotRehearsalModel {
        if let file = testStore(suffix: "pilot") {
            return PilotRehearsalModel(directory: file, keyAccount: file.lastPathComponent)
        }
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?
        .appending(path: "PulsePrivatePilotRehearsal", directoryHint: .isDirectory)
        return PilotRehearsalModel(directory: directory, keyAccount: "rehearsal")
    }

    private static func makeBodyProgress() -> BodyProgressModel {
        let preference = "pulse.demo.body-display-unit.v1"
        if let file = testStore(suffix: "body.sqlite") {
            return BodyProgressModel(
                file: file, seedExample: !CommandLine.arguments.contains("--ui-test-empty-body"),
                preferenceKey: preference + "." + file.lastPathComponent)
        }
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appending(path: "PulseBodyProgress", directoryHint: .isDirectory)
            .appending(path: "sample-weigh-ins.sqlite", directoryHint: .notDirectory)
        return BodyProgressModel(file: file, seedExample: true, preferenceKey: preference)
    }

    private static func makeMeals() -> MealJournalModel {
        if let file = testStore(suffix: "meals.sqlite") {
            return MealJournalModel(
                file: file, seedExample: !CommandLine.arguments.contains("--ui-test-empty-meals"))
        }
        let file = URL.applicationSupportDirectory
            .appending(path: "PulseMealJournal", directoryHint: .isDirectory)
            .appending(path: "sample-meals.sqlite", directoryHint: .notDirectory)
        return MealJournalModel(file: file, seedExample: true)
    }

    private static var photoRoot: URL {
        testStore(suffix: "photos")
            ?? URL.applicationSupportDirectory
            .appending(path: "PulsePhotoSamples", directoryHint: .isDirectory)
    }

    private static func makeAvailability() -> ManualAvailabilityModel {
        let file =
            testStore(suffix: "availability.sqlite")
            ?? URL.applicationSupportDirectory
            .appending(path: "PulseManualAvailability", directoryHint: .isDirectory)
            .appending(path: "sample-availability.sqlite", directoryHint: .notDirectory)
        let clock: @Sendable () throws -> String = { TrainingPlanner.utcTimestamp(Date()) }
        #if DEBUG
            if CommandLine.arguments.contains("--ui-test-availability-ack-loss"),
                let testID = testRunID
            {
                let repository = ManualAvailabilityRepository(file: file, profileID: "pulse-demo")
                return ManualAvailabilityModel(
                    repository: DurableAvailabilityAckLossPort(
                        base: repository, syntheticTestRunID: testID),
                    actionPrefix: "pulse-demo.availability", clock: clock)
            }
        #endif
        return ManualAvailabilityModel(file: file, profileID: "pulse-demo", clock: clock)
    }

    private static func makeHabits() -> HabitJournalModel {
        if let file = testStore(suffix: "habits.sqlite") {
            return HabitJournalModel(
                file: file, seedExample: !CommandLine.arguments.contains("--ui-test-empty-habits"))
        }
        let file = URL.applicationSupportDirectory
            .appending(path: "PulseHabitJournal", directoryHint: .isDirectory)
            .appending(path: "sample-habits.sqlite", directoryHint: .notDirectory)
        return HabitJournalModel(file: file, seedExample: true)
    }

    private static var testUnavailableDiary: Bool {
        #if DEBUG
            return testStore(suffix: "sleep.sqlite") != nil
                && CommandLine.arguments.contains("--ui-test-weekly-diary-unavailable")
        #else
            return false
        #endif
    }

    private static func testStore(suffix: String) -> URL? {
        #if DEBUG
            // A simulator test can reuse its own files across app relaunches.
            if let id = testRunID {
                return URL.applicationSupportDirectory
                    .appending(path: "PulseDemoUITests", directoryHint: .isDirectory)
                    .appending(path: "\(id.uuidString).\(suffix)")
            }
        #endif
        return nil
    }

    #if DEBUG
        private static var testRunID: UUID? {
            let arguments = CommandLine.arguments
            guard let index = arguments.firstIndex(of: "--ui-test-store"),
                arguments.indices.contains(index + 1)
            else { return nil }
            return UUID(uuidString: arguments[index + 1])
        }
    #endif
}
