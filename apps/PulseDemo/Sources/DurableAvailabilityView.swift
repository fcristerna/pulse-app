import SwiftUI

private extension DurableAvailabilityChange {
    func bridgeDraft() -> ManualAvailabilityDraft {
        switch kind {
        case .confirm: .confirm(report: report!, expectedRevision: expectedRevision)
        case .correct: .correct(report: report!, expectedRevision: expectedRevision!)
        case .remove: .remove(day: day, expectedRevision: expectedRevision!)
        }
    }
}

private struct DurableReportAction: Identifiable {
    let id = UUID()
    let state: ManualAvailabilityDayState
    let draft: ManualAvailabilityDraft
    let noTime: Bool
    init(state: ManualAvailabilityDayState, noTime: Bool) throws {
        self.state = state; self.noTime = noTime
        draft = try
            (noTime
            ? DurableAvailabilityChange.noTime(state) : DurableAvailabilityChange.remove(state))
            .bridgeDraft()
    }
}

@MainActor
struct DurableAvailabilityView: View {
    @ObservedObject var model: ManualAvailabilityModel
    let context: DurableAvailabilityContext
    let onBack: () -> Void
    var onPreviewSavedWeek: ((ManualAvailabilityWeek, EvidenceInstant) -> Void)? = nil
    var onOpenSavedPlan: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var offset = 0
    @State private var windowEditor: DurableAvailabilityWindowEdit?
    @State private var reportAction: DurableReportAction?
    @State private var lastReceipt: ManualAvailabilityReceipt?
    @State private var localError: String?

    private var selectedWeek: RollingTrainingWeek? { try? context.week(offset: offset) }
    private var busy: Bool { model.isLoading || model.isSaving }
    private var loadedWeek: ManualAvailabilityWeek? {
        guard let desired = selectedWeek, let value = model.week,
            value.week.firstDay == desired.firstDay,
            value.week.timeZone.utf8.elementsEqual(desired.timeZone.utf8)
        else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isSaving, action: onBack)
                Spacer(minLength: 8); PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    introduction
                    if let selectedWeek {
                        weekNavigation(selectedWeek)
                        calendarAndCommitments(selectedWeek)
                        sourceStatus(selectedWeek)
                        if let week = loadedWeek {
                            VStack(alignment: .leading, spacing: 22) {
                                Text("By date").font(PulseTheme.sectionTitle)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(Array(week.days.enumerated()), id: \.offset) { _, state in
                                    dayCard(state)
                                }
                            }
                            if let onPreviewSavedWeek, !model.requiresReload {
                                Button("Preview from saved availability") {
                                    onPreviewSavedWeek(week, context.minimumPreviewClock(for: week))
                                }
                                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                                .accessibilityIdentifier("availability-preview-saved")
                                Text(
                                    "This preview uses your saved availability. Open the saved training plan to manage accepted sessions."
                                )
                                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                                    horizontal: false, vertical: true)
                            }
                        }
                        if onOpenSavedPlan != nil
                            && selectedWeek.firstDay == context.savedPlannerWeekStart
                        {
                            Button("Open saved training plan") { onOpenSavedPlan?() }
                                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                                .accessibilityIdentifier("availability-open-saved-plan")
                        }
                        Button("Reload this week") { Task { await model.load(selectedWeek) } }
                            .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                            .accessibilityIdentifier("availability-reload")
                    } else {
                        Text("Week unavailable").font(PulseTheme.sectionTitle)
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("availability-week-scroll").id(offset)
        }
        .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper).privacySensitive()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: selectedWeek?.firstDay) { if let selectedWeek { await model.load(selectedWeek) } }
        .sheet(item: $windowEditor) { selection in
            if let week = selectedWeek {
                DurableAvailabilityWindowEditor(model: model, selection: selection, week: week) {
                    receipt in
                    lastReceipt = receipt; windowEditor = nil
                }
                .environment(\.dynamicTypeSize, dynamicTypeSize)
            }
        }
        .sheet(item: $reportAction) { selection in
            if let week = selectedWeek {
                DurableAvailabilityReportConfirmation(
                    model: model, selection: selection, week: week
                ) { receipt in
                    lastReceipt = receipt; reportAction = nil
                }
                .environment(\.dynamicTypeSize, dynamicTypeSize)
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text("Manual availability").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            Text("Confirm the dates you know. A saved window applies to its date only.")
                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            Text(
                "Reference: "
                    + DurableAvailabilityFormat.instant(
                        context.reference.original, zone: context.timeZone) + " · "
                    + context.timeZone
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true
            )
            .accessibilityIdentifier("availability-reference")
        }
    }
    private func weekNavigation(_ week: RollingTrainingWeek) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(DurableAvailabilityFormat.weekLabel(week)).font(PulseTheme.sectionTitle)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                    "availability-week-range")
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    previousWeek; nextWeek
                }
            } else {
                HStack(spacing: 12) {
                    previousWeek; Spacer(minLength: 0); nextWeek
                }
            }
            if offset != 0 {
                Button("This week") {
                    offset = 0; localError = nil
                }.buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                    .accessibilityIdentifier("availability-this-week")
            }
        }
    }
    private var previousWeek: some View {
        Button {
            offset -= 1; localError = nil
        } label: {
            Label("Previous week", systemImage: "chevron.left")
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || offset == -1)
        .accessibilityIdentifier("availability-previous-week")
    }
    private var nextWeek: some View {
        Button {
            offset += 1; localError = nil
        } label: {
            Label("Next week", systemImage: "chevron.right")
        }
        .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || offset == 1)
        .accessibilityIdentifier("availability-next-week")
    }
    @ViewBuilder private func sourceStatus(_ week: RollingTrainingWeek) -> some View {
        if let receipt = lastReceipt, week.days.contains(receipt.day) {
            Text(
                "Saved for "
                    + DurableAvailabilityFormat.dateLabel(receipt.day, zone: context.timeZone) + "."
            )
            .font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("availability-save-feedback")
        }
        if let error = model.committedRefreshError {
            VStack(alignment: .leading, spacing: 8) {
                Text("Saved · reload needed").font(.body.weight(.semibold)).accessibilityIdentifier(
                    "availability-committed-refresh")
                errorText(error)
            }
        } else if let error = model.loadError {
            errorText(error)
        } else if model.isLoading && loadedWeek == nil {
            ProgressView("Reading saved availability…")
        } else if loadedWeek == nil {
            Text("Availability unavailable").font(PulseTheme.sectionTitle).accessibilityIdentifier(
                "availability-unavailable")
            if let error = model.saveError { errorText(error) }
        } else if let value = loadedWeek, value.days.allSatisfy({ $0.latestRevision == nil }) {
            Text("No confirmations recorded for these dates.").font(.body).foregroundStyle(
                PulseTheme.muted
            )
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                "availability-empty-week")
        }
        if let localError { errorText(localError) }
    }
    private func calendarAndCommitments(_ week: RollingTrainingWeek) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(
                context.calendar.outcome == .notRequested
                    ? "Calendar not connected" : "Supplied calendar context"
            )
            .font(.body.weight(.medium)).accessibilityIdentifier("availability-calendar-state")
            Text("Existing commitments stay fixed when availability changes.").font(.subheadline)
                .foregroundStyle(PulseTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            let items = context.commitments(in: week)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let start = item.startUTC, let end = item.endUTC {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Fixed commitment").font(.body.weight(.medium))
                        Text(DurableAvailabilityFormat.instant(start, zone: context.timeZone)).font(
                            .body
                        ).monospacedDigit()
                            .accessibilityIdentifier("availability-fixed-start-" + item.id)
                        Text(
                            "Until "
                                + DurableAvailabilityFormat.instant(end, zone: context.timeZone)
                        ).font(.body).monospacedDigit()
                            .accessibilityIdentifier("availability-fixed-end-" + item.id)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func dayCard(_ state: ManualAvailabilityDayState) -> some View {
        let editable = state.day >= context.referenceDay
        return VStack(alignment: .leading, spacing: 14) {
            Text(DurableAvailabilityFormat.dateLabel(state.day, zone: state.timeZone)).font(
                .body.weight(.semibold)
            )
            .accessibilityIdentifier("availability-day-" + state.day)
            Text(
                state.isExplicitlyEmpty
                    ? "Saved: no time confirmed"
                    : state.isConfirmed ? "Saved time windows" : "Availability unconfirmed"
            )
            .font(.body).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                "availability-day-state-" + state.day)
            if let revision = state.latestRevision {
                Text(
                    (revision.isRemoved ? "Removed report · revision " : "Saved revision ")
                        + String(revision.revision)
                )
                .font(.subheadline).foregroundStyle(PulseTheme.muted).accessibilityIdentifier(
                    "availability-day-revision-" + state.day)
            }
            if let report = state.report {
                ForEach(Array(report.windows.enumerated()), id: \.offset) { _, window in
                    windowRow(window, state: state, editable: editable)
                }
            }
            if editable {
                Button("Confirm a window") {
                    model.clearSaveError(); localError = nil;
                    windowEditor = DurableAvailabilityWindowEdit(state: state)
                }
                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || model.requiresReload)
                .accessibilityIdentifier("availability-add-window-" + state.day)
                if !state.isExplicitlyEmpty {
                    Button("Confirm no time") { openReportAction(state, noTime: true) }
                        .font(.body.weight(.medium)).buttonStyle(.plain).frame(minHeight: 44)
                        .disabled(busy || model.requiresReload)
                        .accessibilityIdentifier("availability-no-time-" + state.day)
                }
                if state.isConfirmed {
                    Button("Remove report") { openReportAction(state, noTime: false) }
                        .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(
                            PulseTheme.danger
                        ).frame(minHeight: 44)
                        .disabled(busy || model.requiresReload).accessibilityIdentifier(
                            "availability-remove-report-" + state.day)
                }
            } else {
                Text("Past date · read only here").font(.subheadline).foregroundStyle(
                    PulseTheme.muted)
            }
            PulseRule()
        }
    }
    private func windowRow(
        _ window: ManualAvailabilityWindow, state: ManualAvailabilityDayState, editable: Bool
    ) -> some View {
        let key = DurableAvailabilityFormat.windowKey(day: state.day, id: window.id)
        let midnight =
            (try? EvidenceInstant(window.end))
            == (try? ManualAvailabilityCalendar.bounds(state.day, zone: state.timeZone).end)
        return VStack(alignment: .leading, spacing: 8) {
            Text(
                DurableAvailabilityFormat.sourceTime(window.start, zone: state.timeZone) + "–"
                    + DurableAvailabilityFormat.sourceTime(window.end, zone: state.timeZone)
                    + (midnight ? " (next day)" : "")
            )
            .font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("availability-window-time-" + key)
            Text(window.kinds.map(DurableAvailabilityFormat.kind).joined(separator: ", "))
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            if editable {
                Button("Edit saved window") {
                    model.clearSaveError();
                    windowEditor = DurableAvailabilityWindowEdit(state: state, original: window)
                }
                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy || model.requiresReload)
                .accessibilityIdentifier("availability-edit-window-" + key)
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier(
            "availability-window-" + key)
    }
    private func openReportAction(_ state: ManualAvailabilityDayState, noTime: Bool) {
        model.clearSaveError(); localError = nil
        do { reportAction = try DurableReportAction(state: state, noTime: noTime) } catch {
            localError =
                (error as? WorkoutError)?.message
                ?? "Reopen the current source date before changing it."
        }
    }
    private func errorText(_ value: String) -> some View {
        Text(value).font(.body).foregroundStyle(PulseTheme.danger).fixedSize(
            horizontal: false, vertical: true
        )
        .accessibilityIdentifier("availability-source-error")
    }
}

@MainActor
private struct DurableAvailabilityWindowEditor: View {
    @ObservedObject var model: ManualAvailabilityModel
    let selection: DurableAvailabilityWindowEdit
    let week: RollingTrainingWeek
    let onSaved: (ManualAvailabilityReceipt) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: String
    @State private var end: String
    @State private var midnight: Bool
    @State private var kinds: Set<TrainingKind>
    @State private var confirmed = false
    @State private var submission: ManualAvailabilityDraft?
    @State private var localError: String?
    @State private var confirmClose = false
    @FocusState private var focused: Field?
    private enum Field: Hashable { case start, end }

    init(
        model: ManualAvailabilityModel, selection: DurableAvailabilityWindowEdit,
        week: RollingTrainingWeek,
        onSaved: @escaping (ManualAvailabilityReceipt) -> Void
    ) {
        self.model = model; self.selection = selection; self.week = week; self.onSaved = onSaved
        _start = State(initialValue: selection.initialStart);
        _end = State(initialValue: selection.initialEnd)
        _midnight = State(initialValue: selection.initiallyEndsAtMidnight)
        _kinds = State(initialValue: Set(selection.original?.kinds ?? TrainingKind.allCases))
    }
    private var unconfirmed: Bool {
        if let submission, case .unconfirmed = model.draftStatus(submission.id) {
            true
        } else {
            false
        }
    }
    private var currentSource: ManualAvailabilityDayState? {
        model.week?.days.first { $0.day == selection.state.day }
    }
    private var sourceChanged: Bool {
        guard let value = currentSource else { return true }
        return value.latestRevision?.revision != selection.state.latestRevision?.revision
            || !value.timeZone.utf8.elementsEqual(selection.state.timeZone.utf8)
    }
    private var busy: Bool { model.isLoading || model.isSaving }
    private var locked: Bool { busy || unconfirmed }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Sample data only").font(.subheadline).foregroundStyle(
                                PulseTheme.muted)
                            Text(
                                DurableAvailabilityFormat.dateLabel(
                                    selection.state.day, zone: selection.state.timeZone)
                            )
                            .font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                            timeField(
                                "Start time", text: $start, field: .start,
                                id: "availability-window-start")
                            if midnight {
                                Text("Ends at 00:00 on the next day").font(.body)
                                    .accessibilityIdentifier("availability-window-midnight-value")
                            } else {
                                timeField(
                                    "End time", text: $end, field: .end,
                                    id: "availability-window-end")
                            }
                            Toggle("Ends at next midnight", isOn: $midnight).tint(PulseTheme.ink)
                                .accessibilityIdentifier("availability-window-midnight")
                            Text("24-hour time, HH:mm · " + selection.state.timeZone).font(
                                .subheadline
                            ).foregroundStyle(PulseTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(TrainingKind.allCases, id: \.rawValue) { kind in
                                Toggle(
                                    DurableAvailabilityFormat.kind(kind),
                                    isOn: Binding(
                                        get: { kinds.contains(kind) },
                                        set: { selected in
                                            if selected {
                                                kinds.insert(kind)
                                            } else {
                                                kinds.remove(kind)
                                            }; resetConfirmation()
                                        })
                                ).tint(PulseTheme.ink).accessibilityIdentifier(
                                    "availability-window-kind-" + kind.rawValue)
                            }
                            Toggle("I can train during this window", isOn: $confirmed).tint(
                                PulseTheme.ink
                            )
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                                "availability-window-confirmed")
                            Text("Other saved windows for this date stay in place.").font(
                                .subheadline
                            ).foregroundStyle(PulseTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .disabled(locked)
                        .padding(20)
                        VStack(alignment: .leading, spacing: 16) {
                            if unconfirmed {
                                Text("Operation unconfirmed").font(.body.weight(.semibold))
                                    .accessibilityIdentifier("availability-editor-unconfirmed")
                                Text(
                                    "The entered draft is retained. Retry it unchanged to recover the original receipt."
                                )
                                .font(.body).fixedSize(horizontal: false, vertical: true)
                            }
                            if sourceChanged && !unconfirmed && !model.isSaving {
                                Text(
                                    "The saved availability needs to be reloaded or has changed. Your entered draft is still here."
                                )
                                .font(.body).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("availability-editor-conflict")
                            }
                            if let error = localError ?? model.saveError {
                                Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                    horizontal: false, vertical: true
                                )
                                .accessibilityIdentifier("availability-editor-error").id(
                                    "availability-editor-error")
                            }
                            if model.requiresReload || sourceChanged || unconfirmed {
                                Button("Reload saved availability") {
                                    Task { await model.load(week) }
                                }
                                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                                .accessibilityIdentifier("availability-editor-reload")
                                Button("Return to saved date") { confirmClose = true }
                                    .buttonStyle(.plain).frame(minHeight: 44).disabled(busy)
                                    .accessibilityIdentifier("availability-editor-return")
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20)
                    }
                    .accessibilityIdentifier("availability-editor-scroll")
                    .onChange(of: model.saveError) { _, error in
                        if error != nil {
                            proxy.scrollTo("availability-editor-error", anchor: .bottom)
                        }
                    }
                    .onChange(of: localError) { _, error in
                        if error != nil {
                            proxy.scrollTo("availability-editor-error", anchor: .bottom)
                        }
                    }
                }
                PulseRule()
                Button {
                    focused = nil
                    Task { await submit() }
                } label: {
                    Text(
                        model.isSaving
                            ? "Confirming…" : unconfirmed ? "Retry unchanged" : "Confirm window")
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(
                    busy || model.requiresReload
                        || (!unconfirmed
                            && (sourceChanged || !confirmed || start.isEmpty
                                || (!midnight && end.isEmpty) || kinds.isEmpty))
                )
                .accessibilityIdentifier("availability-window-save").padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper)
            .navigationTitle(
                selection.original == nil ? "Confirm availability" : "Edit saved window"
            ).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if unconfirmed {
                            confirmClose = true
                        } else {
                            model.clearSaveError(); dismiss()
                        }
                    }
                    .disabled(model.isSaving).accessibilityIdentifier("availability-window-cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer();
                    Button("Done") { focused = nil }.accessibilityIdentifier(
                        "availability-keyboard-done")
                }
            }
        }
        .tint(PulseTheme.ink).interactiveDismissDisabled(model.isSaving || unconfirmed)
        .onChange(of: start) { _, _ in resetConfirmation() }
        .onChange(of: end) { _, _ in resetConfirmation() }
        .onChange(of: midnight) { _, _ in resetConfirmation() }
        .confirmationDialog(
            "Close this retained draft?", isPresented: $confirmClose, titleVisibility: .visible
        ) {
            Button("Close draft and show saved date", role: .destructive) {
                model.clearSaveError(); dismiss()
            }
            .accessibilityIdentifier("availability-close-retained-draft")
            Button("Keep draft", role: .cancel) {}
        } message: {
            Text(
                unconfirmed
                    ? "The operation may already be saved. Reload the source before starting another change."
                    : "Your entered changes will be discarded. The saved source is kept.")
        }
    }
    private func submit() async {
        localError = nil
        if unconfirmed, let submission {
            if let receipt = await model.save(submission) { onSaved(receipt) }
            return
        }
        do {
            let change = try selection.change(
                start: start, end: end, nextMidnight: midnight,
                kinds: TrainingKind.allCases.filter { kinds.contains($0) }, confirmed: confirmed)
            if var current = submission {
                current.report = change.report; submission = current
            } else {
                submission = change.bridgeDraft()
            }
            if let submission, let receipt = await model.save(submission) { onSaved(receipt) }
        } catch {
            localError =
                (error as? WorkoutError)?.message ?? (error as? TrainingPlannerError)?.message
                ?? "Check the entered time window."
        }
    }
    private func resetConfirmation() {
        confirmed = false; localError = nil; if !unconfirmed { model.clearSaveError() }
    }
    private func timeField(_ title: String, text: Binding<String>, field: Field, id: String)
        -> some View
    {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.body.weight(.semibold))
            TextField("HH:mm", text: text).font(.body).monospacedDigit().keyboardType(
                .numbersAndPunctuation
            )
            .textInputAutocapitalization(.never).autocorrectionDisabled().focused(
                $focused, equals: field
            )
            .padding(14).frame(minHeight: 52).background(
                PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PulseTheme.rule, lineWidth: 1))
            .accessibilityLabel(title + ", 24-hour time").accessibilityIdentifier(id)
        }
    }
}

@MainActor
private struct DurableAvailabilityReportConfirmation: View {
    @ObservedObject var model: ManualAvailabilityModel
    let selection: DurableReportAction
    let week: RollingTrainingWeek
    let onSaved: (ManualAvailabilityReceipt) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClose = false
    private var unconfirmed: Bool {
        if case .unconfirmed = model.draftStatus(selection.draft.id) { true } else { false }
    }
    private var sourceChanged: Bool {
        model.week?.days.first { $0.day == selection.state.day }?.latestRevision?.revision
            != selection.state.latestRevision?.revision
    }
    private var busy: Bool { model.isSaving || model.isLoading }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(selection.noTime ? "Confirm no time?" : "Remove this date’s report?")
                            .font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                        Text(
                            DurableAvailabilityFormat.dateLabel(
                                selection.state.day, zone: selection.state.timeZone)
                        )
                        .font(.body.weight(.medium)).accessibilityIdentifier(
                            "availability-action-day")
                        Text(
                            selection.noTime
                                ? "This saves an explicit no-time report for this date. It replaces any current windows for the date."
                                : "This returns the date to unconfirmed. Earlier saved versions are kept locally."
                        )
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("availability-action-consequence")
                        Text("Existing training plans and appointments stay fixed.").font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                        if unconfirmed {
                            Text(
                                "Operation unconfirmed. Retry this exact action to recover its receipt."
                            ).font(.body.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("availability-action-unconfirmed")
                        }
                        if let error = model.saveError {
                            Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                horizontal: false, vertical: true
                            ).accessibilityIdentifier("availability-action-error")
                        }
                        if model.requiresReload || sourceChanged {
                            Button("Reload saved availability") { Task { await model.load(week) } }
                                .buttonStyle(PulseSecondaryButtonStyle()).disabled(busy)
                                .accessibilityIdentifier("availability-action-reload")
                            Text(
                                "Reopen the saved date to prepare a new action if its revision changed."
                            )
                            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity)
                }
                .accessibilityIdentifier("availability-action-scroll")
                PulseRule()
                Button {
                    Task { if let receipt = await model.save(selection.draft) { onSaved(receipt) } }
                } label: {
                    Text(
                        model.isSaving
                            ? "Confirming…"
                            : unconfirmed
                                ? "Retry unchanged"
                                : selection.noTime ? "Confirm no time" : "Remove report")
                }
                .buttonStyle(PulsePrimaryButtonStyle()).disabled(
                    busy || model.requiresReload || (sourceChanged && !unconfirmed)
                )
                .accessibilityIdentifier("availability-action-confirm").padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .foregroundStyle(PulseTheme.ink).background(PulseTheme.paper)
            .navigationTitle(selection.noTime ? "Confirm date" : "Remove report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if unconfirmed {
                            confirmClose = true
                        } else {
                            model.clearSaveError(); dismiss()
                        }
                    }
                    .disabled(model.isSaving).accessibilityIdentifier("availability-action-cancel")
                }
            }
        }
        .tint(PulseTheme.ink).interactiveDismissDisabled(model.isSaving || unconfirmed)
        .confirmationDialog(
            "Close with an unconfirmed operation?", isPresented: $confirmClose,
            titleVisibility: .visible
        ) {
            Button("Close and reload later", role: .destructive) { dismiss() }
            Button("Keep action", role: .cancel) {}
        } message: {
            Text(
                "The operation may already be saved. Reload the source before starting another change."
            )
        }
    }
}
