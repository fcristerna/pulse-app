import Foundation

private struct BodyCheckFailure: Error {
    let message: String
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw BodyCheckFailure(message: message) }
}

@main
struct BodyProgressModelChecks {
    @MainActor
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let file = directory.appendingPathComponent("sample-body.sqlite")
        let key = "pulse.body.checks." + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let model = BodyProgressModel(file: file, seedExample: true, preferenceKey: key)
        try expect(
            !FileManager.default.fileExists(atPath: file.path),
            "Creating the model opened its database.")
        await model.load()
        try expect(
            model.records.count == 3 && model.error == nil,
            "The three sample readings did not load.")
        try expect(
            model.latest?.entry.measurementID == "sample-body-feb21",
            "The latest reading should follow measured time.")
        let expected = try Data(contentsOf: file)
        model.displayUnit = .lb
        let nativePound = model.records.first { $0.entry.measurementID == "sample-body-feb15" }
        try expect(
            nativePound.map { model.displayValue(for: $0) } == "181.4",
            "A display choice rounded the original unnecessarily.")
        try expect(
            try Data(contentsOf: file) == expected,
            "Changing the display unit modified measurement bytes.")

        let measured = model.referenceDate
        let id = "synthetic-model-new"
        let invalid = await model.save(
            measurementID: id, value: "0", unit: .kg, measuredAt: measured, prior: nil)
        try expect(
            !invalid && model.records.count == 3 && model.error != nil,
            "The view model accepted an invalid measurement.")
        model.clearError()
        for _ in 0..<2 {
            let success = await model.save(
                measurementID: id, value: "178.4", unit: .lb, measuredAt: measured, prior: nil)
            try expect(
                success && model.records.count == 4,
                "Retrying the exact form created an extra row or failed.")
        }
        guard let prior = model.latest else {
            throw BodyCheckFailure(message: "The saved measurement is unavailable.")
        }
        try expect(
            prior.revision == 1 && prior.entry.measurementID == id,
            "Retrying the form changed its first revision.")
        for _ in 0..<2 {
            let success = await model.save(
                measurementID: id, value: "178.2", unit: .lb, measuredAt: measured, prior: prior)
            try expect(
                success && model.records.count == 4 && model.latest?.revision == 2,
                "Retrying a correction appended a second revision.")
        }
        let stale = await model.save(
            measurementID: id, value: "178.3", unit: .lb, measuredAt: measured, prior: prior)
        try expect(
            !stale && model.latest?.entry.value == "178.2",
            "A stale correction overwrote the latest reading.")

        let reopened = BodyProgressModel(file: file, seedExample: true, preferenceKey: key)
        await reopened.load()
        try expect(
            reopened.records.count == 4 && reopened.latest?.revision == 2
                && reopened.displayUnit == .lb,
            "Reopen changed the measurement or lost its display preference.")
        guard let corrected = reopened.latest else {
            throw BodyCheckFailure(message: "The corrected measurement is missing.")
        }
        for _ in 0..<2 {
            let success = await reopened.void(corrected)
            try expect(
                success && reopened.records.count == 3,
                "Confirming removal twice changed the wrong active rows.")
        }
        let final = BodyProgressModel(file: file, seedExample: true, preferenceKey: key)
        await final.load()
        try expect(
            final.records.count == 3 && !final.records.contains { $0.entry.measurementID == id },
            "The removed reading returned after reopen.")
        let interrupted = BodyProgressModel(
            file: directory.appendingPathComponent("refresh-failure.sqlite"),
            seedExample: false, preferenceKey: key + ".refresh"
        ) {
            throw BodyCheckFailure(message: "Injected failure after commit.")
        }
        await interrupted.load()
        let acknowledged = await interrupted.save(
            measurementID: "refresh-save", value: "82", unit: .kg,
            measuredAt: measured, prior: nil)
        try expect(
            acknowledged && interrupted.needsReload && interrupted.records.isEmpty,
            "A post-commit refresh failure exposed stale data or lost the receipt.")
        interrupted.clearError()
        try expect(
            interrupted.error?.contains("Measurement saved") == true,
            "Opening another draft dismissed the refresh warning.")
        let unsafeRetry = await interrupted.save(
            measurementID: "blocked-save", value: "80", unit: .kg,
            measuredAt: measured, prior: nil)
        try expect(
            !unsafeRetry, "A new edit was accepted before the acknowledged state was reloaded.")
        await interrupted.load()
        try expect(
            !interrupted.needsReload
                && interrupted.records.map(\.entry.measurementID) == ["refresh-save"],
            "Reload did not recover the committed measurement exactly once.")
        let report =
            [
                "status": "PASS",
                "checks": [
                    "lazy-store", "display-preference-preserves-bytes",
                    "invalid-input-isolated", "replayed-record", "replayed-correction",
                    "stale-correction-rejected", "reopen-original-and-unit",
                    "removal-replay-and-reopen",
                    "acknowledged-save-survives-refresh-failure",
                ],
            ] as [String: Any]
        try FileHandle.standardOutput.write(
            contentsOf: JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                + Data([10]))
    }
}
