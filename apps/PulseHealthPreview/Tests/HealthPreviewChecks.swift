import Foundation

private actor Reader: HealthPreviewReading {
    enum Call: Equatable {
        case authorization(HealthPreviewFamily)
        case samples(HealthPreviewFamily, HealthPreviewWindow, Int)
    }
    private(set) var calls: [Call] = []
    var rows: [HealthPreviewSample]
    var denyRequest: Bool
    var failRead: Bool

    init(_ rows: [HealthPreviewSample] = [], denyRequest: Bool = false, failRead: Bool = false) {
        self.rows = rows
        self.denyRequest = denyRequest
        self.failRead = failRead
    }

    func requestReadAccess(for family: HealthPreviewFamily) async throws {
        calls.append(.authorization(family))
        if denyRequest { throw HealthPreviewError.sourceUnavailable }
    }

    func samples(for family: HealthPreviewFamily, in window: HealthPreviewWindow, limit: Int)
        async throws
        -> [HealthPreviewSample]
    {
        calls.append(.samples(family, window, limit))
        if failRead { throw HealthPreviewError.sourceUnavailable }
        return rows
    }
}

private struct Failure: Error { let check: String }

private func check(_ result: Bool, _ name: String) throws {
    guard result else { throw Failure(check: name) }
}

@MainActor
private func expect(_ expected: HealthPreviewError, from action: @MainActor () async throws -> Void)
    async throws
{
    do {
        try await action()
        throw Failure(check: "missing \(expected)")
    } catch let actual as HealthPreviewError {
        try check(actual == expected, "expected \(expected), received \(actual)")
    }
}

@main
struct HealthPreviewChecks {
    static func main() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let window = try HealthPreviewWindow(start: start, end: start.addingTimeInterval(60))
        let family = HealthPreviewFamily.cardioFitness
        let key = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        func sample(
            _ amount: Double, _ offset: Double, family: HealthPreviewFamily = .cardioFitness,
            id: UUID? = nil, origin: String = "Generated source"
        ) -> HealthPreviewSample {
            let time = start.addingTimeInterval(offset)
            return HealthPreviewSample(
                id: id ?? key, family: family, start: time, end: time,
                value: .quantity(amount), sourceName: origin, creationZone: nil)
        }

        try await expect(.invalidWindow) {
            _ = try HealthPreviewWindow(start: start, end: start)
        }
        try await expect(.invalidWindow) {
            _ = try HealthPreviewWindow(
                start: start, end: start.addingTimeInterval(HealthPreviewWindow.maximumDuration + 1)
            )
        }
        try await expect(.invalidWindow) {
            _ = try HealthPreviewWindow(
                start: .init(timeIntervalSinceReferenceDate: .infinity), end: start)
        }
        let empty = Reader()
        let noRecords = try await HealthPreviewService(reader: empty).read(family, in: window)
        try check(
            noRecords.outcome == .noReadableRecords, "empty read does not establish authorization")
        try check(
            await empty.calls == [
                .authorization(family), .samples(family, window, HealthPreviewService.capacity + 1),
            ],
            "one selected authorization before bounded read")

        let original = sample(42.125, 0)
        let later = sample(
            43.3, 59.999, id: UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let repeated = HealthPreviewService(reader: Reader([original, later, original]))
        let report = try await repeated.read(family, in: window)
        let reread = try await repeated.read(family, in: window)
        try check(
            report.outcome == .readable([later, original]) && report == reread,
            "stable source UUID, values, order and duplicate collapse")
        for invalid in [
            sample(1, 60), sample(1, -0.1), sample(.nan, 1),
            sample(-1, 1), sample(1, 1, family: .heartRate), sample(1, 1, origin: " "),
        ] {
            try await expect(.invalidSample) {
                _ = try await HealthPreviewService(reader: Reader([invalid])).read(
                    family, in: window)
            }
        }
        try await expect(.conflictingIdentity) {
            _ = try await HealthPreviewService(reader: Reader([original, sample(42, 0)])).read(
                family, in: window)
        }
        try await expect(.resultBound) {
            _ = try await HealthPreviewService(
                reader: Reader(Array(repeating: original, count: 201))
            ).read(family, in: window)
        }
        let unavailable = Reader(denyRequest: true)
        try await expect(.sourceUnavailable) {
            _ = try await HealthPreviewService(reader: unavailable).read(family, in: window)
        }
        try check(
            await unavailable.calls == [.authorization(family)], "failed request does not run read")
        try await expect(.sourceUnavailable) {
            _ = try await HealthPreviewService(reader: Reader(failRead: true)).read(
                family, in: window)
        }

        let end = start.addingTimeInterval(100)
        let workout = HealthPreviewSample(
            id: key, family: .workouts, start: start, end: end,
            value: .workout(.stairStepper, sourceDuration: 80.0625),
            sourceName: "Generated workout",
            creationZone: "America/Mazatlan")
        let workoutReport = try await HealthPreviewService(reader: Reader([workout])).read(
            .workouts, in: window)
        try check(
            workoutReport.outcome == .readable([workout]),
            "sample start window and separate exact timing")
        let cancelledReader = Reader([original])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HealthPreviewService(reader: cancelledReader).read(family, in: window)
        }
        do {
            _ = try await cancelled.value
            throw Failure(check: "missing cancellation")
        } catch is CancellationError {}
        try check(await cancelledReader.calls.isEmpty, "cancelled work requests no permission")
        print(
            "PASS: generated read scopes, empty, bounds, identity, availability, cancellation, workout timing"
        )
    }
}
