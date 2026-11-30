import SwiftUI
import UIKit

@MainActor
struct SleepEnergyView: View {
    @ObservedObject var model: SleepEnergyLogModel
    @ObservedObject var pilotModel: PilotRehearsalModel
    let onBack: () -> Void

    @State private var editingDay: String?
    @State private var feedback: String?
    @State private var showingReview = false
    @State private var showingPilot = false

    private var today: SleepEnergyRevision? {
        model.snapshot?.rows.first { $0.morningDay == model.currentDay }?.record
    }

    var body: some View {
        Group {
            if let day = editingDay {
                SleepEnergyEditor(
                    model: model, day: day,
                    existing: model.snapshot?.rows.first { $0.morningDay == day }?.record,
                    onBack: { editingDay = nil },
                    onSaved: {
                        feedback = "Morning check-in saved."
                        editingDay = nil
                    }
                )
                .id(day)
            } else if showingPilot {
                PilotRehearsalView(model: pilotModel, onBack: { showingPilot = false })
            } else if showingReview {
                WeekReviewView(
                    model: model, feedback: feedback, onBack: { showingReview = false },
                    onOpenDay: { day in
                        feedback = nil; editingDay = day
                    })
            } else {
                overview
            }
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .task {
            if model.snapshot == nil { await model.load() }
        }
        .onChange(of: feedback) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(action: onBack)
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    introduction
                    if let feedback {
                        Label(feedback, systemImage: "checkmark.circle.fill")
                            .font(.body.weight(.medium)).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("diary-save-feedback")
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("diary-error")
                        Button("Reload check-ins") { Task { await model.load() } }
                            .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                                "diary-reload")
                    }
                    if model.isLoading && model.snapshot == nil {
                        ProgressView("Opening check-ins…")
                    } else if let week = model.snapshot {
                        Button(today == nil ? "Record this morning" : "Edit this morning") {
                            feedback = nil; editingDay = model.currentDay
                        }
                        .buttonStyle(PulsePrimaryButtonStyle()).accessibilityIdentifier(
                            "diary-today")
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("This week").font(PulseTheme.sectionTitle)
                                    .accessibilityAddTraits(.isHeader)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("Review") { showingReview = true }
                                    .font(.body.weight(.medium)).buttonStyle(.plain)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                                    .accessibilityLabel("Open Week in Review")
                                    .accessibilityIdentifier("week-in-review")
                            }
                            .padding(.bottom, 10)
                            Text(
                                "\(week.rows.filter { $0.record != nil }.count) check-ins recorded"
                            )
                            .font(.subheadline).foregroundStyle(PulseTheme.muted).padding(
                                .bottom, 10
                            )
                            .accessibilityIdentifier("diary-recorded-count")
                            ForEach(week.rows, id: \.morningDay) { row in
                                dayRow(day: row.morningDay, record: row.record)
                                PulseRule()
                            }
                        }
                    }
                    Button("Private pilot rehearsal") { showingPilot = true }
                        .buttonStyle(PulseSecondaryButtonStyle())
                        .accessibilityIdentifier("private-pilot-rehearsal")
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("diary-week-scroll")
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sample week · February 19–25, 2035").font(.subheadline).foregroundStyle(
                PulseTheme.muted
            )
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                "diary-sample-context")
            Text("Sleep & Energy").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            Text("Your morning energy and optional sleep-time estimates.")
                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func dayRow(day: String, record: SleepEnergyRevision?) -> some View {
        let upcoming = day > model.currentDay
        let status =
            record.map { DiaryPresentation.energySummary($0.entry.energy) }
            ?? (upcoming ? "Upcoming" : "Not recorded")
        let dateLabel = DiaryPresentation.dayLabel(day, zone: model.timeZone)
        let rowLabel = dateLabel + ", " + status
        let rowID = "diary-day-" + day
        let content = HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(dateLabel).font(.body.weight(day == model.currentDay ? .semibold : .regular))
                Text(status).font(.subheadline).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("diary-status-" + day)
            }
            .fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity, alignment: .leading)
            if !upcoming {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        if upcoming {
            content.accessibilityElement(children: .ignore).accessibilityLabel(rowLabel)
                .accessibilityIdentifier(rowID)
        } else {
            Button {
                feedback = nil; editingDay = day
            } label: {
                content
            }
            .buttonStyle(.plain).accessibilityIdentifier(rowID).accessibilityLabel(rowLabel)
            .accessibilityHint(
                record == nil ? "Record a morning check-in" : "Open and edit this check-in")
        }
    }
}

@MainActor
struct SleepEnergyEditor<Model: DiaryEditingModel>: View {
    @ObservedObject var model: Model
    let day: String
    let existing: SleepEnergyRevision?
    let onBack: () -> Void
    let onSaved: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var energy: Int?
    @State private var bedtime: String?
    @State private var wake: String?
    @State private var estimate: DiaryEstimateSelection?
    @State private var confirmDiscard = false

    init(
        model: Model, day: String, existing: SleepEnergyRevision?,
        onBack: @escaping () -> Void, onSaved: @escaping () -> Void
    ) {
        self.model = model; self.day = day; self.existing = existing
        self.onBack = onBack; self.onSaved = onSaved
        _energy = State(initialValue: existing?.entry.energy)
        _bedtime = State(initialValue: existing?.entry.estimatedBedtime)
        _wake = State(initialValue: existing?.entry.estimatedWakeTime)
    }

    private var hasChanges: Bool {
        energy != existing?.entry.energy || bedtime != existing?.entry.estimatedBedtime
            || wake != existing?.entry.estimatedWakeTime
    }

    private var estimatedWindowLabel: String? {
        guard let energy, let bedtime, let wake,
            let entry = try? SleepEnergyEntry(
                morningDay: day, timeZone: model.timeZone,
                energy: energy, estimatedBedtime: bedtime, estimatedWakeTime: wake),
            let raw = entry.estimatedWindowSeconds,
            let seconds = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        let minutes = NSDecimalNumber(decimal: seconds / 60).intValue
        if minutes < 1 { return "<1 min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(remainder) min" }
        if remainder == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remainder) min"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isSaving) {
                    if hasChanges { confirmDiscard = true } else { onBack() }
                }
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text("Morning check-in").font(PulseTheme.pageTitle).accessibilityAddTraits(
                            .isHeader)
                        Text(DiaryPresentation.dayLabel(day, zone: model.timeZone))
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("diary-entry-day")
                    }
                    energySection
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Sleep-time estimates").font(PulseTheme.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                        if let estimatedWindowLabel {
                            Text("Estimated window · " + estimatedWindowLabel)
                                .font(.body.weight(.medium)).fixedSize(
                                    horizontal: false, vertical: true
                                )
                                .accessibilityIdentifier("diary-estimated-window")
                        } else {
                            Text("Optional. Add either time, both, or leave them blank.")
                                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                                    horizontal: false, vertical: true)
                        }
                        estimateRow(.bedtime, value: bedtime)
                        PulseRule()
                        estimateRow(.wake, value: wake)
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                            horizontal: false, vertical: true
                        )
                        .accessibilityIdentifier("diary-editor-error")
                    }
                }
                .frame(maxWidth: 660, alignment: .leading).padding(20).frame(maxWidth: .infinity)
                .disabled(model.isSaving)
            }
            .accessibilityIdentifier("diary-editor-scroll")
            VStack(spacing: 0) {
                PulseRule()
                Button {
                    guard let energy else { return }
                    Task {
                        if await model.save(
                            day: day, energy: energy, bedtime: bedtime, wake: wake,
                            expectedVersion: existing?.revision)
                        {
                            onSaved()
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        if model.isSaving { ProgressView().tint(PulseTheme.actionInk) }
                        Text(
                            model.isSaving
                                ? "Saving…" : existing == nil ? "Save check-in" : "Save changes")
                    }
                }
                .buttonStyle(PulsePrimaryButtonStyle()).disabled(energy == nil || model.isSaving)
                .accessibilityIdentifier("diary-save")
                .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .background(PulseTheme.paper)
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .sheet(item: $estimate) { selection in
            DiaryEstimateEditor(
                field: selection.field, morningDay: day, timeZone: model.timeZone,
                initial: selection.initial
            ) { value in
                if selection.field == .bedtime { bedtime = value } else { wake = value }
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .confirmationDialog(
            "Discard check-in changes?", isPresented: $confirmDiscard, titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive, action: onBack)
            Button("Keep editing", role: .cancel) {}
        }
    }

    private var energySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How is your energy this morning?").font(PulseTheme.sectionTitle)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text("Self-reported, from 1 to 5. Use the same scale each morning.")
                .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                    horizontal: false, vertical: true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    ForEach(1...5, id: \.self) { energyButton($0, stacked: true) }
                }
            } else {
                HStack(alignment: .top, spacing: 7) {
                    ForEach(1...5, id: \.self) { energyButton($0, stacked: false) }
                }
            }
        }
    }

    private func energyButton(_ value: Int, stacked: Bool) -> some View {
        let selected = energy == value
        return Button {
            energy = value
        } label: {
            Group {
                if stacked {
                    HStack(spacing: 16) {
                        Text(String(value)).font(.title2).monospacedDigit()
                        Text(DiaryPresentation.energyAnchor(value)).font(.body)
                        Spacer(minLength: 4)
                        if selected {
                            Image(systemName: "checkmark").font(.body).accessibilityHidden(true)
                        }
                    }
                } else {
                    VStack(spacing: 5) {
                        Text(String(value)).font(.title2).monospacedDigit()
                        Text(DiaryPresentation.energyAnchor(value)).font(.caption)
                            .multilineTextAlignment(.center).fixedSize(
                                horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: stacked ? 64 : 75)
            .padding(.horizontal, stacked ? 14 : 3).padding(.vertical, 10)
            .background(
                selected ? PulseTheme.surface : .clear, in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10).strokeBorder(
                    selected ? PulseTheme.ink : PulseTheme.rule, lineWidth: selected ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("diary-energy-\(value)")
        .accessibilityLabel("\(value) of 5, " + DiaryPresentation.energyAnchor(value) + " energy")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func estimateRow(_ field: DiaryEstimateField, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(field.title).font(.body.weight(.semibold))
            Text(
                value.map { DiaryPresentation.estimateLabel($0, zone: model.timeZone) }
                    ?? "Not recorded"
            )
            .font(.body).monospacedDigit().foregroundStyle(PulseTheme.muted)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                "diary-" + field.rawValue + "-value")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { estimateActions(field, value: value) }
                VStack(alignment: .leading, spacing: 8) { estimateActions(field, value: value) }
            }
        }
    }

    @ViewBuilder private func estimateActions(_ field: DiaryEstimateField, value: String?)
        -> some View
    {
        Button(value == nil ? "Add estimate" : "Edit estimate") {
            estimate = DiaryEstimateSelection(field: field, initial: value)
        }
        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
            "diary-" + field.rawValue + "-edit"
        )
        .accessibilityLabel((value == nil ? "Add " : "Edit ") + field.title.lowercased())
        if value != nil {
            Button("Clear") { if field == .bedtime { bedtime = nil } else { wake = nil } }
                .buttonStyle(.plain).font(.body.weight(.medium)).frame(minHeight: 44)
                .accessibilityIdentifier("diary-" + field.rawValue + "-clear")
                .accessibilityLabel("Clear " + field.title.lowercased())
        }
    }
}

@MainActor
struct SleepEnergyTodaySummary: View {
    @ObservedObject var model: SleepEnergyLogModel
    let onOpen: () -> Void

    private var record: SleepEnergyRevision? {
        model.snapshot?.rows.first { $0.morningDay == model.currentDay }?.record
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                record.map { DiaryPresentation.energySummary($0.entry.energy) }
                    ?? "Morning check-in not recorded"
            )
            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                horizontal: false, vertical: true
            )
            .accessibilityIdentifier("today-diary-status")
            Button(action: onOpen) {
                Label("Sleep & Energy", systemImage: "sun.horizon").frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("sleep-energy")
        }
    }
}
