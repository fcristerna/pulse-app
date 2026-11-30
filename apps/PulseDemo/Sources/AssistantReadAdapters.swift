import Foundation

/// Current saved app projections. This is not the research corpus's historical-as-of wire.
struct AssistantSavedField: Sendable { let label: String; let value: String }
struct AssistantSavedRecord: Sendable {
    let source: AssistantSource
    let sourceID: String
    let revision: Int
    let day: String
    let timeZone: String
    let title: String
    let fields: [AssistantSavedField]
    let notes: [String]
    let recordedUpdateUTC: String?
}
enum AssistantReadState: Sendable { case available, empty, unavailable }
struct AssistantSourceRead: Sendable {
    let query: AssistantQuery
    let state: AssistantReadState
    let records: [AssistantSavedRecord]
    let explanation: String?
    let observedAtUTC: String?

    static func unavailable(_ query: AssistantQuery, _ reason: String) -> Self {
        Self(
            query: query, state: .unavailable, records: [], explanation: reason, observedAtUTC: nil)
    }
    static func complete(
        _ query: AssistantQuery, records: [AssistantSavedRecord], observedAtUTC: String?
    ) throws -> Self {
        guard records.count <= 64 else {
            throw WorkoutError(
                "assistant-result-bound", "Narrow the dates to retrieve a complete result.")
        }
        var identities = Set<Data>()
        for row in records {
            guard row.source == query.source, row.day >= query.startDay, row.day <= query.endDay,
                row.timeZone == query.timeZone, row.revision > 0,
                identities.insert(Data(row.sourceID.utf8)).inserted
            else {
                throw WorkoutError(
                    "assistant-source-invalid", "The saved source references could not be verified."
                )
            }
        }
        let ordered = records.sorted { a, b in
            if a.day != b.day { return a.day < b.day }
            return a.sourceID.utf8.lexicographicallyPrecedes(b.sourceID.utf8)
        }
        return Self(
            query: query, state: records.isEmpty ? .empty : .available, records: ordered,
            explanation: nil, observedAtUTC: observedAtUTC)
    }
}

@MainActor
struct AssistantReadPort {
    let referenceDay: String
    let timeZone: String
    let read: @MainActor (AssistantQuery) async -> AssistantSourceRead

    static func sample(
        workout: WorkoutLogModel, diary: SleepEnergyLogModel, body: BodyProgressModel
    ) -> Self {
        Self(
            referenceDay: diary.currentDay, timeZone: diary.timeZone,
            read: { query in
                do {
                    let records: [AssistantSavedRecord]
                    let observed: String?
                    switch query.source {
                    case .workouts:
                        guard !workout.isSaving, !workout.isImporting,
                            !workout.isRefreshingEvidence,
                            !workout.isPlanning, workout.log != nil, workout.loadError == nil
                        else {
                            return .unavailable(
                                query,
                                "Open the workout log and reload it before asking about saved workouts."
                            )
                        }
                        let last = try SleepEnergyCalendar.nextDay(query.startDay, adding: 6)
                        guard query.endDay <= last else {
                            return .unavailable(
                                query,
                                "The current workout reader supports seven dates at a time. Narrow this range."
                            )
                        }
                        let window = try WeeklyReviewWindow(
                            startDay: query.startDay, throughDay: query.endDay,
                            timeZone: query.timeZone)
                        let source = try await workout.reviewTraining(window)
                        var values: [AssistantSavedRecord] = []
                        for record in source.workouts {
                            let entry = record.entry
                            if entry.sourceRemoved && entry.revision.phase == .review { continue }
                            let instant = try EvidenceInstant(
                                String(entry.revision.startedAt.prefix(19)) + "Z")
                            let day = SleepEnergyCalendar.dayString(
                                instant.date, zone: try SleepEnergyCalendar.zone(query.timeZone))
                            guard day >= query.startDay, day <= query.endDay else { continue }
                            var fields = [
                                AssistantSavedField(
                                    label: "Activity",
                                    value: PulseFormat.activity(entry.revision.activity)),
                                AssistantSavedField(
                                    label: "Status",
                                    value: entry.revision.phase == .saved
                                        ? "Recorded" : "Awaiting confirmation"),
                                AssistantSavedField(
                                    label: "Started (stored UTC)", value: entry.revision.startedAt),
                                AssistantSavedField(
                                    label: "Source", value: PulseFormat.source(entry)),
                            ]
                            if entry.sourceRemoved {
                                fields.append(
                                    .init(label: "Duration", value: "Source timing removed"))
                            } else if let exact = entry.evidenceTiming?.durationSeconds {
                                fields.append(
                                    .init(label: "Recorded active duration", value: exact + " s"))
                            } else if let minutes = entry.revision.durationMinutes {
                                fields.append(
                                    .init(
                                        label: "Recorded duration",
                                        value: NSDecimalNumber(decimal: Decimal(minutes) * 60)
                                            .stringValue + " s"))
                            } else {
                                fields.append(.init(label: "Duration", value: "Not recorded"))
                            }
                            if let feeling = entry.revision.feeling {
                                fields.append(
                                    .init(
                                        label: "Reported effort",
                                        value: feeling.rawValue.capitalized))
                            }
                            values.append(
                                AssistantSavedRecord(
                                    source: .workouts, sourceID: entry.id,
                                    revision: entry.revision.version,
                                    day: day, timeZone: query.timeZone,
                                    title: PulseFormat.activity(entry.revision.activity),
                                    fields: fields,
                                    notes: entry.revision.exercises.map(\.name),
                                    recordedUpdateUTC: nil))
                        }
                        records = values
                        observed = source.capturedAt
                    case .energy:
                        guard !diary.isSaving, !diary.isLoading, diary.error == nil else {
                            return .unavailable(
                                query,
                                "Open Sleep & Energy and reload it before asking about check-ins.")
                        }
                        let source = try await diary.reviewWeek()
                        let last = try SleepEnergyCalendar.nextDay(source.startDay, adding: 6)
                        guard query.startDay >= source.startDay, query.endDay <= last else {
                            return .unavailable(
                                query,
                                "This diary reader covers the sample week only. Choose dates in that week."
                            )
                        }
                        var values: [AssistantSavedRecord] = []
                        for row in source.rows
                        where row.morningDay >= query.startDay && row.morningDay <= query.endDay {
                            guard let record = row.record else { continue }
                            guard record.entry.timeZone == query.timeZone else {
                                return .unavailable(
                                    query, "The diary's stored timezone differs from this question."
                                )
                            }
                            var fields = [
                                AssistantSavedField(
                                    label: "Reported energy", value: "\(record.entry.energy) / 5"),
                                AssistantSavedField(
                                    label: "Diary sequence", value: String(record.sequence)),
                            ]
                            fields.append(
                                .init(
                                    label: "Bedtime estimate",
                                    value: record.entry.estimatedBedtime ?? "Not recorded"))
                            fields.append(
                                .init(
                                    label: "Wake estimate",
                                    value: record.entry.estimatedWakeTime ?? "Not recorded"))
                            values.append(
                                AssistantSavedRecord(
                                    source: .energy, sourceID: row.morningDay,
                                    revision: record.revision,
                                    day: row.morningDay, timeZone: record.entry.timeZone,
                                    title: "Morning energy",
                                    fields: fields, notes: [],
                                    recordedUpdateUTC: record.recordedAt.canonical))
                        }
                        records = values
                        observed = try EvidenceInstant(date: Date()).canonical
                    case .weight:
                        let source = try await body.assistantSnapshot(
                            fromDay: query.startDay, throughDay: query.endDay)
                        var values: [AssistantSavedRecord] = []
                        for record in source.records {
                            guard !record.isVoided, record.entry.timeZone == query.timeZone else {
                                return .unavailable(
                                    query,
                                    "The measurement scope or timezone could not be verified.")
                            }
                            var fields = [
                                AssistantSavedField(
                                    label: "Entered weight",
                                    value: record.entry.value + " " + record.entry.unit.rawValue),
                                AssistantSavedField(
                                    label: "Measured at (stored)", value: record.entry.measuredAt),
                            ]
                            if record.entry.unit != .kg {
                                fields.append(
                                    .init(
                                        label: "Exact kg conversion",
                                        value: record.entry.kilograms + " kg"))
                            }
                            if let resolution = record.entry.resolution {
                                fields.append(
                                    .init(
                                        label: "Entered resolution",
                                        value: resolution + " " + record.entry.unit.rawValue))
                            }
                            if let device = record.entry.device {
                                fields.append(.init(label: "Scale / device", value: device))
                            }
                            values.append(
                                AssistantSavedRecord(
                                    source: .weight, sourceID: record.entry.measurementID,
                                    revision: record.revision,
                                    day: record.entry.measuredDay, timeZone: record.entry.timeZone,
                                    title: "Recorded weigh-in", fields: fields,
                                    notes: record.entry.context.map { [$0] } ?? [],
                                    recordedUpdateUTC: record.recordedAt.canonical))
                        }
                        records = values
                        observed = try EvidenceInstant(date: Date()).canonical
                    }
                    return try .complete(query, records: records, observedAtUTC: observed)
                } catch let error as WorkoutError where error.code == "body-weight-file-absent" {
                    return .unavailable(
                        query,
                        "No saved weight file exists yet. Open Body Progress to enter or initialize the separate sample source."
                    )
                } catch {
                    return .unavailable(
                        query,
                        "This saved source could not provide a complete read. Open its section, reload and try again."
                    )
                }
            })
    }
}
