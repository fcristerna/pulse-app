import Foundation

private struct ReviewFailure: Error { let message: String }
private func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
    guard value() else { throw ReviewFailure(message: message) }
}

private func record(
    _ day: String, energy: Int, sequence: Int, revision: Int = 1,
    bedtime: String? = nil, wake: String? = nil,
    accepted: String = "2035-02-22T23:59:59-07:00"
) throws -> SleepEnergyRevision {
    SleepEnergyRevision(
        entry: try SleepEnergyEntry(
            morningDay: day, timeZone: "America/Mazatlan", energy: energy,
            estimatedBedtime: bedtime, estimatedWakeTime: wake), revision: revision,
        sequence: sequence,
        recordedAt: try EvidenceInstant(accepted), actionID: "generated.review.\(day).\(revision)",
        kind: revision == 1 ? .record : .correct)
}

private func week(
    _ records: [SleepEnergyRevision], cutoff: String? = "2035-02-22T23:59:59-07:00",
    sequence: Int? = nil
) throws -> SleepEnergyWeek {
    let byDay = Dictionary(uniqueKeysWithValues: records.map { ($0.entry.morningDay, $0) })
    let rows = try (0..<7).map { index in
        let day = try SleepEnergyCalendar.nextDay("2035-02-19", adding: index)
        return SleepEnergyDay(morningDay: day, record: byDay[day])
    }
    return SleepEnergyWeek(
        startDay: "2035-02-19", rows: rows, asOf: try cutoff.map(EvidenceInstant.init),
        asOfSequence: sequence ?? records.map(\.sequence).max() ?? 0)
}

@main struct WeeklyDiarySummaryChecks {
    static func main() throws {
        var groups: [String] = []
        let monday = try record(
            "2035-02-19", energy: 3, sequence: 1,
            bedtime: "2035-02-18T22:45:00-07:00", wake: "2035-02-19T06:50:00-07:00")
        let wednesday = try record(
            "2035-02-21", energy: 2, sequence: 2, wake: "2035-02-21T07:05:00-07:00")
        let initialWeek = try week([monday, wednesday])
        let initial = try WeeklyDiarySummary(week: initialWeek, throughDay: "2035-02-22")
        try expect(
            initial.recordedCount == 2 && initial.eligibleDays.count == 4,
            "Partial-week denominator changed")
        try expect(
            initial.missingDays == ["2035-02-20", "2035-02-22"] && initial.upcomingDays.count == 3,
            "Missing and upcoming mornings were merged")
        try expect(
            initial.energyCounts.map(\.count) == [0, 1, 1, 0, 0],
            "Observed energy distribution changed")
        try expect(
            initial.estimateCounts.map(\.count) == [1, 0, 1, 0], "Estimate completeness changed")
        groups.append("seeded-partial-week")

        let thursday = try record("2035-02-22", energy: 4, sequence: 3)
        let energyOnly = try WeeklyDiarySummary(
            week: week([monday, wednesday, thursday]), throughDay: "2035-02-22")
        try expect(
            energyOnly.recordedCount == 3 && energyOnly.missingDays == ["2035-02-20"],
            "Energy-only check-in did not add one morning")
        try expect(
            energyOnly.estimateCounts.map(\.count) == [1, 0, 1, 1],
            "Blank endpoints became an estimated pair")
        groups.append("energy-only-remains-unestimated")

        let corrected = try record("2035-02-22", energy: 1, sequence: 4, revision: 2)
        let revised = try WeeklyDiarySummary(
            week: week([monday, wednesday, corrected]), throughDay: "2035-02-22")
        try expect(
            revised.recordedCount == 3 && revised.energyCounts.map(\.count) == [1, 1, 1, 0, 0],
            "A correction counted two versions of one morning")
        try expect(revised.records.last?.revision == 2, "The current version was not used")
        groups.append("correction-replaces-distribution")

        let empty = try WeeklyDiarySummary(week: week([], cutoff: nil), throughDay: "2035-02-22")
        try expect(
            empty.recordedCount == 0 && empty.missingDays.count == 4
                && empty.upcomingDays.count == 3,
            "An empty diary erased the dated opportunities")
        try expect(
            empty.energyCounts.allSatisfy { $0.count == 0 }
                && empty.estimateCounts.allSatisfy { $0.count == 0 },
            "An empty diary invented values")
        groups.append("empty-week-has-gaps")

        let before = try WeeklyDiarySummary(week: initialWeek, throughDay: "2035-02-18")
        try expect(
            before.eligibleDays.isEmpty && before.recordedCount == 0
                && before.upcomingDays.count == 7,
            "Future reports escaped the morning horizon")
        let after = try WeeklyDiarySummary(week: initialWeek, throughDay: "2035-03-01")
        try expect(
            after.eligibleDays.count == 7 && after.lastIncludedDay == "2035-02-25"
                && after.upcomingDays.isEmpty,
            "The review extended beyond the week")
        groups.append("horizon-boundaries")

        let tuesday = try record(
            "2035-02-20", energy: 5, sequence: 4, bedtime: "2035-02-19T23:10:00-07:00")
        let complete = try WeeklyDiarySummary(
            week: week([monday, tuesday, wednesday, thursday]), throughDay: "2035-02-22")
        try expect(
            complete.estimateCounts.map(\.count) == [1, 1, 1, 1],
            "The four endpoint states are not independent")
        try expect(
            complete.energyCounts.reduce(0) { $0 + $1.count } == complete.recordedCount,
            "Energy categories do not partition recorded mornings")
        try expect(
            complete.estimateCounts.reduce(0) { $0 + $1.count } == complete.recordedCount,
            "Estimate categories count unreported mornings")
        groups.append("completeness-partitions-recorded-only")

        let frozen = try week([monday, wednesday, thursday], sequence: 3)
        let originalCopy = frozen
        _ = try WeeklyDiarySummary(week: frozen, throughDay: "2035-02-22")
        try expect(
            frozen == originalCopy && frozen.rows.last?.record == nil,
            "The read model mutated its input")
        try expect(
            revised.snapshotSequence == 4 && revised.snapshotAsOf == initial.snapshotAsOf,
            "Snapshot cutoff metadata was not retained separately")
        let frozenSummary = try WeeklyDiarySummary(week: frozen, throughDay: "2035-02-22")
        try expect(
            frozenSummary.energyCounts.map(\.count) == [0, 1, 1, 1, 0],
            "A newer correction changed a supplied older snapshot")
        groups.append("snapshot-preserved-and-independent")

        let malformed = SleepEnergyWeek(
            startDay: initialWeek.startDay, rows: Array(initialWeek.rows.dropLast()),
            asOf: initialWeek.asOf, asOfSequence: initialWeek.asOfSequence)
        do {
            _ = try WeeklyDiarySummary(week: malformed, throughDay: "2035-02-22");
            throw ReviewFailure(message: "An incomplete week was accepted")
        } catch is WeeklyDiarySummaryError {}
        let wrongCutoff = try week([monday], cutoff: "2035-02-21T00:00:00-07:00")
        do {
            _ = try WeeklyDiarySummary(week: wrongCutoff, throughDay: "2035-02-22");
            throw ReviewFailure(message: "A record beyond the snapshot cutoff was accepted")
        } catch is WeeklyDiarySummaryError {}
        groups.append("inconsistent-projections-fail-closed")

        let output: [String: Any] = [
            "status": "PASS", "groups": groups, "group_count": groups.count,
            "scope": "generated in-memory diary only",
        ]
        let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
    }
}
