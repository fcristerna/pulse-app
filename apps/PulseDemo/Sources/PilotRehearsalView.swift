import SwiftUI
import UIKit

@MainActor
struct PilotRehearsalView: View {
    @ObservedObject var model: PilotRehearsalModel
    let onBack: () -> Void

    @State private var editingDay: String?
    @State private var showingControls = false
    @State private var confirmation: PilotConfirmation?
    @State private var feedback: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isBusy: Bool { model.isLoading || model.isSaving }
    private var nextDay: String? { model.state?.week.rows.first { $0.record == nil }?.morningDay }

    var body: some View {
        Group {
            if let day = editingDay {
                SleepEnergyEditor(
                    model: model, day: day,
                    existing: model.state?.week.rows.first { $0.morningDay == day }?.record,
                    onBack: { editingDay = nil },
                    onSaved: {
                        feedback = "Sample check-in saved."
                        editingDay = nil
                    }
                )
                .id(day)
            } else if showingControls {
                dataControls
            } else {
                overview
            }
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .privacySensitive()
        .task { if model.state == nil { await model.load() } }
        .sheet(item: $confirmation) { selected in
            confirmationSheet(selected)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .presentationDetents(
                    dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        }
        .onChange(of: feedback) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            navigation(action: onBack)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        sampleContext
                        Text("Private pilot rehearsal").font(PulseTheme.pageTitle)
                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(
                                .isHeader)
                        Text(
                            PilotPresentation.range(
                                start: model.weekStart, end: model.weekEnd, zone: model.timeZone)
                        )
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                        Text(
                            "Practice seven morning check-ins and local recovery with generated records."
                        )
                        .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    feedbackAndError
                    if let state = model.state {
                        Text("\(state.checkInCount) of 7 sample mornings recorded")
                            .font(PulseTheme.sectionTitle).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("pilot-progress")
                        if let nextDay {
                            Button(
                                state.checkInCount == 0
                                    ? "Record first sample morning" : "Record next sample morning"
                            ) {
                                feedback = nil; editingDay = nextDay
                            }
                            .buttonStyle(PulsePrimaryButtonStyle()).disabled(isBusy)
                            .accessibilityIdentifier("pilot-next-morning")
                        } else {
                            Text(
                                "Seven sample mornings recorded. Open a morning below to inspect or correct it."
                            )
                            .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        controlsEntry
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Sample mornings").font(PulseTheme.sectionTitle)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.bottom, 8)
                            ForEach(state.week.rows, id: \.morningDay) { row in
                                morningRow(row.morningDay, record: row.record)
                                PulseRule()
                            }
                        }
                    } else if model.isLoading {
                        ProgressView("Opening the rehearsal…").accessibilityIdentifier(
                            "pilot-loading")
                    } else {
                        Text("Rehearsal data unavailable").font(PulseTheme.sectionTitle)
                            .accessibilityIdentifier("pilot-unavailable")
                        reloadButton
                        controlsEntry
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("pilot-overview-scroll")
        }
    }

    private var dataControls: some View {
        VStack(spacing: 0) {
            navigation { showingControls = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        sampleContext
                        Text("Rehearsal data").font(PulseTheme.pageTitle).accessibilityAddTraits(
                            .isHeader)
                        Text("These controls apply to this generated rehearsal.")
                            .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                    }
                    feedbackAndError
                    activeSummary
                    recoverySummary
                    recoveryActions
                    eraseActions
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("pilot-controls-scroll")
        }
    }

    private func navigation(action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: isBusy, action: action)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
        }
    }

    private var sampleContext: some View {
        Text("Sample data only").font(.subheadline).foregroundStyle(PulseTheme.muted)
            .accessibilityIdentifier("pilot-sample-context")
    }

    @ViewBuilder private var feedbackAndError: some View {
        if let feedback {
            Label(feedback, systemImage: "checkmark.circle.fill").font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                    "pilot-action-feedback")
        }
        if let error = model.error {
            Text(error).font(.body).foregroundStyle(PulseTheme.danger).fixedSize(
                horizontal: false, vertical: true
            )
            .accessibilityIdentifier("pilot-error")
        }
        if isBusy {
            ProgressView(model.isSaving ? "Updating rehearsal data…" : "Reading rehearsal data…")
                .accessibilityIdentifier("pilot-busy")
        }
    }

    private var controlsEntry: some View {
        Button {
            feedback = nil; showingControls = true
        } label: {
            Label("Data controls", systemImage: "lock.doc").frame(
                maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("pilot-data-controls")
    }

    private var activeSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Active check-ins").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
            if let state = model.state {
                Text(
                    PilotPresentation.checkIns(state.checkInCount) + " · "
                        + PilotPresentation.revisions(state.revisionCount)
                )
                .font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pilot-active-summary")
            } else {
                Text("The active data could not be read. Its record count is unknown.")
                    .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("pilot-active-unknown")
                reloadButton
            }
        }
    }

    private var recoverySummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Encrypted recovery copy").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            Text(recoveryStatus).font(.body.weight(.medium)).fixedSize(
                horizontal: false, vertical: true
            )
            .accessibilityIdentifier("pilot-recovery-status")
            if let state = model.state, case .ready = state.recoveryState,
                let count = state.recoveryCheckInCount
            {
                Text(PilotPresentation.checkIns(count) + " in recovery copy").font(.body)
                    .monospacedDigit()
                    .accessibilityIdentifier("pilot-recovery-count")
            }
            Text(
                "Copies are encrypted locally for this installation. Erasing active check-ins keeps any recovery copy."
            )
            .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true)
        }
    }

    private var recoveryStatus: String {
        guard let state = model.state else { return "Recovery status unavailable" }
        switch state.recoveryState {
        case .missing: return "No recovery copy"
        case .ready: return "Recovery copy available"
        case .unreadable: return "Recovery copy unreadable"
        }
    }

    private var replacementRequired: Bool {
        guard let state = model.state else { return false }
        switch state.recoveryState {
        case .missing: return false
        case .ready, .unreadable: return true
        }
    }

    private var canRestore: Bool {
        guard let state = model.state, state.checkInCount == 0, case .ready = state.recoveryState
        else { return false }
        return true
    }

    private var recoveryMissing: Bool {
        guard let state = model.state else { return false }
        if case .missing = state.recoveryState { return true }
        return false
    }

    private var recoveryActions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(replacementRequired ? "Replace recovery copy" : "Create recovery copy") {
                if replacementRequired {
                    confirmation = .replaceRecovery
                } else {
                    run(.makeRecovery, message: "Encrypted recovery copy saved locally.")
                }
            }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(
                isBusy || model.state == nil || model.state?.checkInCount == 0
            )
            .accessibilityIdentifier("pilot-create-recovery")
            if model.state?.checkInCount == 0 {
                Text(
                    "Record at least one sample check-in before creating or replacing a recovery copy."
                )
                .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true
                )
                .accessibilityIdentifier("pilot-recovery-empty-reason")
            }
            Button("Restore recovery copy") { confirmation = .restore }
                .buttonStyle(PulseSecondaryButtonStyle())
                .disabled(isBusy || !canRestore)
                .accessibilityIdentifier("pilot-restore-recovery")
            if let state = model.state {
                if case .unreadable = state.recoveryState {
                    Text(
                        "This copy could not be read. Replace or erase it explicitly; it cannot be restored."
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("pilot-restore-reason")
                } else if state.recoveryAvailable && state.checkInCount > 0 {
                    Text("Restoring requires an empty active rehearsal.")
                        .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("pilot-restore-reason")
                } else if !state.recoveryAvailable {
                    Text("Create a recovery copy before restoring.")
                        .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("pilot-restore-reason")
                }
            } else {
                Text("Reload or erase the active rehearsal before restoring.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
            }
        }
    }

    private var eraseActions: some View {
        VStack(alignment: .leading, spacing: 14) {
            PulseRule()
            Text("Erase generated data").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                .isHeader)
            Button("Erase check-ins") { confirmation = .eraseCheckIns }
                .buttonStyle(PulseSecondaryButtonStyle())
                .disabled(isBusy || model.state?.checkInCount == 0)
                .accessibilityIdentifier("pilot-erase-checkins")
            Button("Erase recovery copy") { confirmation = .eraseRecovery }
                .buttonStyle(PulseSecondaryButtonStyle())
                .disabled(isBusy || recoveryMissing)
                .accessibilityIdentifier("pilot-erase-recovery")
        }
    }

    private var reloadButton: some View {
        Button("Reload rehearsal") { Task { await model.load() } }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(isBusy).accessibilityIdentifier(
                "pilot-reload")
    }

    private func morningRow(_ day: String, record: SleepEnergyRevision?) -> some View {
        let date = DiaryPresentation.dayLabel(day, zone: model.timeZone)
        let status =
            record.map { DiaryPresentation.energySummary($0.entry.energy) } ?? "Not recorded"
        return Button {
            feedback = nil; editingDay = day
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(date).font(.body.weight(.medium))
                    Text(status).font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(isBusy)
        .accessibilityLabel(date + ", " + status).accessibilityIdentifier("pilot-day-" + day)
    }

    private func confirmationSheet(_ selected: PilotConfirmation) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        sampleContext
                        Text(selected.title).font(PulseTheme.sectionTitle).accessibilityAddTraits(
                            .isHeader
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        Text(selected.consequence(state: model.state))
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pilot-confirm-consequence")
                        if let error = model.error {
                            Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity)
                }
                .accessibilityIdentifier("pilot-confirm-scroll")
                PulseRule()
                if selected.destructive {
                    Button(role: .destructive) {
                        confirm(selected)
                    } label: {
                        Text(model.isSaving ? "Updating…" : selected.actionTitle)
                            .font(.headline).foregroundStyle(PulseTheme.danger)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18).padding(.vertical, 14)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12).strokeBorder(
                                    PulseTheme.danger, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(isBusy)
                    .accessibilityIdentifier("pilot-confirm-" + selected.rawValue)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                } else {
                    Button(model.isSaving ? "Restoring…" : selected.actionTitle) {
                        confirm(selected)
                    }
                    .buttonStyle(PulsePrimaryButtonStyle()).disabled(isBusy)
                    .accessibilityIdentifier("pilot-confirm-" + selected.rawValue)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle("Confirm data action").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { confirmation = nil }.disabled(isBusy)
                        .accessibilityIdentifier("pilot-confirm-cancel")
                }
            }
        }
        .tint(PulseTheme.ink)
        .interactiveDismissDisabled(isBusy)
    }

    private func confirm(_ selected: PilotConfirmation) {
        Task {
            if await model.perform(selected.action) {
                confirmation = nil
                feedback = selected.successMessage
            }
        }
    }

    private func run(_ action: PilotDataAction, message: String) {
        feedback = nil
        Task { if await model.perform(action) { feedback = message } }
    }
}

private enum PilotConfirmation: String, Identifiable {
    case replaceRecovery = "replace-recovery", restore, eraseCheckIns = "erase-checkins",
        eraseRecovery = "erase-recovery"
    var id: String { rawValue }
    var destructive: Bool { self != .restore }

    var action: PilotDataAction {
        switch self {
        case .replaceRecovery: .makeRecovery
        case .restore: .restoreRecovery
        case .eraseCheckIns: .eraseCheckIns
        case .eraseRecovery: .eraseRecovery
        }
    }
    var title: String {
        switch self {
        case .replaceRecovery: "Replace the recovery copy?"
        case .restore: "Restore generated check-ins?"
        case .eraseCheckIns: "Erase active check-ins?"
        case .eraseRecovery: "Erase the recovery copy?"
        }
    }
    var actionTitle: String {
        switch self {
        case .replaceRecovery: "Replace recovery copy"
        case .restore: "Restore recovery copy"
        case .eraseCheckIns: "Erase check-ins"
        case .eraseRecovery: "Erase recovery copy"
        }
    }
    var successMessage: String {
        switch self {
        case .replaceRecovery: "Encrypted recovery copy replaced."
        case .restore: "Generated check-ins restored."
        case .eraseCheckIns: "Active rehearsal check-ins erased."
        case .eraseRecovery: "Recovery copy erased."
        }
    }
    func consequence(state: PilotVaultState?) -> String {
        switch self {
        case .replaceRecovery:
            guard let state else {
                return
                    "The existing recovery copy will be replaced by the active generated rehearsal."
            }
            let current =
                PilotPresentation.checkIns(state.checkInCount) + " and "
                + PilotPresentation.revisions(state.revisionCount)
            if case .unreadable = state.recoveryState {
                return
                    "An unreadable recovery copy exists; its check-in count is unknown. Replace it with the current "
                    + current + ". The previous copy will no longer be available."
            }
            let previous =
                state.recoveryCheckInCount.map { " with " + PilotPresentation.checkIns($0) } ?? ""
            return "Replace the existing recovery copy\(previous) with the current " + current
                + ". The previous copy will no longer be available."
        case .restore:
            let contents =
                state?.recoveryCheckInCount.map { PilotPresentation.checkIns($0, generated: true) }
                ?? "the saved generated check-ins"
            return "Restore " + contents
                + " into the empty active rehearsal. The encrypted recovery copy will remain available."
        case .eraseCheckIns:
            guard let state else {
                return
                    "The active rehearsal could not be read, so its record count is unknown. Erase its stored check-ins and revision history. The recovery-copy slot is kept."
            }
            let recovery: String
            switch state.recoveryState {
            case .ready: recovery = "The recovery copy is kept."
            case .missing: recovery = "No recovery copy exists."
            case .unreadable: recovery = "The unreadable recovery copy is kept."
            }
            return recovery + " Erase " + PilotPresentation.checkIns(state.checkInCount) + " and "
                + PilotPresentation.revisions(state.revisionCount) + "."
        case .eraseRecovery:
            guard let state else {
                return
                    "Erase the encrypted recovery-copy slot. Its contents could not be read. The active rehearsal is kept."
            }
            return "Erase the encrypted recovery copy. The active "
                + PilotPresentation.checkIns(state.checkInCount) + " and their revisions are kept."
        }
    }
}

private enum PilotPresentation {
    static func checkIns(_ count: Int, generated: Bool = false) -> String {
        "\(count) " + (generated ? "generated " : "") + (count == 1 ? "check-in" : "check-ins")
    }
    static func revisions(_ count: Int) -> String {
        "\(count) saved " + (count == 1 ? "revision" : "revisions")
    }
    static func range(start: String, end: String, zone: String) -> String {
        let first = DiaryPresentation.localDate(day: start, time: "12:00", zone: zone)
        let last = DiaryPresentation.localDate(day: end, time: "12:00", zone: zone)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone); formatter.dateFormat = "MMMM d"
        let beginning = formatter.string(from: first)
        formatter.dateFormat =
            String(start.prefix(7)) == String(end.prefix(7)) ? "d, yyyy" : "MMMM d, yyyy"
        return beginning + "–" + formatter.string(from: last)
    }
}
