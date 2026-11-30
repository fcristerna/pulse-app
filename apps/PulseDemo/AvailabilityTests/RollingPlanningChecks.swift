import Foundation

private struct RollingCheckFailure: Error { let message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw RollingCheckFailure(message: message) }
}
private func reject(_ code: String? = nil, _ body: () throws -> Void) throws {
    do { try body() } catch let error as TrainingPlannerError {
        try check(
            code == nil || error.code == code,
            "Expected \(code ?? "an error"), received \(error.code)")
        return
    }
    throw RollingCheckFailure(message: "Expected a domain rejection")
}
private func instant(_ text: String) throws -> EvidenceInstant { try EvidenceInstant(text) }
private func window(
    _ id: String = "manual", _ start: String = "2035-02-19T09:00",
    _ end: String = "2035-02-19T14:00",
    kinds: [TrainingKind] = [.walk], revision: Int = 1
) throws -> ConfirmedTrainingWindow {
    try .local(
        id: id, revision: revision, start: start, end: end, timeZone: "America/Mazatlan",
        kinds: kinds)
}
private func localBounds(
    _ intervals: [NormalizedPlanningInterval], zone: String = "America/Mazatlan"
) throws -> [String] {
    try intervals.map {
        try TrainingPlanner.localTimestamp($0.start.date, timeZone: zone) + "/"
            + TrainingPlanner.localTimestamp($0.end.date, timeZone: zone)
    }
}
private func nonoverlapping(_ intervals: [NormalizedPlanningInterval]) -> Bool {
    zip(intervals, intervals.dropFirst()).allSatisfy { $0.end <= $1.start }
}

@main struct RollingPlanningChecks {
    static func main() throws {
        var groups: [String] = []
        let monday = try instant("2035-02-19T08:00:00-07:00")
        let week = try RollingTrainingWeek(anchor: monday, timeZone: "America/Mazatlan")
        try check(
            week.firstDay == "2035-02-19" && week.days.last == "2035-02-25"
                && week.interval.end == instant("2035-02-26T00:00:00-07:00"),
            "Rolling local Monday week is wrong")
        let utcMonday = try instant("2035-02-19T02:00:00Z")
        try check(
            RollingTrainingWeek(anchor: utcMonday, timeZone: "UTC").firstDay == "2035-02-19"
                && RollingTrainingWeek(anchor: utcMonday, timeZone: "America/Mazatlan").firstDay
                    == "2035-02-12",
            "The machine date replaced the owner's local calendar")
        let beforeMonday = try RollingTrainingWeek(
            anchor: instant("2035-02-18T23:59:59.999999999999999999-07:00"), timeZone: week.timeZone
        )
        try check(
            beforeMonday.firstDay == "2035-02-12", "Rounded subsecond anchor crossed local midnight"
        )
        groups.append("rolling-week-owner-zone-and-exact-anchor-edge")

        let spring = try RollingTrainingWeek(
            anchor: instant("2035-03-11T12:00:00-07:00"), timeZone: "America/Los_Angeles")
        let fall = try RollingTrainingWeek(
            anchor: instant("2035-11-04T12:00:00-08:00"), timeZone: "America/Los_Angeles")
        let half = try RollingTrainingWeek(
            anchor: instant("2035-10-07T12:00:00+11:00"), timeZone: "Australia/Lord_Howe")
        try check(
            spring.interval.end.date.timeIntervalSince(spring.interval.start.date) == 167 * 3600
                && fall.interval.end.date.timeIntervalSince(fall.interval.start.date) == 169 * 3600
                && half.interval.end.date.timeIntervalSince(half.interval.start.date) == 167.5
                    * 3600,
            "A local week was flattened into 168 hours")
        groups.append("hour-and-half-hour-DST-week-boundaries")

        let emptyCalendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: week.interval, observedAt: monday)
        let unavailable = try PlanningCalendarSnapshot(outcome: .unavailable)
        for source in [PlanningCalendarSnapshot.notRequested, emptyCalendar, unavailable] {
            let context = try RollingPlanningContext.build(
                week: week, asOf: monday, confirmed: [], calendar: source)
            try check(
                context.availability.isEmpty, "Calendar absence manufactured an available window")
        }
        let complete = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [window()], calendar: emptyCalendar)
        let unread = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [window()], calendar: unavailable)
        try check(
            complete.availability == unread.availability
                && complete.fingerprint != unread.fingerprint
                && complete.calendarScope == .coversWeek && unread.calendarScope == .none
                && complete.calendarFreshness == .unknown,
            "Completed-empty and unavailable lost their distinct meaning")
        groups.append("optional-calendar-empty-unavailable-never-create-free-time")

        let first = try window(
            "a", "2035-02-19T08:00", "2035-02-19T12:00", kinds: [.strength, .walk])
        let second = try window(
            "b", "2035-02-19T10:00", "2035-02-19T14:00", kinds: [.walk, .hybrid])
        let busyObservation = try PlanningBusyObservation(
            id: "busy", revision: 1,
            start: "2035-02-19T10:30:00-07:00", end: "2035-02-19T11:00:00-07:00")
        let calendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: week.interval,
            observedAt: monday, validUntil: instant("2035-02-19T08:30:00-07:00"),
            observations: [busyObservation])
        let accepted = PlannerCommitment(
            id: "accepted", start: "ignored", end: "ignored",
            startUTC: "2035-02-19T11:30:00-07:00", endUTC: "2035-02-19T12:30:00-07:00")
        let context = try RollingPlanningContext.build(
            week: week, asOf: instant("2035-02-19T09:00:00-07:00"),
            confirmed: [first, second], calendar: calendar, accepted: [accepted])
        try check(
            localBounds(context.availability) == [
                "2035-02-19T09:00/2035-02-19T10:00",
                "2035-02-19T10:00/2035-02-19T10:30", "2035-02-19T11:00/2035-02-19T11:30",
                "2035-02-19T12:30/2035-02-19T14:00",
            ]
                && nonoverlapping(context.availability) && nonoverlapping(context.busy),
            "Union/subtraction/clamping created an overlap or lost a boundary")
        try check(
            context.availability[1].kinds == [.strength, .hybrid, .walk]
                && context.availability[1].sources.map(\.id) == ["a", "b"],
            "Overlapping manual kinds or provenance were lost")
        try check(
            context.accepted[0].id == "accepted"
                && context.accepted[0].startUTC == instant(accepted.startUTC!).canonical
                && context.calendarFreshness == .expired,
            "Accepted UTC commitment changed or stale calendar became fresh")
        groups.append("manual-kind-union-busy-subtraction-asof-clamp-and-accepted-instants")

        let retained = try PlanningCalendarSnapshot(
            outcome: .unavailable, queriedWindow: week.interval,
            observedAt: monday, observations: [busyObservation])
        let retainedContext = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [window()], calendar: retained)
        try check(
            retainedContext.busy.count == 1
                && localBounds(retainedContext.availability) == [
                    "2035-02-19T09:00/2035-02-19T10:30", "2035-02-19T11:00/2035-02-19T14:00",
                ],
            "An unavailable read dropped previously observed busy time")
        let partialScope = try EvidenceWindow(
            start: "2035-02-19T00:00:00-07:00", end: "2035-02-20T00:00:00-07:00",
            timeZone: week.timeZone)
        let partialCalendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: partialScope, observedAt: monday)
        try check(
            RollingPlanningContext.build(
                week: week, asOf: monday, confirmed: [window()], calendar: partialCalendar
            ).calendarScope == .partial,
            "A partial calendar query was treated as full-week observation")
        let oldScope = try EvidenceWindow(
            start: "2035-02-12T00:00:00-07:00", end: "2035-02-19T00:00:00-07:00",
            timeZone: week.timeZone)
        let oldCalendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: oldScope, observedAt: monday)
        try check(
            RollingPlanningContext.build(
                week: week, asOf: monday, confirmed: [window()], calendar: oldCalendar
            ).calendarScope == .none,
            "A nonintersecting query was counted as partial coverage of this week")
        groups.append("retained-busy-after-read-failure-and-partial-query-scope")

        let earlyOvernight = try window("overnight-early", "2035-02-18T23:00", "2035-02-19T02:00")
        let lateOvernight = try window("overnight-late", "2035-02-25T23:00", "2035-02-26T02:00")
        let midnight = try instant("2035-02-19T00:00:00-07:00")
        let overnight = try RollingPlanningContext.build(
            week: week, asOf: midnight, confirmed: [earlyOvernight, lateOvernight])
        try check(
            overnight.availability[0].start == week.interval.start
                && overnight.availability[1].end == week.interval.end,
            "Cross-week overnight windows were not clipped exactly")
        try reject("legacy-cross-midnight") {
            _ = try overnight.makePlannerInput(requests: [
                PlannerRequest(id: "walk", kind: .walk, minutes: 30)
            ])
        }
        let busyNight = try PlanningBusyObservation(
            id: "night-event", revision: 1,
            start: "2035-02-18T23:30:00-07:00", end: "2035-02-19T00:30:00-07:00")
        let nightCalendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: week.interval,
            observedAt: instant("2035-02-18T22:00:00-07:00"), observations: [busyNight])
        let nightContext = try RollingPlanningContext.build(
            week: week, asOf: midnight, confirmed: [earlyOvernight], calendar: nightCalendar)
        try check(
            localBounds(nightContext.availability) == ["2035-02-19T00:30/2035-02-19T02:00"],
            "A busy observation crossing midnight lost its overlap")
        let carryIn = PlannerCommitment(
            id: "carry-in", start: "irrelevant", end: "irrelevant",
            startUTC: "2035-02-18T23:30:00-07:00", endUTC: "2035-02-19T00:30:00-07:00")
        let carryContext = try RollingPlanningContext.build(
            week: week, asOf: midnight, confirmed: [earlyOvernight], accepted: [carryIn])
        let carryResult = try TrainingPlanner.solve(
            carryContext.makePlannerInput(requests: [
                PlannerRequest(id: "carry-walk", kind: .walk, minutes: 30)
            ]))
        try check(
            localBounds(carryContext.availability) == ["2035-02-19T00:30/2035-02-19T02:00"]
                && carryResult.placements.first?.localStart == "2035-02-19T00:30"
                && carryContext.accepted[0].startUTC == instant(carryIn.startUTC!).canonical,
            "An accepted carry-in was dropped or moved to the week's boundary")
        groups.append("overnight-and-cross-week-constraints-preserved-legacy-refuses-loss")

        let foreign = try ConfirmedTrainingWindow(
            id: "foreign", revision: 1,
            start: "2035-02-19T16:00:00Z", end: "2035-02-19T18:00:00Z", timeZone: "UTC",
            kinds: [.walk])
        let foreignContext = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [foreign])
        try check(
            localBounds(foreignContext.availability) == ["2035-02-19T09:00/2035-02-19T11:00"],
            "A source timezone change reinterpreted immutable instants as new wall time")
        groups.append("source-and-user-timezones-remain-explicit")

        let canonicalA = try ConfirmedTrainingWindow(
            id: "same", revision: 1,
            start: "2035-02-19T09:00:00-07:00", end: "2035-02-19T11:00:00-07:00",
            timeZone: week.timeZone, kinds: [.walk, .strength])
        let canonicalB = try ConfirmedTrainingWindow(
            id: "same", revision: 1,
            start: "2035-02-19T16:00:00.000Z", end: "2035-02-19T18:00:00.000Z",
            timeZone: week.timeZone, kinds: [.strength, .walk])
        let a = try RollingPlanningContext.build(week: week, asOf: monday, confirmed: [canonicalA])
        let b = try RollingPlanningContext.build(
            week: week, asOf: instant("2035-02-19T15:00:00Z"), confirmed: [canonicalB, canonicalA])
        try check(
            a == b,
            "Canonical equivalent instants, kind order or duplicate delivery changed the draft")
        let reversed = try RollingPlanningContext.build(
            week: week, asOf: context.asOf, confirmed: [second, first, first], calendar: calendar,
            accepted: [accepted])
        try check(
            reversed == context, "Input order or replay changed normalized IDs or fingerprint")
        let byteIDs = try ["\u{00e9}", "e\u{0301}"].map { try window($0) }
        let byteContext = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: byteIDs)
        let reversedBytes = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: byteIDs.reversed())
        let byteEncoder = JSONEncoder()
        byteEncoder.outputFormatting = [.sortedKeys]
        try check(
            byteContext.availability[0].sources.count == 2
                && byteEncoder.encode(byteContext) == byteEncoder.encode(reversedBytes),
            "Opaque source IDs collapsed or changed bytes under input reordering")
        let changedWindow = try window("same", "2035-02-19T09:00", "2035-02-19T12:00", revision: 2)
        let changed = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [changedWindow])
        try check(
            changed.fingerprint != a.fingerprint,
            "An explicit confirmation revision did not invalidate the prior draft")
        try reject("conflicting-confirmation") {
            _ = try RollingPlanningContext.build(
                week: week, asOf: monday, confirmed: [canonicalA, changedWindow])
        }
        groups.append("canonical-replay-order-determinism-and-explicit-confirmation-change")

        let request = PlannerRequest(id: "r1", kind: .walk, minutes: 30)
        let plannerInput = try foreignContext.makePlannerInput(requests: [request])
        let result = try TrainingPlanner.solve(plannerInput)
        try check(
            result.placements.first?.localStart == "2035-02-19T09:00",
            "Same-day adapter changed the existing solver's earliest start")
        let retainedPrior = try TrainingPlanner.solve(
            foreignContext.makePlannerInput(requests: [request], prior: ["r1": "2035-02-19T10:00"]))
        try check(
            retainedPrior.placements.first?.localStart == "2035-02-19T10:00",
            "Existing feasible draft retention was lost")
        let explicit = PlannerRequest(
            id: "r1", kind: .walk, minutes: 30, requiredStart: "2035-02-19T10:00",
            requiredWindowID: foreignContext.availability[0].id)
        let exact = try TrainingPlanner.solve(foreignContext.makePlannerInput(requests: [explicit]))
        try check(
            exact.placements.first?.localStart == "2035-02-19T10:00",
            "Exact normalized-window override was not mapped per kind")
        groups.append("same-day-planner-reuse-prior-retention-and-exact-window-override")

        let justAfter = try instant("2035-02-19T09:00:00.000000000000000001-07:00")
        let clipped = try RollingPlanningContext.build(
            week: week, asOf: justAfter,
            confirmed: [window("grid", "2035-02-19T09:00", "2035-02-19T11:00")])
        let gridResult = try TrainingPlanner.solve(clipped.makePlannerInput(requests: [request]))
        try check(
            gridResult.placements.first?.localStart == "2035-02-19T09:15",
            "Sub-grid clipping rounded a future boundary into the past")
        let short = try ConfirmedTrainingWindow(
            id: "short", revision: 1, start: "2035-02-19T09:00:00-07:00",
            end: "2035-02-19T09:29:59.999999999999999999-07:00", timeZone: week.timeZone,
            kinds: [.walk])
        let shortContext = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [short])
        try check(
            TrainingPlanner.solve(shortContext.makePlannerInput(requests: [request])).placements
                .isEmpty,
            "The exact end just before a full duration was rounded into a false fit")
        groups.append("quarter-hour-grid-and-exact-last-minute-conservative-bridge")

        let mixed = try window(
            "mixed", "2035-02-19T09:00", "2035-02-19T14:00", kinds: [.strength, .walk])
        let rotationContext = try RollingPlanningContext.build(
            week: week, asOf: monday, confirmed: [mixed], accepted: [accepted])
        let next = PlannerRequest(id: "next", kind: .strength, minutes: 30)
        let rotation = try TrainingPlanner.solve(
            rotationContext.makePlannerInput(
                requests: [next, request], strengthNext: .pull,
                strengthNotBefore: instant("2035-02-19T12:30:00-07:00")))
        try check(
            rotation.placements.first { $0.kind == .strength }?.localStart == "2035-02-19T12:30"
                && rotation.placements.first { $0.kind == .strength }?.strengthLabel == .pull
                && rotation.placements.first { $0.kind == .walk }?.localStart == "2035-02-19T09:00"
                && rotation.retainedFixed.contains("accepted"),
            "Pending strength boundary moved another kind or immutable commitment")
        groups.append("pending-strength-order-boundary-with-independent-other-kinds")

        try reject("clarify-time") {
            _ = try ConfirmedTrainingWindow.local(
                id: "gap", revision: 1,
                start: "2035-03-11T02:00", end: "2035-03-11T03:00", timeZone: "America/Los_Angeles",
                kinds: [.walk])
        }
        try reject("clarify-time") {
            _ = try ConfirmedTrainingWindow.local(
                id: "fold", revision: 1,
                start: "2035-11-04T01:15", end: "2035-11-04T02:15", timeZone: "America/Los_Angeles",
                kinds: [.walk])
        }
        let explicitFold = try ConfirmedTrainingWindow(
            id: "explicit-fold", revision: 1,
            start: "2035-11-04T01:15:00-07:00", end: "2035-11-04T01:45:00-08:00",
            timeZone: "America/Los_Angeles", kinds: [.walk])
        let foldContext = try RollingPlanningContext.build(
            week: fall, asOf: fall.interval.start, confirmed: [explicitFold])
        try check(
            foldContext.availability[0].end.date.timeIntervalSince(
                foldContext.availability[0].start.date) == 90 * 60,
            "Explicit fold instants were reinterpreted")
        try reject("legacy-offset-transition") {
            _ = try foldContext.makePlannerInput(requests: [request])
        }
        groups.append("strict-local-gap-fold-and-explicit-physical-fold-preservation")

        let tinyBusy = try (0..<128).map { i in
            let start = try TrainingPlanner.resolveLocal(
                "2035-02-19T09:00", timeZone: week.timeZone
            ).addingTimeInterval(Double(i) * 60)
            return try PlanningBusyObservation(
                id: "tiny-\(i)", revision: 1,
                start: TrainingPlanner.utcTimestamp(start),
                end: TrainingPlanner.utcTimestamp(start.addingTimeInterval(15)))
        }
        let fragmentedCalendar = try PlanningCalendarSnapshot(
            outcome: .completed, queriedWindow: week.interval,
            observedAt: monday, observations: tinyBusy)
        let fragmented = try RollingPlanningContext.build(
            week: week, asOf: monday,
            confirmed: [window("wide", "2035-02-19T08:00", "2035-02-19T16:00")],
            calendar: fragmentedCalendar)
        try check(
            fragmented.availability.count == 129 && nonoverlapping(fragmented.availability),
            "Bounded fragmented context was truncated")
        try reject("context-workload-limit") {
            _ = try fragmented.makePlannerInput(requests: [request])
        }
        try reject("context-workload-limit") {
            _ = try RollingPlanningContext.build(
                week: week, asOf: monday,
                confirmed: (0..<19).map { try window("manual-\($0)") })
        }
        try reject("context-workload-limit") {
            _ = try PlanningCalendarSnapshot(
                outcome: .completed,
                queriedWindow: week.interval, observedAt: monday,
                observations: tinyBusy + [tinyBusy[0]])
        }
        try reject("context-workload-limit") {
            _ = try complete.makePlannerInput(
                requests: (0..<5).map { PlannerRequest(id: "walk-\($0)", kind: .walk, minutes: 30) }
            )
        }
        groups.append("raw-and-normalized-workload-limits-fail-without-truncation")

        try reject("invalid-calendar-snapshot") {
            _ = try PlanningCalendarSnapshot(outcome: .completed)
        }
        try reject("future-calendar-snapshot") {
            let future = try PlanningCalendarSnapshot(
                outcome: .completed, queriedWindow: week.interval,
                observedAt: instant("2035-02-19T09:00:00-07:00"))
            _ = try RollingPlanningContext.build(
                week: week, asOf: monday, confirmed: [window()], calendar: future)
        }
        try reject("accepted-instants-required") {
            _ = try RollingPlanningContext.build(
                week: week, asOf: monday,
                confirmed: [window()],
                accepted: [
                    PlannerCommitment(
                        id: "local-only", start: "2035-02-19T10:00", end: "2035-02-19T11:00")
                ])
        }
        let past = try RollingPlanningContext.build(
            week: week, asOf: instant("2035-02-26T00:00:00-07:00"), confirmed: [window()])
        try check(
            past.availability.isEmpty && past.excludedConfirmationIDs == ["manual"],
            "Expired confirmations were repeated into the next week")
        groups.append("source-scope-validation-future-facts-and-no-implicit-weekly-recurrence")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        let decodedWeek = try decoder.decode(RollingTrainingWeek.self, from: encoder.encode(week))
        let decodedManual = try decoder.decode(
            [ConfirmedTrainingWindow].self, from: encoder.encode([first, second]))
        let decodedCalendar = try decoder.decode(
            PlanningCalendarSnapshot.self, from: encoder.encode(calendar))
        let reconstructed = try RollingPlanningContext.build(
            week: decodedWeek, asOf: context.asOf,
            confirmed: decodedManual, calendar: decodedCalendar, accepted: [accepted])
        try check(
            encoder.encode(reconstructed) == encoder.encode(context),
            "Validated source DTO replay changed output bytes")
        groups.append("validated-source-roundtrip-rebuilds-identical-draft")
        let report: [String: Any] = [
            "status": "PASS", "synthetic_only": true, "groups": groups,
            "fingerprint": context.fingerprint, "normalized_intervals": context.availability.count,
            "fragmented_intervals": fragmented.availability.count,
            "legacy_overnight_supported": false,
            "live_calendar_provider": false, "stage_mutations": false,
        ]
        try FileHandle.standardOutput.write(
            contentsOf: JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                + Data([10]))
    }
}
