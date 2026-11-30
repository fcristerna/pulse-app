import SwiftUI

private struct SavedAvailabilityOptions: Identifiable, Sendable {
    let id = UUID()
    let source: ManualAvailabilityWeek
    let clock: EvidenceInstant
    let commitments: [PlannerCommitment]
    let calendar: PlanningCalendarSnapshot
    let requests: [PlannerRequest]
    let focus: StrengthSequence
    let strengthNotBefore: EvidenceInstant?

    func solve() throws -> TrainingPlannerResult {
        let context = try RollingPlanningContext.build(
            week: source.week, asOf: clock,
            confirmed: source.confirmations, calendar: calendar, accepted: commitments)
        let input = try context.makePlannerInput(
            requests: requests, strengthNext: focus,
            strengthNotBefore: strengthNotBefore)
        return try TrainingPlanner.solve(input)
    }
}

@MainActor
struct SavedAvailabilityRoute: View {
    @ObservedObject var workout: WorkoutLogModel
    @ObservedObject var availability: ManualAvailabilityModel
    let onBack: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var options: SavedAvailabilityOptions?

    var body: some View {
        Group {
            if let context = try? context() {
                DurableAvailabilityView(
                    model: availability, context: context, onBack: onBack,
                    onPreviewSavedWeek: preview, onOpenSavedPlan: onBack)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        PulseBackButton(action: onBack); Spacer(); PulseBrand()
                    }
                    Text("Availability unavailable").font(PulseTheme.pageTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text("Pulse needs a current training plan to show fixed commitments.")
                        .font(.body).foregroundStyle(PulseTheme.muted)
                    Button("Reload training plan") { Task { await workout.load() } }
                        .buttonStyle(PulseSecondaryButtonStyle())
                    Spacer()
                }
                .padding(20).frame(
                    maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
                )
                .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            }
        }
        .sheet(item: $options) { options in
            SavedAvailabilityOptionsView(options: options).environment(
                \.dynamicTypeSize, dynamicTypeSize)
        }
    }

    private func context() throws -> DurableAvailabilityContext {
        guard workout.hasCurrentTrainingPlan, let state = workout.planningSnapshot,
            let plan = workout.plannedWeek
        else {
            throw WorkoutError("training-plan-unavailable", "Reload the saved training plan.")
        }
        let clock = try EvidenceInstant(date: SyntheticTrainingWeek.clock(for: plan.items))
        let commitments = try SyntheticTrainingWeek.acceptedCommitments(plan.items)
        var examples = SyntheticTrainingWeek.exampleCommitments
        #if DEBUG
            if CommandLine.arguments.contains("--ui-test-availability-carry") {
                examples.append(
                    PlannerCommitment(
                        id: "sample-carry-in", start: "2035-02-18T23:30",
                        end: "2035-02-19T00:30"))
            }
        #endif
        let sampleCommitments = try examples.map { item in
            try PlannerCommitment(
                id: item.id, start: item.start, end: item.end,
                startUTC: TrainingPlanner.utcTimestamp(
                    TrainingPlanner.resolveLocal(item.start, timeZone: state.timeZone)),
                endUTC: TrainingPlanner.utcTimestamp(
                    TrainingPlanner.resolveLocal(item.end, timeZone: state.timeZone)))
        }
        return try DurableAvailabilityContext(
            reference: clock, timeZone: state.timeZone,
            accepted: commitments + sampleCommitments, savedPlannerWeekStart: state.weekStart)
    }

    private func preview(_ selection: ManualAvailabilityWeek, clock: EvidenceInstant) {
        guard let state = workout.planningSnapshot, let plan = workout.plannedWeek,
            let context = try? context()
        else { return }
        let sameWeek = selection.week.firstDay == state.weekStart
        let reserved = sameWeek ? plan.items.filter { !$0.isCancelled } : []
        let remaining = TrainingKind.allCases.flatMap { kind in
            state.requests.filter { $0.kind == kind }.dropFirst(
                reserved.filter {
                    $0.session.activity == kind.workoutActivity
                }.count)
        }
        let strength = SyntheticTrainingWeek.orderedStrength(in: plan.items).last
        let lastFocus = strength?.session.strengthFocus.flatMap(StrengthSequence.init(rawValue:))
        let cutoff = strength.flatMap { try? EvidenceInstant($0.session.end) }
        options = SavedAvailabilityOptions(
            source: selection, clock: clock, commitments: context.accepted,
            calendar: context.calendar, requests: remaining,
            focus: lastFocus?.next ?? state.nextStrength,
            strengthNotBefore: cutoff)
    }
}

@MainActor
private struct SavedAvailabilityOptionsView: View {
    let options: SavedAvailabilityOptions
    @Environment(\.dismiss) private var dismiss
    @State private var result: TrainingPlannerResult?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Text("Close").font(.body.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("availability-options-close")
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(DurableAvailabilityFormat.weekLabel(options.source.week))
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                    Text("Training options").font(PulseTheme.pageTitle).accessibilityAddTraits(
                        .isHeader)
                    Text("From your saved windows and the sample week’s known commitments.")
                        .font(.body).foregroundStyle(PulseTheme.muted)
                    if let failure {
                        Text(failure).font(.body.weight(.medium)).foregroundStyle(PulseTheme.danger)
                            .accessibilityIdentifier("availability-options-error")
                    } else if let result {
                        outcome(result)
                    } else {
                        ProgressView("Comparing confirmed windows…")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .task {
            do {
                let snapshot = options
                result = try await Task.detached(priority: .userInitiated) { try snapshot.solve() }
                    .value
            } catch let error as TrainingPlannerError { failure = error.message } catch {
                failure = "Pulse could not check options for these windows."
            }
        }
    }

    private func outcome(_ result: TrainingPlannerResult) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if options.requests.isEmpty {
                Text("No remaining session requests.").accessibilityIdentifier(
                    "availability-options-empty")
            } else if result.placements.isEmpty {
                Text("No sessions fit the confirmed windows.").accessibilityIdentifier(
                    "availability-options-empty")
            } else {
                Text("\(result.placements.count) of \(options.requests.count) sessions fit")
                    .font(.body.weight(.semibold)).accessibilityIdentifier(
                        "availability-options-count")
            }
            ForEach(result.placements, id: \.requestID) { option in
                VStack(alignment: .leading, spacing: 6) {
                    PulseRule()
                    Text(
                        option.strengthLabel.map { $0.rawValue.capitalized + " strength" }
                            ?? DurableAvailabilityFormat.kind(option.kind)
                    )
                    .font(.body.weight(.semibold))
                    Text(
                        DurableAvailabilityFormat.dateLabel(
                            String(option.localStart.prefix(10)), zone: options.source.week.timeZone
                        ))
                    Text(
                        String(option.localStart.suffix(5)) + "–"
                            + String(option.localEnd.suffix(5))
                    )
                    .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityIdentifier(
                    "availability-option-" + option.requestID)
            }
            if result.searchLimited {
                Text("Search reached its limit. Pulse verified the options shown.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
            }
            Text("Preview only. Your saved training plan stays as it was.")
                .font(.subheadline).foregroundStyle(PulseTheme.muted)
                .accessibilityIdentifier("availability-options-provisional")
        }
    }
}
