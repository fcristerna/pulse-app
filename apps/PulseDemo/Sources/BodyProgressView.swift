import Charts
import SwiftUI

@MainActor
struct BodyProgressView: View {
    @ObservedObject var model: BodyProgressModel
    let onBack: () -> Void
    var onOpenPhotos: ((SamplePhotoParentReference?, String, String) -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedID: String?
    @State private var editor: BodyEditorSelection?
    @State private var voidRequest: BodyVoidSelection?
    @State private var feedback: String?

    private var selected: BodyWeightRevision? {
        guard let selectedID else { return nil }
        return model.records.first { $0.entry.measurementID.utf8.elementsEqual(selectedID.utf8) }
    }

    var body: some View {
        Group {
            if let editor {
                BodyWeighInEditor(
                    model: model, selection: editor, onBack: { self.editor = nil },
                    onSaved: {
                        selectedID = editor.measurementID
                        feedback = editor.prior == nil ? "Weigh-in saved." : "Changes saved."
                        self.editor = nil
                    }
                )
                .id(editor.id)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        PulseBackButton {
                            if selectedID == nil { onBack() } else { selectedID = nil }
                        }
                        Spacer(minLength: 8)
                        PulseBrand()
                    }
                    .padding(.horizontal, 20).padding(.top, 6)
                    PulseRule()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Sample data only").font(.subheadline).foregroundStyle(
                                PulseTheme.muted
                            )
                            .accessibilityIdentifier("body-sample-context")
                            if let feedback {
                                Label(feedback, systemImage: "checkmark.circle.fill")
                                    .font(.body.weight(.medium)).fixedSize(
                                        horizontal: false, vertical: true
                                    )
                                    .accessibilityIdentifier("body-save-feedback")
                            }
                            if let error = model.error {
                                Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                    horizontal: false, vertical: true
                                )
                                .accessibilityIdentifier("body-error")
                            }
                            if let selected {
                                detail(selected)
                            } else if selectedID != nil {
                                Text("Weigh-in unavailable").font(PulseTheme.sectionTitle)
                                Text("Reload the saved readings to open this entry.")
                                    .foregroundStyle(PulseTheme.muted)
                                reloadButton
                            } else {
                                overview
                            }
                        }
                        .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                            maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("body-progress-scroll")
                    .id(selectedID.map { Data($0.utf8) } ?? Data("overview".utf8))
                }
            }
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink).privacySensitive()
        .task { await model.load() }
        .sheet(item: $voidRequest) { request in
            voidSheet(request.record).environment(\.dynamicTypeSize, dynamicTypeSize)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Body Progress").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            displayUnitMenu
            if model.isLoading && model.records.isEmpty {
                ProgressView("Reading weigh-ins…")
            } else if model.error != nil && model.records.isEmpty {
                Text("Body Progress unavailable").font(PulseTheme.sectionTitle)
                reloadButton
            } else if let latest = model.latest {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Latest weigh-in").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(displayAmount(latest)).font(
                        .system(.largeTitle, design: .serif, weight: .medium)
                    ).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                            "body-latest-value")
                    Text(
                        BodyProgressPresentation.date(latest.entry.measuredAt, zone: model.timeZone)
                    )
                    .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .accessibilityIdentifier("body-latest-measured-at")
                }
            } else {
                Text("No active weigh-ins recorded.").font(PulseTheme.sectionTitle)
                    .accessibilityIdentifier("body-empty")
                Text("Start with a dated scale reading.").font(.body).foregroundStyle(
                    PulseTheme.muted
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                model.clearError(); feedback = nil; editor = BodyEditorSelection(prior: nil)
            } label: {
                Label("Add weigh-in", systemImage: "plus")
            }
            .buttonStyle(PulsePrimaryButtonStyle()).disabled(
                model.isSaving || model.isLoading || model.needsReload
            )
            .accessibilityIdentifier("body-add-weigh-in")
            if !model.records.isEmpty {
                if !dynamicTypeSize.isAccessibilitySize { plot }
                VStack(alignment: .leading, spacing: 0) {
                    Text("History").font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 10)
                    Text(
                        "\(model.records.count) active \(model.records.count == 1 ? "weigh-in" : "weigh-ins")"
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).padding(.bottom, 10)
                    .accessibilityIdentifier("body-active-count")
                    ForEach(Array(model.records.reversed().enumerated()), id: \.offset) {
                        _, record in
                        historyRow(record)
                        PulseRule()
                    }
                }
                Text("Displays are rounded. History keeps each original number and unit.")
                    .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                        horizontal: false, vertical: true)
                reloadButton
            }
        }
    }

    private var displayUnitMenu: some View {
        Menu {
            Button("kg") { model.displayUnit = .kg }.accessibilityIdentifier("body-display-kg")
            Button("lb") { model.displayUnit = .lb }.accessibilityIdentifier("body-display-lb")
        } label: {
            Label(
                "Display unit: " + model.displayUnit.rawValue,
                systemImage: "chevron.up.chevron.down"
            )
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier("body-display-unit")
    }

    @ViewBuilder private var plot: some View {
        let window = BodyProgressPresentation.plotWindow(
            reference: model.referenceDate, minimum: model.minimumDate, zone: model.timeZone)
        let points = model.records.compactMap { record -> (date: Date, value: Double)? in
            guard let date = BodyProgressPresentation.instant(record.entry.measuredAt),
                date >= window.lowerBound, date < window.upperBound,
                let value = Double(model.displayValue(for: record)), value.isFinite
            else { return nil }
            return (date, value)
        }
        if let lowest = points.lazy.map({ $0.value }).min(),
            let highest = points.lazy.map({ $0.value }).max()
        {
            let padding = max((highest - lowest) * 0.2, model.displayUnit == .kg ? 1 : 2)
            VStack(alignment: .leading, spacing: 10) {
                Text("Observed weights").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                    .isHeader)
                Text("Last 30 days · " + model.displayUnit.rawValue).font(.subheadline)
                    .foregroundStyle(PulseTheme.muted)
                Chart {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        PointMark(
                            x: .value("Measured", point.date),
                            y: .value(model.displayUnit.rawValue, point.value)
                        )
                        .foregroundStyle(PulseTheme.ink).symbolSize(60)
                    }
                }
                .chartXScale(domain: window)
                .chartXScale(range: .plotDimension(padding: 8))
                .chartYScale(
                    domain: max(0, lowest - padding)...(highest + padding),
                    range: .plotDimension(padding: 10)
                )
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
                .frame(height: 180).environment(
                    \.timeZone, TimeZone(identifier: model.timeZone) ?? .gmt
                )
                .accessibilityHidden(true).accessibilityIdentifier("body-point-plot")
                Text("Open a history row for its original reading.").font(.subheadline)
                    .foregroundStyle(PulseTheme.muted)
            }
        }
    }

    private func historyRow(_ record: BodyWeightRevision) -> some View {
        Button {
            model.clearError(); feedback = nil; selectedID = record.entry.measurementID
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(displayAmount(record)).font(.body.weight(.semibold)).monospacedDigit()
                    Text(
                        BodyProgressPresentation.date(record.entry.measuredAt, zone: model.timeZone)
                    )
                    .font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("body-weigh-in-" + record.entry.measurementID)
    }

    private func detail(_ record: BodyWeightRevision) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Weigh-in").font(PulseTheme.pageTitle).accessibilityAddTraits(.isHeader)
            field(
                "Entered value", record.entry.value + " " + record.entry.unit.rawValue,
                id: "body-original-value")
            if record.entry.unit != model.displayUnit {
                field(
                    "Converted display (rounded)",
                    "≈ " + model.displayValue(for: record) + " " + model.displayUnit.rawValue,
                    id: "body-converted-value")
            }
            field(
                "Measured at",
                BodyProgressPresentation.date(record.entry.measuredAt, zone: record.entry.timeZone),
                id: "body-measured-detail")
            field("Source", "Entered manually", id: "body-source")
            field("Saved revision", String(record.revision), id: "body-revision")
            field(
                "Recorded update",
                BodyProgressPresentation.date(record.recordedAt.original, zone: model.timeZone),
                id: "body-recorded-detail")
            if let resolution = record.entry.resolution {
                field(
                    "Entered resolution", resolution + " " + record.entry.unit.rawValue,
                    id: "body-resolution")
            }
            if let device = record.entry.device {
                field("Scale / device", device, id: "body-device")
            }
            if let context = record.entry.context { field("Context", context, id: "body-context") }
            Button("Edit weigh-in") {
                model.clearError(); editor = BodyEditorSelection(prior: record)
            }
            .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isSaving)
            .accessibilityIdentifier("body-edit-weigh-in")
            if let onOpenPhotos,
                let parent = try? SamplePhotoParentReference(
                    kind: .bodyWeight, id: record.entry.measurementID,
                    revision: record.revision)
            {
                Button("Progress photos") {
                    onOpenPhotos(parent, record.entry.measuredDay, record.entry.timeZone)
                }
                .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                    "body-progress-photos")
            }
            Button("Remove weigh-in") {
                model.clearError(); voidRequest = BodyVoidSelection(record: record)
            }
            .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(PulseTheme.danger)
            .frame(minHeight: 44).disabled(model.isSaving).accessibilityIdentifier(
                "body-void-weigh-in")
        }
    }

    private func voidSheet(_ record: BodyWeightRevision) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Remove this weigh-in?").font(PulseTheme.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                        Text(record.entry.value + " " + record.entry.unit.rawValue).font(
                            .body.weight(.semibold)
                        ).monospacedDigit()
                        Text(
                            BodyProgressPresentation.date(
                                record.entry.measuredAt, zone: record.entry.timeZone)
                        )
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                        Text("Earlier edits stay in this sample store.")
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("body-void-consequence")
                        if let error = model.error {
                            Text(error).foregroundStyle(PulseTheme.danger)
                        }
                    }
                    .padding(20).frame(maxWidth: 660, alignment: .leading).frame(
                        maxWidth: .infinity)
                }
                .accessibilityIdentifier("body-void-scroll")
                PulseRule()
                Button(role: .destructive) {
                    Task {
                        if await model.void(record) {
                            voidRequest = nil; selectedID = nil; feedback = "Weigh-in removed."
                        }
                    }
                } label: {
                    Text(model.isSaving ? "Removing…" : "Remove weigh-in").font(.headline)
                        .foregroundStyle(PulseTheme.danger)
                        .padding(14).frame(maxWidth: .infinity, minHeight: 52)
                        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12).strokeBorder(
                                PulseTheme.danger, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(model.isSaving).accessibilityIdentifier(
                    "body-confirm-void"
                )
                .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle("Confirm removal").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { voidRequest = nil }.disabled(model.isSaving)
                        .accessibilityIdentifier("body-confirm-cancel")
                }
            }
        }
        .tint(PulseTheme.ink).interactiveDismissDisabled(model.isSaving)
    }

    private func displayAmount(_ record: BodyWeightRevision) -> String {
        let converted = record.entry.unit != model.displayUnit
        let displayed = model.displayValue(for: record)
        let rounded = Decimal(string: displayed) != Decimal(string: record.entry.value)
        return (converted || rounded ? "≈ " : "") + displayed + " " + model.displayUnit.rawValue
    }

    private func field(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline).foregroundStyle(PulseTheme.muted)
            Text(value).font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }

    private var reloadButton: some View {
        Button("Reload weigh-ins") { Task { await model.load() } }.buttonStyle(
            PulseSecondaryButtonStyle()
        )
        .disabled(model.isLoading || model.isSaving).accessibilityIdentifier("body-reload")
    }
}

private struct BodyEditorSelection: Identifiable {
    let id = UUID()
    let measurementID: String
    let prior: BodyWeightRevision?
    init(prior: BodyWeightRevision?) {
        self.prior = prior; measurementID = prior?.entry.measurementID ?? UUID().uuidString
    }
}

private struct BodyVoidSelection: Identifiable {
    let id = UUID()
    let record: BodyWeightRevision
}

@MainActor
private struct BodyWeighInEditor: View {
    @ObservedObject var model: BodyProgressModel
    let selection: BodyEditorSelection
    let onBack: () -> Void
    let onSaved: () -> Void

    @State private var value: String
    @State private var unit: BodyWeightUnit
    @State private var measuredAt: Date
    @State private var pendingUnit: BodyUnitSelection?
    @State private var confirmDiscard = false
    @FocusState private var weightFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        model: BodyProgressModel, selection: BodyEditorSelection, onBack: @escaping () -> Void,
        onSaved: @escaping () -> Void
    ) {
        self.model = model; self.selection = selection; self.onBack = onBack; self.onSaved = onSaved
        _value = State(initialValue: selection.prior?.entry.value ?? "")
        _unit = State(initialValue: selection.prior?.entry.unit ?? model.displayUnit)
        _measuredAt = State(
            initialValue: selection.prior.flatMap {
                BodyProgressPresentation.editorInstant($0.entry.measuredAt)
            } ?? model.referenceDate)
    }

    private var changed: Bool {
        value != (selection.prior?.entry.value ?? "")
            || unit != (selection.prior?.entry.unit ?? model.displayUnit)
            || measuredAt
                != (selection.prior.flatMap {
                    BodyProgressPresentation.editorInstant($0.entry.measuredAt)
                } ?? model.referenceDate)
    }

    private var measuredZone: String { selection.prior?.entry.timeZone ?? model.timeZone }

    @ViewBuilder private var entryUnitPicker: some View {
        let selection = Binding(
            get: { unit },
            set: { next in
                guard next != unit else { return }
                weightFocused = false
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    unit = next
                } else {
                    pendingUnit = BodyUnitSelection(unit: next)
                }
            })
        let picker = Picker("Entry unit", selection: selection) {
            Text("kg").tag(BodyWeightUnit.kg)
            Text("lb").tag(BodyWeightUnit.lb)
        }
        if dynamicTypeSize.isAccessibilitySize {
            picker.pickerStyle(.menu).accessibilityIdentifier("body-entry-unit")
        } else {
            picker.pickerStyle(.segmented).accessibilityIdentifier("body-entry-unit")
        }
    }

    @ViewBuilder private var measurementTimePicker: some View {
        let allowed = model.minimumDate...model.referenceDate
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Measured at").font(.body.weight(.semibold)).accessibilityIdentifier(
                    "body-measured-label")
                DatePicker(
                    "Measured date", selection: $measuredAt, in: allowed, displayedComponents: .date
                )
                .labelsHidden().accessibilityLabel("Measured date")
                DatePicker(
                    "Measured time", selection: $measuredAt, in: allowed,
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden().accessibilityLabel("Measured time")
            }
            .datePickerStyle(.compact).environment(
                \.timeZone, TimeZone(identifier: measuredZone) ?? .gmt)
        } else {
            DatePicker(
                "Measured at", selection: $measuredAt, in: allowed,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.compact).environment(
                \.timeZone, TimeZone(identifier: measuredZone) ?? .gmt
            )
            .accessibilityIdentifier("body-measured-at")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulseBackButton(disabled: model.isSaving) {
                    weightFocused = false
                    if changed { confirmDiscard = true } else { onBack() }
                }
                Spacer(minLength: 8)
                PulseBrand()
            }
            .padding(.horizontal, 20).padding(.top, 6)
            PulseRule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text(selection.prior == nil ? "Add weigh-in" : "Edit weigh-in").font(
                            PulseTheme.pageTitle
                        ).accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Weight").font(.body.weight(.semibold))
                            TextField("Enter weight", text: $value).font(.body).keyboardType(
                                .decimalPad
                            )
                            .focused($weightFocused).padding(14).frame(minHeight: 52)
                            .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10).strokeBorder(
                                    PulseTheme.rule, lineWidth: 1)
                            )
                            .accessibilityLabel("Weight").accessibilityIdentifier(
                                "body-weight-input")
                        }
                        entryUnitPicker
                        measurementTimePicker
                        Text(measuredZone).font(.subheadline).foregroundStyle(PulseTheme.muted)
                        if let error = model.error {
                            Text(error).foregroundStyle(PulseTheme.danger).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .accessibilityIdentifier("body-editor-error").id("body-editor-error")
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity
                    ).disabled(model.isSaving)
                }
                .accessibilityIdentifier("body-editor-scroll")
                .onChange(of: model.error) { _, error in
                    if error != nil { proxy.scrollTo("body-editor-error", anchor: .bottom) }
                }
            }
            VStack(spacing: 0) {
                PulseRule()
                Button {
                    weightFocused = false
                    Task {
                        if await model.save(
                            measurementID: selection.measurementID, value: value, unit: unit,
                            measuredAt: measuredAt, prior: selection.prior)
                        {
                            onSaved()
                        }
                    }
                } label: {
                    Text(
                        model.isSaving
                            ? "Saving…" : selection.prior == nil ? "Save weigh-in" : "Save changes")
                }
                .buttonStyle(PulsePrimaryButtonStyle()).disabled(
                    model.isSaving || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .accessibilityIdentifier("body-save-weigh-in").padding(.horizontal, 20).padding(
                    .vertical, 10)
            }
            .background(PulseTheme.paper)
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer();
                Button("Done") { weightFocused = false }.accessibilityIdentifier(
                    "body-keyboard-done")
            }
        }
        .sheet(item: $pendingUnit) { selected in
            NavigationStack {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Change entry unit?").font(PulseTheme.sectionTitle)
                                .accessibilityAddTraits(.isHeader)
                            Text(
                                "Keep the number and read it as " + selected.unit.rawValue
                                    + "? This changes the entered mass."
                            )
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                            Text(value + " " + selected.unit.rawValue).font(.body.weight(.semibold))
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(20).frame(maxWidth: 660, alignment: .leading).frame(
                            maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("body-unit-change-scroll")
                    PulseRule()
                    Button(
                        value.count <= 18
                            ? "Use " + value + " " + selected.unit.rawValue
                            : "Keep number in " + selected.unit.rawValue
                    ) {
                        unit = selected.unit; pendingUnit = nil
                    }
                    .buttonStyle(PulsePrimaryButtonStyle()).accessibilityIdentifier(
                        "body-confirm-unit-change"
                    )
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
                .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { pendingUnit = nil }.accessibilityIdentifier(
                            "body-unit-change-cancel")
                    }
                }
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .confirmationDialog(
            "Discard weigh-in changes?", isPresented: $confirmDiscard, titleVisibility: .visible
        ) {
            Button("Discard changes", role: .destructive, action: onBack)
            Button("Keep editing", role: .cancel) {}
        }
    }
}

private struct BodyUnitSelection: Identifiable {
    let id = UUID()
    let unit: BodyWeightUnit
}

private enum BodyProgressPresentation {
    static func editorInstant(_ raw: String) -> Date? {
        (try? EvidenceInstant(raw))?.date
    }
    static func instant(_ raw: String) -> Date? {
        guard let value = try? EvidenceInstant(raw) else { return nil }
        return DiaryPresentation.instant(String(value.canonical.prefix(19)) + "Z")
    }
    static func date(_ raw: String, zone: String) -> String {
        guard let date = instant(raw) else { return "Time unavailable" }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone);
        formatter.dateFormat = "MMM d, yyyy · HH:mm zzz"
        return formatter.string(from: date)
    }
    static func plotWindow(reference: Date, minimum: Date, zone: String) -> ClosedRange<Date> {
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        let today = calendar.startOfDay(for: reference)
        let beginning = calendar.date(byAdding: .day, value: -29, to: today) ?? minimum
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? reference
        return max(minimum, beginning)...end
    }
}
