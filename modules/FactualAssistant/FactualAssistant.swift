import Foundation

public enum FactualAssistant {
    private static func folded(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(
            in: CharacterSet(charactersIn: "?!.¿¡"))
    }
    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        let expression = try! NSRegularExpression(pattern: pattern)
        guard
            let match = expression.firstMatch(
                in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
    private static func dates(_ text: String, reference: String) throws -> (String, String) {
        switch text {
        case "today", "hoy": return (reference, reference)
        case "yesterday", "ayer":
            let d = try AssistantCalendar.shifted(reference, -1); return (d, d)
        case "this week", "esta semana": return (try AssistantCalendar.monday(reference), reference)
        case "last week", "la semana pasada", "semana pasada":
            let first = try AssistantCalendar.shifted(AssistantCalendar.monday(reference), -7)
            return (first, try AssistantCalendar.shifted(first, 6))
        case "last 7 days", "ultimos 7 dias", "los ultimos 7 dias":
            return (try AssistantCalendar.shifted(reference, -6), reference)
        default:
            if let values = captures(
                #"^(?:from |de |del )?([0-9]{4}-[0-9]{2}-[0-9]{2}) (?:to|a|al) ([0-9]{4}-[0-9]{2}-[0-9]{2})$"#,
                text)
            {
                try AssistantCalendar.range(values[0], values[1], maximum: 31)
                return (values[0], values[1])
            }
            _ = try AssistantCalendar.day(text); return (text, text)
        }
    }
    public static func interpret(text original: String, referenceDay: String, timeZone: String)
        throws -> AssistantIntent
    {
        _ = try AssistantCalendar.day(referenceDay); _ = try AssistantCalendar.zone(timeZone)
        guard !original.isEmpty, original.utf8.count <= 512 else { return .clarify(.requestBound) }
        let text = folded(original)
        if captures(
            #"\b(delete|remove|erase|borrar|eliminar|publish|publicar|send|enviar|change|update|modify|cambia|corrige|ajusta)\b"#,
            text) != nil
        {
            return .unsupported("mutation_or_external_action")
        }
        if captures(
            #"\b(should|diagnose|diagnosis|disease|pain|recommend|debo|diagnostico|enfermedad|dolor|recomienda|consejo)\b"#,
            text) != nil
        {
            return .unsupported("advice_or_medical_inference")
        }
        if text.contains("/") && captures(#"[0-9]{1,2}/[0-9]{1,2}/[0-9]{2,4}"#, text) != nil {
            return .clarify(.ambiguousNumericDate)
        }
        let workoutWords =
            captures(#"\b(workouts?|training|entrenamientos?|sesiones)\b"#, text) != nil
        let energyWords = captures(#"\b(energy|energia)\b"#, text) != nil
        let weightWords = captures(#"\b(weight|peso)\b"#, text) != nil
        if [workoutWords, energyWords, weightWords].filter({ $0 }).count > 1 {
            return .clarify(.multipleSources)
        }
        if captures(#"\bweights\b"#, text) != nil { return .clarify(.ambiguousSource) }
        if let draft = captures(
            #"^(log|record|registrar|registra|anota) (weight|peso|energy|energia) ([0-9]+(?:[.,][0-9]+)?)(?: (kg|kilograms|kilogramos|lb|lbs|pounds|libras|g|grams|gramos))? (?:on |el )?(.+)$"#,
            text)
        {
            let spanish = ["registrar", "registra", "anota"].contains(draft[0])
            guard spanish == ["peso", "energia"].contains(draft[1]) else {
                return .clarify(.ambiguousLanguage)
            }
            var number = draft[2]
            if number.contains(",") {
                guard spanish, number.split(separator: ",").last!.count != 3 else {
                    return .clarify(.ambiguousNumber)
                }
                number = number.replacingOccurrences(of: ",", with: ".")
            }
            let range: (String, String)
            do { range = try dates(draft[4], reference: referenceDay) } catch {
                return .clarify(.explicitDateRequired)
            }
            guard range.0 == range.1 else { return .clarify(.singleDayRequired) }
            guard range.1 <= referenceDay else { return .clarify(.futureDraft) }
            let source: AssistantSource = weightWords ? .weight : .energy
            if source == .weight {
                guard !draft[3].isEmpty else { return .clarify(.weightUnitRequired) }
                guard ["kg", "kilograms", "kilogramos"].contains(draft[3]) else {
                    return .clarify(.weightUnitNotSupported)
                }
                do { try assistantDecimal(number) } catch { return .clarify(.invalidWeightValue) }
            } else {
                guard draft[3].isEmpty, let value = Int(number), (1...5).contains(value),
                    String(value) == number
                else { return .clarify(.energyRatingRequired) }
            }
            return .draft(
                AssistantDraftProposal(
                    source: source, day: range.0, timeZone: timeZone, value: number,
                    unit: source == .weight ? "kg" : "rating_1_to_5", originalText: original,
                    unresolvedFields: source == .weight
                        ? ["confirm_original_fact", "measurement_time"] : ["confirm_original_fact"])
            )
        }
        if captures(#"^(log|record|registrar|registra|anota)\b"#, text) != nil {
            return .clarify(.draftDetailsRequired)
        }
        guard
            let query = captures(
                #"^(?:please |por favor )?(?:(?:show|list|mostrar|muestra|ver) )?(workouts?|training|entrenamientos?|sesiones|energy|morning energy|energia|weight|peso) (?:on |for |el |del )?(.+)$"#,
                text)
        else {
            return .unsupported("unsupported_intent")
        }
        let source: AssistantSource = workoutWords ? .workouts : energyWords ? .energy : .weight
        do {
            let range = try dates(query[1], reference: referenceDay)
            guard range.1 <= referenceDay else { return .clarify(.futureRange) }
            return .retrieve(
                try AssistantQuery(
                    source: source, startDay: range.0, endDay: range.1, timeZone: timeZone))
        } catch { return .clarify(.explicitDateOrBoundedRangeRequired) }
    }

    public static func retrieve(_ query: AssistantQuery, from snapshot: AssistantSnapshot) throws
        -> AssistantAnswer
    {
        func answer(_ status: String, _ reason: String, _ records: [AssistantRecord] = [])
            -> AssistantAnswer
        {
            AssistantAnswer(status: status, reason: reason, query: query, records: records)
        }
        guard query.timeZone == snapshot.timeZone else {
            return answer("clarify", "snapshot_timezone_mismatch")
        }
        guard query.startDay >= snapshot.startDay, query.endDay <= snapshot.endDay else {
            return answer("unavailable", "outside_snapshot_scope")
        }
        guard
            query.endDay
                <= (try AssistantInstant(snapshot.capturedAtUTC).day(in: snapshot.timeZone))
        else { return answer("unavailable", "after_capture") }
        guard snapshot.available(query.source) else {
            return answer("unavailable", "source_unavailable")
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var versions: [Data: [Int: AssistantRecord]] = [:]
        for record in snapshot.records where record.source == query.source {
            let key = Data(record.sourceID.utf8)
            if let prior = versions[key]?[record.revision],
                try encoder.encode(prior) != encoder.encode(record)
            {
                throw AssistantError("source_revision_conflict")
            }
            versions[key, default: [:]][record.revision] = record
        }
        var found: [AssistantRecord] = []
        for history in versions.values {
            let ordered = history.values.sorted { $0.revision < $1.revision }
            var removed = false
            var previous: AssistantRecord?
            for record in ordered {
                if removed && !record.removed { throw AssistantError("source_resurrection") }
                if let previous {
                    guard
                        try AssistantInstant(previous.availableAtUTC)
                            <= AssistantInstant(record.availableAtUTC)
                    else {
                        throw AssistantError("revision_availability_conflict")
                    }
                    if query.source == .energy, previous.day != record.day {
                        throw AssistantError("diary_identity_conflict")
                    }
                }
                removed = removed || record.removed
                previous = record
            }
            if let latest = ordered.last, !latest.removed, latest.day >= query.startDay,
                latest.day <= query.endDay
            {
                found.append(latest)
            }
        }
        if query.source == .energy, Set(found.map(\.day)).count != found.count {
            return answer("clarify", "multiple_diary_entries")
        }
        guard found.count <= 64 else { return answer("unavailable", "result_bound") }
        found.sort { a, b in
            if a.day != b.day { return a.day < b.day }
            if a.sourceID.utf8.elementsEqual(b.sourceID.utf8) { return a.revision < b.revision }
            return a.sourceID.utf8.lexicographicallyPrecedes(b.sourceID.utf8)
        }
        return answer(
            found.isEmpty ? "empty" : "available",
            found.isEmpty ? "no_records_in_captured_range" : "dated_source_records", found)
    }
}
