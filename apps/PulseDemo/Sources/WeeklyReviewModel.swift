import Combine
import Foundation

@MainActor
final class WeeklyReviewModel: ObservableObject {
    @Published private(set) var snapshot: WeeklyReviewSnapshot?
    @Published private(set) var highlights: [WeeklyHighlight] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let workout: WorkoutLogModel
    private let diary: SleepEnergyLogModel
    private let showUnavailableDiary: Bool

    init(workout: WorkoutLogModel, diary: SleepEnergyLogModel, showUnavailableDiary: Bool = false) {
        self.workout = workout
        self.diary = diary
        self.showUnavailableDiary = showUnavailableDiary
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        snapshot = nil
        highlights = []
        defer { isLoading = false }
        do {
            let window = try WeeklyReviewWindow(
                startDay: diary.weekStart, throughDay: diary.currentDay,
                timeZone: diary.timeZone)
            async let training = readTraining(window)
            async let morningDiary = readDiary()
            let report = try await WeeklyReview.build(
                window: window, training: training, diary: morningDiary)
            snapshot = report
            do {
                highlights = try WeeklyHighlightPolicy.select(report.highlightCandidates())
            } catch {
                self.error = "The weekly facts are available. Pulse could not select follow-ups."
            }
        } catch {
            self.error =
                "Pulse could not verify this weekly review. Reload its sources to try again."
        }
    }

    private func readTraining(_ window: WeeklyReviewWindow) async -> WeeklyReviewTrainingInput? {
        try? await workout.reviewTraining(window)
    }

    private func readDiary() async -> SleepEnergyWeek? {
        guard !showUnavailableDiary else { return nil }
        return try? await diary.reviewWeek()
    }
}
