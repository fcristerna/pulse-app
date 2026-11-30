import Foundation

enum DiaryEstimateCompleteness: String, CaseIterable, Sendable {
    case paired, bedtimeOnly, wakeOnly, neither
}

struct DiaryEnergyCount: Equatable, Sendable {
    let energy: Int
    let morningDays: [String]
    var count: Int { morningDays.count }
}

struct DiaryEstimateCount: Equatable, Sendable {
    let completeness: DiaryEstimateCompleteness
    let morningDays: [String]
    var count: Int { morningDays.count }
}

enum WeeklyDiarySummaryError: Error {
    case invalidWeek, inconsistentSnapshot
}

/// A read-only description of one diary snapshot. It does not query or revise the ledger.
struct WeeklyDiarySummary: Equatable, Sendable {
    let weekStart: String
    let weekEnd: String
    let throughDay: String
    let lastIncludedDay: String?
    let eligibleDays: [String]
    let missingDays: [String]
    let upcomingDays: [String]
    let records: [SleepEnergyRevision]
    let energyCounts: [DiaryEnergyCount]
    let estimateCounts: [DiaryEstimateCount]
    let snapshotAsOf: EvidenceInstant?
    let snapshotSequence: Int

    var recordedCount: Int { records.count }

    init(week: SleepEnergyWeek, throughDay: String) throws {
        _ = try SleepEnergyCalendar.day(throughDay)
        _ = try SleepEnergyCalendar.day(week.startDay)
        let dates = try (0..<7).map { try SleepEnergyCalendar.nextDay(week.startDay, adding: $0) }
        guard week.rows.map(\.morningDay) == dates else {
            throw WeeklyDiarySummaryError.invalidWeek
        }
        for row in week.rows {
            guard let record = row.record else { continue }
            guard record.entry.morningDay == row.morningDay,
                record.sequence <= week.asOfSequence, let asOf = week.asOf,
                record.recordedAt <= asOf
            else { throw WeeklyDiarySummaryError.inconsistentSnapshot }
        }

        weekStart = week.startDay
        weekEnd = dates[6]
        self.throughDay = throughDay
        let included = week.rows.filter { $0.morningDay <= throughDay }
        eligibleDays = included.map(\.morningDay)
        lastIncludedDay = eligibleDays.last
        missingDays = included.filter { $0.record == nil }.map(\.morningDay)
        upcomingDays = week.rows.filter { $0.morningDay > throughDay }.map(\.morningDay)
        records = included.compactMap(\.record)
        energyCounts = (1...5).map { value in
            DiaryEnergyCount(
                energy: value,
                morningDays: included.compactMap { row in
                    row.record?.entry.energy == value ? row.morningDay : nil
                })
        }
        estimateCounts = DiaryEstimateCompleteness.allCases.map { completeness in
            DiaryEstimateCount(
                completeness: completeness,
                morningDays: included.compactMap { row in
                    guard let entry = row.record?.entry else { return nil }
                    let kind: DiaryEstimateCompleteness
                    switch (entry.estimatedBedtime != nil, entry.estimatedWakeTime != nil) {
                    case (true, true): kind = .paired
                    case (true, false): kind = .bedtimeOnly
                    case (false, true): kind = .wakeOnly
                    case (false, false): kind = .neither
                    }
                    return kind == completeness ? row.morningDay : nil
                })
        }
        snapshotAsOf = week.asOf
        snapshotSequence = week.asOfSequence
    }
}
