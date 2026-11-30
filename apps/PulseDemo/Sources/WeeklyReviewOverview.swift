import SwiftUI

@MainActor
struct WeeklyReviewOverview: View {
    @ObservedObject var model: WeeklyReviewModel
    let onBack: () -> Void

    @State private var trail: [WeeklyReviewDestination] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton {
                    if trail.isEmpty { onBack() } else { trail.removeLast() }
                }
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
                        .accessibilityIdentifier("weekly-sample-context")
                    if let snapshot = model.snapshot {
                        if let destination = trail.last {
                            detail(destination, snapshot: snapshot)
                        } else {
                            overview(snapshot)
                        }
                    } else if model.isLoading {
                        ProgressView("Reading the weekly review…").accessibilityIdentifier(
                            "weekly-loading")
                    } else {
                        Text("Weekly Review unavailable").font(PulseTheme.pageTitle)
                        Text("Reload the saved training and morning check-ins to try again.")
                            .foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                        refreshButton
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("weekly-read-error")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("weekly-review-scroll")
            .id(routeIdentity)
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .privacySensitive()
        .task { await model.load() }
    }

    private func overview(_ snapshot: WeeklyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Weekly Review").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                Text("Training and morning check-ins").font(.body).foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(WeeklyReviewPresentation.range(snapshot.window)).font(.body)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                        "weekly-date-range")
                Text(
                    "Through "
                        + DiaryPresentation.dayLabel(
                            snapshot.window.throughDay, zone: snapshot.window.timeZone)
                )
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("weekly-horizon")
            }
            highlights(snapshot)
            recordedEvidence(snapshot)
            VStack(alignment: .leading, spacing: 0) {
                Text("Week by day").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 12)
                ForEach(snapshot.days, id: \.day) { day in
                    dayRow(day, snapshot: snapshot)
                    PulseRule()
                }
            }
            sourceNotes(snapshot)
            refreshButton
        }
    }

    private func highlights(_ snapshot: WeeklyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("To review").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            if model.highlights.isEmpty {
                Text(
                    model.error == nil
                        ? "No follow-ups from available records."
                        : "Follow-ups unavailable for this snapshot."
                )
                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("weekly-highlights-empty")
            } else {
                ForEach(model.highlights) { highlight in
                    Button {
                        trail.append(.highlight(highlight.kind))
                    } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(WeeklyReviewPresentation.highlightTitle(highlight)).font(
                                    .body.weight(.semibold))
                                Text(WeeklyReviewPresentation.highlightReason(highlight.kind))
                                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                            }
                            .fixedSize(horizontal: false, vertical: true).frame(
                                maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10).frame(
                            maxWidth: .infinity, minHeight: 52, alignment: .leading
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(model.isLoading)
                    .accessibilityIdentifier("weekly-highlight-" + highlight.kind.rawValue)
                    PulseRule()
                }
            }
        }
    }

    private func recordedEvidence(_ snapshot: WeeklyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recorded evidence").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            if let training = snapshot.training {
                Text("\(training.savedWorkoutCount) recorded workouts")
                    .font(.body.weight(.semibold)).accessibilityIdentifier("weekly-workout-count")
                Text(
                    "\(training.pendingReviewCount) \(training.pendingReviewCount == 1 ? "workout" : "workouts") waiting for confirmation"
                )
                .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                    "weekly-pending-count")
                if training.knownDurationCount > 0 {
                    Text(
                        WeeklyReviewPresentation.duration(training.knownDurationSeconds)
                            + " with recorded duration"
                    )
                    .font(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("weekly-known-duration")
                }
                if training.savedWorkoutCount > 0 {
                    Text(
                        "Duration available for \(training.knownDurationCount) of \(training.savedWorkoutCount) recorded workouts."
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                }
                if training.planCount == 0 {
                    Text("No saved plans for this week.").font(.body).foregroundStyle(
                        PulseTheme.muted
                    )
                    .accessibilityIdentifier("weekly-plans-empty")
                } else {
                    Text(
                        training.elapsedLinkedThisWeekCount == 1
                            ? "1 plan linked to a recorded workout"
                            : "\(training.elapsedLinkedThisWeekCount) plans linked to recorded workouts"
                    )
                    .font(.body).accessibilityIdentifier("weekly-linked-plan-count")
                    Text(
                        "\(training.elapsedUnlinkedPlanCount) \(training.elapsedUnlinkedPlanCount == 1 ? "plan" : "plans") without a linked workout"
                    )
                    .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                        "weekly-unlinked-plan-count")
                    Text(
                        "\(training.upcomingPlanCount) \(training.upcomingPlanCount == 1 ? "plan" : "plans") scheduled after this horizon"
                    )
                    .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                        "weekly-scheduled-plan-count")
                    if training.elapsedCancelledPlanCount > 0 {
                        Text(
                            "\(training.elapsedCancelledPlanCount) cancelled \(training.elapsedCancelledPlanCount == 1 ? "plan" : "plans")"
                        )
                        .font(.body).foregroundStyle(PulseTheme.muted)
                    }
                }
            } else {
                Text("Training records unavailable").font(.body.weight(.medium))
                    .accessibilityIdentifier("weekly-training-unavailable")
            }
            PulseRule()
            if let diary = snapshot.diary {
                Text(
                    "\(diary.reportedMorningCount) of \(diary.elapsedDayCount) morning check-ins recorded"
                )
                .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("weekly-diary-count")
                Text("\(diary.missingMorningCount) mornings not reported")
                    .font(.body).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                        "weekly-diary-missing")
            } else {
                Text("Morning check-ins unavailable").font(.body.weight(.medium))
                    .accessibilityIdentifier("weekly-diary-unavailable")
            }
        }
    }

    private func dayRow(_ day: WeeklyReviewDay, snapshot: WeeklyReviewSnapshot) -> some View {
        let date = DiaryPresentation.dayLabel(day.day, zone: snapshot.window.timeZone)
        let training = WeeklyReviewPresentation.dayTraining(
            day, available: snapshot.training != nil)
        let diary = WeeklyReviewPresentation.dayDiary(day)
        return Button {
            trail.append(.day(day.day))
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(date).font(.body.weight(.semibold))
                    Text(training).font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text(diary).font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([date, training, diary].joined(separator: ", "))
        .accessibilityIdentifier("weekly-day-" + day.day)
    }

    @ViewBuilder private func detail(
        _ destination: WeeklyReviewDestination, snapshot: WeeklyReviewSnapshot
    ) -> some View {
        switch destination {
        case .day(let date):
            if let day = snapshot.days.first(where: { $0.day == date }) {
                dayDetail(day, snapshot: snapshot)
            } else {
                unavailableSource
            }
        case .workout(let id):
            if let workout = workout(id, in: snapshot) {
                workoutDetail(workout, snapshot: snapshot)
            } else {
                unavailableSource
            }
        case .plan(let id):
            if let plan = snapshot.days.flatMap(\.plans).first(where: { sameID($0.id, id) }) {
                planDetail(plan, snapshot: snapshot)
            } else {
                unavailableSource
            }
        case .diary(let day):
            if let diary = snapshot.days.first(where: { $0.day == day })?.diary {
                diaryDetail(diary)
            } else {
                unavailableSource
            }
        case .highlight(let kind):
            if let highlight = model.highlights.first(where: { $0.kind == kind }) {
                highlightDetail(highlight, snapshot: snapshot)
            } else {
                unavailableSource
            }
        }
    }

    private func dayDetail(_ day: WeeklyReviewDay, snapshot: WeeklyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(DiaryPresentation.dayLabel(day.day, zone: snapshot.window.timeZone))
                .font(PulseTheme.pageTitle).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("weekly-day-title")
            Text(
                day.isElapsed
                    ? "Within this review’s elapsed window" : "After this review’s horizon"
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Workouts")
                if snapshot.training == nil {
                    Text("Workout records unavailable").foregroundStyle(PulseTheme.muted)
                } else if day.workouts.isEmpty {
                    Text(
                        day.isElapsed
                            ? "No workout recorded for this date."
                            : "No workout recorded in this snapshot."
                    )
                    .foregroundStyle(PulseTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(day.workouts.enumerated()), id: \.offset) { _, value in
                    workoutLink(value)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Plans")
                if snapshot.training == nil {
                    Text("Plans unavailable").foregroundStyle(PulseTheme.muted)
                } else if day.plans.isEmpty {
                    Text("No saved plan for this date.").foregroundStyle(PulseTheme.muted)
                }
                ForEach(Array(day.plans.enumerated()), id: \.offset) { _, value in
                    planLink(value, zone: snapshot.window.timeZone)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Morning check-in")
                if let diary = day.diary {
                    diaryLink(diary)
                } else {
                    Text(WeeklyReviewPresentation.dayDiary(day)).foregroundStyle(PulseTheme.muted)
                }
            }
        }
    }

    private func workoutDetail(_ value: WeeklyReviewWorkoutFact, snapshot: WeeklyReviewSnapshot)
        -> some View
    {
        VStack(alignment: .leading, spacing: 22) {
            Text(PulseFormat.activity(value.activity)).font(PulseTheme.pageTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("weekly-source-title")
            fact(
                "Status",
                value.phase == .saved ? "Recorded workout" : "Awaiting workout confirmation",
                id: "status")
            fact(
                "Started",
                WeeklyReviewPresentation.date(value.startedAt, zone: snapshot.window.timeZone),
                id: "start")
            fact(
                "Duration",
                value.sourceRemoved
                    ? "Source timing removed"
                    : WeeklyReviewPresentation.duration(value.durationSeconds), id: "duration")
            fact(
                "Source", value.origin == "apple-watch" ? "Apple Watch sample" : "Manual entry",
                id: "origin")
            fact("Saved revision", String(value.revision), id: "revision")
            if let planID = value.linkedPlanID {
                if let plan = snapshot.days.flatMap(\.plans).first(where: { sameID($0.id, planID) })
                {
                    planLink(plan, zone: snapshot.window.timeZone)
                } else {
                    Text("Linked plan is outside this snapshot.").foregroundStyle(PulseTheme.muted)
                }
            }
            sectionTitle("Recorded exercises")
            if value.exercises.isEmpty {
                Text("No exercise details recorded.").foregroundStyle(PulseTheme.muted)
            }
            ForEach(Array(value.exercises.enumerated()), id: \.offset) { index, exercise in
                VStack(alignment: .leading, spacing: 6) {
                    Text(exercise.name).font(.body.weight(.semibold))
                        .accessibilityIdentifier("weekly-source-exercise-\(index)")
                    Text(PulseFormat.load(exercise.loadKg)).foregroundStyle(PulseTheme.muted)
                    Text(PulseFormat.repetitions(exercise.reps)).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            fact("Reported effort", PulseFormat.feeling(value.feeling), id: "effort")
            fact("Record ID", value.id, id: "id")
            if let sourceID = value.sourceID { fact("Source object ID", sourceID, id: "source-id") }
        }
    }

    private func planDetail(_ value: WeeklyReviewPlanFact, snapshot: WeeklyReviewSnapshot)
        -> some View
    {
        VStack(alignment: .leading, spacing: 22) {
            Text(WeeklyReviewPresentation.planTitle(value)).font(PulseTheme.pageTitle)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("weekly-source-title")
            fact("Plan status", WeeklyReviewPresentation.planStatus(value.status), id: "status")
            fact(
                "Planned start",
                WeeklyReviewPresentation.date(value.start, zone: snapshot.window.timeZone),
                id: "start")
            fact(
                "Planned end",
                WeeklyReviewPresentation.date(value.end, zone: snapshot.window.timeZone), id: "end")
            fact("Saved version", String(value.version), id: "revision")
            if let linked = value.linkedWorkout {
                workoutLink(linked)
            } else if value.workoutID != nil {
                Text("Linked workout details unavailable in this snapshot.").foregroundStyle(
                    PulseTheme.muted)
            }
            fact("Plan ID", value.id, id: "id")
        }
    }

    private func diaryDetail(_ value: WeeklyReviewDiaryFact) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Morning check-in").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("weekly-source-title")
            fact(
                "Morning", DiaryPresentation.dayLabel(value.morningDay, zone: value.timeZone),
                id: "day")
            fact("Reported energy", DiaryPresentation.energySummary(value.energy), id: "energy")
            fact(
                "Bedtime estimate",
                value.estimatedBedtime.map {
                    DiaryPresentation.estimateLabel($0, zone: value.timeZone)
                } ?? "Not recorded", id: "bedtime")
            fact(
                "Wake estimate",
                value.estimatedWakeTime.map {
                    DiaryPresentation.estimateLabel($0, zone: value.timeZone)
                } ?? "Not recorded", id: "wake")
            if let seconds = value.estimatedWindowSeconds {
                fact(
                    "Estimated time window", WeeklyReviewPresentation.duration(seconds),
                    id: "estimated-window")
            }
            fact("Saved revision", String(value.revision), id: "revision")
            fact(
                "Recorded update",
                WeeklyReviewPresentation.date(value.recordedAt, zone: value.timeZone),
                id: "recorded-at")
        }
    }

    private func highlightDetail(_ value: WeeklyHighlight, snapshot: WeeklyReviewSnapshot)
        -> some View
    {
        VStack(alignment: .leading, spacing: 20) {
            Text(WeeklyReviewPresentation.highlightTitle(value)).font(PulseTheme.pageTitle)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(WeeklyReviewPresentation.highlightReason(value.kind)).font(.body).foregroundStyle(
                PulseTheme.muted
            )
            .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(value.evidence.enumerated()), id: \.offset) { _, reference in
                highlightReference(reference, kind: value.kind, snapshot: snapshot)
            }
        }
    }

    @ViewBuilder private func highlightReference(
        _ reference: WeeklyHighlightReference, kind: WeeklyHighlight.Kind,
        snapshot: WeeklyReviewSnapshot
    ) -> some View {
        switch kind {
        case .pendingWorkouts, .missingWorkoutDuration:
            if let value = workout(reference.id, in: snapshot) {
                workoutLink(value)
            } else {
                unavailableSource
            }
        case .elapsedUnlinkedPlans:
            if let value = snapshot.days.flatMap(\.plans).first(where: {
                sameID($0.id, reference.id)
            }) {
                planLink(value, zone: snapshot.window.timeZone)
            } else {
                unavailableSource
            }
        case .missingDiaryMornings:
            sourceButton(
                DiaryPresentation.dayLabel(reference.day, zone: snapshot.window.timeZone),
                detail: "Morning not reported", id: "weekly-missing-morning-" + reference.day
            ) { trail.append(.day(reference.day)) }
        }
    }

    private func workoutLink(_ value: WeeklyReviewWorkoutFact) -> some View {
        sourceButton(
            PulseFormat.activity(value.activity),
            detail: value.phase == .saved ? "Recorded workout" : "Awaiting confirmation",
            id: "weekly-workout-" + value.id
        ) { trail.append(.workout(value.id)) }
    }

    private func planLink(_ value: WeeklyReviewPlanFact, zone: String) -> some View {
        sourceButton(
            WeeklyReviewPresentation.planTitle(value),
            detail: WeeklyReviewPresentation.planStatus(value.status),
            id: "weekly-plan-" + value.id
        ) { trail.append(.plan(value.id)) }
    }

    private func diaryLink(_ value: WeeklyReviewDiaryFact) -> some View {
        sourceButton(
            DiaryPresentation.energySummary(value.energy), detail: "Reported morning check-in",
            id: "weekly-diary-" + value.morningDay
        ) { trail.append(.diary(value.morningDay)) }
    }

    private func sourceButton(
        _ title: String, detail: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private func fact(_ title: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(value).font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("weekly-source-" + id)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
    }

    private var unavailableSource: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Source details unavailable").font(PulseTheme.sectionTitle)
            Text("Return to the review and reload its saved sources.").foregroundStyle(
                PulseTheme.muted)
        }
        .accessibilityIdentifier("weekly-source-unavailable")
    }

    private var refreshButton: some View {
        Button("Reload review") { Task { await model.load() } }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isLoading)
            .accessibilityIdentifier("weekly-reload")
    }

    private func workout(_ id: String, in snapshot: WeeklyReviewSnapshot)
        -> WeeklyReviewWorkoutFact?
    {
        snapshot.days.flatMap(\.workouts).first { sameID($0.id, id) }
            ?? snapshot.days.flatMap(\.plans).compactMap(\.linkedWorkout).first {
                sameID($0.id, id)
            }
    }

    private func sameID(_ left: String, _ right: String) -> Bool {
        left.utf8.elementsEqual(right.utf8)
    }

    private var routeIdentity: Data {
        guard let destination = trail.last else { return Data("overview".utf8) }
        let kind: String
        let source: String
        switch destination {
        case .day(let value): kind = "day"; source = value
        case .workout(let value): kind = "workout"; source = value
        case .plan(let value): kind = "plan"; source = value
        case .diary(let value): kind = "diary"; source = value
        case .highlight(let value): kind = "highlight"; source = value.rawValue
        }
        return Data((kind + "\0").utf8) + Data(source.utf8)
    }

    private func sourceNotes(_ snapshot: WeeklyReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("About these sources")
            if let captured = snapshot.trainingCapturedAt {
                Text(
                    "Training read: "
                        + WeeklyReviewPresentation.date(captured, zone: snapshot.window.timeZone)
                )
                .accessibilityIdentifier("weekly-training-captured")
            }
            if let cutoff = snapshot.diaryAsOf {
                Text(
                    "Diary updates through: "
                        + WeeklyReviewPresentation.date(cutoff, zone: snapshot.window.timeZone)
                )
                .accessibilityIdentifier("weekly-diary-cutoff")
            }
            Text(
                "Training and diary are read separately. This review uses their saved versions within the stated dates."
            )
            Text(snapshot.window.timeZone)
        }
        .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
            horizontal: false, vertical: true)
    }
}

private enum WeeklyReviewDestination: Hashable {
    case day(String), workout(String), plan(String), diary(String), highlight(WeeklyHighlight.Kind)
}

private enum WeeklyReviewPresentation {
    static func dayTraining(_ day: WeeklyReviewDay, available: Bool) -> String {
        guard available else { return "Training records unavailable" }
        let saved = day.workouts.filter { $0.phase == .saved }.count
        let pending = day.workouts.filter { $0.phase == .review }.count
        var parts: [String] = []
        if saved > 0 { parts.append("\(saved) recorded \(saved == 1 ? "workout" : "workouts")") }
        if pending > 0 { parts.append("\(pending) waiting for confirmation") }
        if !day.plans.isEmpty {
            parts.append("\(day.plans.count) saved \(day.plans.count == 1 ? "plan" : "plans")")
        }
        if parts.isEmpty { return day.isElapsed ? "No workout recorded" : "Upcoming date" }
        return parts.joined(separator: " · ")
    }

    static func dayDiary(_ day: WeeklyReviewDay) -> String {
        switch day.diaryState {
        case .reported:
            return day.diary.map { DiaryPresentation.energySummary($0.energy) }
                ?? "Check-in unavailable"
        case .missing: return "Morning not reported"
        case .upcoming: return "Upcoming morning"
        case .unavailable: return "Morning check-ins unavailable"
        }
    }

    static func planTitle(_ value: WeeklyReviewPlanFact) -> String {
        if let focus = value.strengthFocus { return focus.capitalized + " plan" }
        return PulseFormat.activity(value.activity) + " plan"
    }

    static func planStatus(_ status: WeeklyReviewPlanStatus) -> String {
        switch status {
        case .unlinkedElapsed: "No linked workout"
        case .upcoming: "Scheduled"
        case .cancelled: "Cancelled"
        case .linkedThisWeek: "Linked to recorded workout"
        case .linkedOutsideElapsed: "Linked workout is after this horizon"
        case .linkedOutsideWindow: "Linked workout is outside this week"
        case .linkedUnavailable: "Linked workout unavailable"
        }
    }

    static func highlightTitle(_ value: WeeklyHighlight) -> String {
        let count = value.count
        switch value.kind {
        case .pendingWorkouts:
            return "\(count) \(count == 1 ? "workout" : "workouts") waiting for confirmation"
        case .elapsedUnlinkedPlans:
            return "\(count) \(count == 1 ? "plan" : "plans") without a linked workout"
        case .missingWorkoutDuration:
            return "\(count) recorded \(count == 1 ? "workout" : "workouts") without duration"
        case .missingDiaryMornings:
            return "\(count) \(count == 1 ? "morning" : "mornings") not reported"
        }
    }

    static func highlightReason(_ kind: WeeklyHighlight.Kind) -> String {
        switch kind {
        case .pendingWorkouts: "Open the imported summary to inspect its source facts."
        case .elapsedUnlinkedPlans: "Inspect the saved plan and any linked record."
        case .missingWorkoutDuration: "The saved record has no usable duration."
        case .missingDiaryMornings: "Open the dated evidence for these mornings."
        }
    }

    static func duration(_ raw: String?) -> String {
        guard let raw, let number = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        else { return "Not recorded" }
        let minutes = number / 60
        if minutes == Decimal(NSDecimalNumber(decimal: minutes).intValue) {
            return NSDecimalNumber(decimal: minutes).stringValue + " min"
        }
        return NSDecimalNumber(decimal: number).stringValue + " s"
    }

    static func date(_ raw: String, zone: String) -> String {
        let whole: String
        if let instant = try? EvidenceInstant(raw) {
            whole = String(instant.canonical.prefix(19)) + "Z"
        } else {
            // Legacy workout instants may retain more fractional digits. Discarding
            // the fraction before Date conversion keeps a value just before midnight
            // on its actual calendar date. RFC 3339 offsets use whole minutes.
            guard raw.count >= 20 else { return "Time unavailable" }
            let offset = raw.hasSuffix("Z") ? "Z" : String(raw.suffix(6))
            whole = String(raw.prefix(19)) + offset
        }
        guard let value = DiaryPresentation.instant(whole) else { return "Time unavailable" }
        return formatter("EEE, MMM d, yyyy · HH:mm zzz", zone: zone).string(from: value)
    }

    static func date(_ instant: EvidenceInstant, zone: String) -> String {
        date(instant.original, zone: zone)
    }

    static func range(_ window: WeeklyReviewWindow) -> String {
        let first = DiaryPresentation.localDate(
            day: window.startDay, time: "12:00", zone: window.timeZone)
        let last = DiaryPresentation.localDate(
            day: window.endDay, time: "12:00", zone: window.timeZone)
        let from = formatter("MMMM d", zone: window.timeZone).string(from: first)
        let endFormat =
            String(window.startDay.prefix(7)) == String(window.endDay.prefix(7))
            ? "d, yyyy" : "MMMM d, yyyy"
        return from + "–" + formatter(endFormat, zone: window.timeZone).string(from: last)
    }

    private static func formatter(_ format: String, zone: String) -> DateFormatter {
        let value = DateFormatter(); value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(identifier: zone) ?? .gmt;
        value.calendar = Calendar(identifier: .gregorian)
        value.dateFormat = format
        return value
    }
}
