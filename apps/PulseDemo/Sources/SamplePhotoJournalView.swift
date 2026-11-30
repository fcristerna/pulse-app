import SwiftUI
import UIKit

/// A generated photo journal backed by a dedicated sample root.
@MainActor public struct SamplePhotoJournalView: View {
    @StateObject private var model: SamplePhotoJournalModel
    @State private var purpose: SamplePhotoPurpose
    @State private var selectedDate: Date
    @State private var previewPresented = false
    @State private var removal: SamplePhotoRow?
    @State private var showsAllImages = false
    @Environment(\.dynamicTypeSize) private var textSize
    private let onBack: (() -> Void)?

    public init(
        sampleRoot: URL, timeZone: String = "America/Mazatlan", initialDay: String = "2035-02-22",
        parent: SamplePhotoParentReference? = nil, onBack: (() -> Void)? = nil
    ) throws {
        try self.init(
            model: SamplePhotoJournalModel(
                sampleRoot: sampleRoot, timeZone: timeZone, parent: parent),
            initialDay: initialDay, onBack: onBack)
    }

    init(model: SamplePhotoJournalModel, initialDay: String, onBack: (() -> Void)?) throws {
        _model = StateObject(wrappedValue: model)
        self.onBack = onBack
        _selectedDate = State(
            initialValue: try SamplePhotoEnvelope.localNoon(day: initialDay, zone: model.timeZone))
        _purpose = State(initialValue: model.parent?.kind == .bodyWeight ? .progress : .meal)
    }
    public var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                HStack {
                    Button(action: onBack) {
                        Text("Close").font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(model.isWorking).accessibilityIdentifier(
                        "photo-journal-close")
                    Spacer(minLength: 8)
                    PulseBrand()
                }
                .padding(.horizontal, 20).padding(.top, 6)
                PulseRule()
            }
            journal
        }
        .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
        .task { await model.open() }
        .sheet(isPresented: $previewPresented, onDismiss: { model.discardPreview() }) {
            previewSheet.environment(\.dynamicTypeSize, textSize)
        }
        .sheet(item: $removal) { row in
            removalSheet(row).environment(\.dynamicTypeSize, textSize)
        }
    }

    private var journal: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Generated images only").font(.subheadline).foregroundStyle(
                        PulseTheme.muted
                    )
                    .accessibilityIdentifier("photo-sample-label")
                    Text("Photo Journal").font(PulseTheme.pageTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(SamplePhotoDemoKeyProvider.label).font(.subheadline).foregroundStyle(
                        PulseTheme.muted
                    )
                    .accessibilityIdentifier("photo-demo-key-label")
                }
                availability
                if let error = model.errorMessage {
                    Text(error).foregroundStyle(PulseTheme.danger).accessibilityIdentifier(
                        "photo-error")
                }
                if let message = model.actionMessage {
                    Text(message).font(.callout).accessibilityIdentifier("photo-action-message")
                }
                if model.isSaveUnconfirmed {
                    Button("Review pending save") { previewPresented = true }
                        .buttonStyle(PulsePrimaryButtonStyle()).disabled(model.isWorking)
                        .accessibilityIdentifier("photo-review-pending")
                } else {
                    newImage
                }
                PulseRule()
                history
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("photo-journal-scroll")
    }

    private var newImage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Preview a generated image").font(PulseTheme.sectionTitle)
            purposeControl
            dateControl
            Text("Day in \(model.timeZone). No capture time is inferred.").font(.caption)
                .foregroundStyle(.secondary)
            if let parent = model.parent {
                Text(
                    (parent.kind == .meal ? "Linked meal" : "Linked weigh-in")
                        + " · Revision \(parent.revision)"
                )
                .font(.callout).accessibilityIdentifier("photo-parent-summary")
            } else {
                Text("Photo-only entry. No parent journal entry is created.").font(.callout)
            }
            Button("Preview generated image") {
                model.preparePreview(purpose: purpose, date: selectedDate)
                previewPresented = model.errorMessage == nil
            }
            .buttonStyle(PulsePrimaryButtonStyle()).accessibilityIdentifier("photo-new-preview")
            if let state = model.state, state.snapshot.pendingWrites > 0 {
                Text("Review any pending images below before starting another save.")
                    .font(.callout).foregroundStyle(PulseTheme.muted)
                    .accessibilityIdentifier("photo-unresolved-objects")
            }
        }
        .disabled(
            model.isWorking || model.state == nil || (model.state?.snapshot.pendingWrites ?? 0) > 0)
    }
    @ViewBuilder private var purposeControl: some View {
        if model.parent != nil {
            Text(purpose.title).font(PulseTheme.sectionTitle)
        } else {
            let picker = Picker("Purpose", selection: $purpose) {
                ForEach(SamplePhotoPurpose.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            if textSize.isAccessibilitySize {
                picker.pickerStyle(.menu).accessibilityIdentifier("photo-purpose")
            } else {
                picker.pickerStyle(.segmented).accessibilityIdentifier("photo-purpose")
            }
        }
    }

    @ViewBuilder private var dateControl: some View {
        let picker = DatePicker(
            "Journal day", selection: $selectedDate,
            in: dateRange, displayedComponents: .date
        )
        .datePickerStyle(.compact).environment(
            \.timeZone, TimeZone(identifier: model.timeZone) ?? .gmt)
        if textSize.isAccessibilitySize {
            Text("Journal day").font(.body.weight(.semibold))
            picker.labelsHidden().accessibilityLabel("Journal day").accessibilityIdentifier(
                "photo-day")
        } else {
            picker.accessibilityIdentifier("photo-day")
        }
    }

    private var dateRange: ClosedRange<Date> {
        // Validated named zone in the initializer; bounds are explicit sample UI limits.
        let low = try! SamplePhotoEnvelope.localNoon(day: "2000-01-01", zone: model.timeZone)
        let high = try! SamplePhotoEnvelope.localNoon(day: "2099-12-31", zone: model.timeZone)
        return low...high
    }
    private var availability: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isWorking {
                ProgressView("Opening or updating sample storage…").accessibilityIdentifier(
                    "photo-working")
            } else if let state = model.state {
                Text("Read completed · Writes checked on Save").font(.headline)
                    .accessibilityIdentifier("photo-storage-state")
                Text(
                    "\(state.snapshot.pendingWrites) pending writes · \(state.snapshot.pendingCleanup) pending cleanups · \(state.snapshot.retainedRecoveryCopies) retained recovery copies"
                )
                .font(.callout).accessibilityIdentifier("photo-cleanup-state")
                if let error = state.reconciliationError {
                    Text("Recovery needs attention. \(error)").foregroundStyle(PulseTheme.danger)
                        .accessibilityIdentifier("photo-recovery-error")
                }
                Text(
                    "Removal is scoped to the selected object and its registered payload copies. Encrypted receipts and terminal IDs remain."
                )
                .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Storage unavailable. Reopen before saving or removing.")
                    .accessibilityIdentifier("photo-storage-state")
            }
            Button("Reopen sample journal") { Task { await model.open() } }
                .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isWorking)
                .accessibilityIdentifier("photo-reopen")
        }
    }
    private var history: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sample journal objects").font(PulseTheme.sectionTitle)
            if let state = model.state {
                let requiresReview =
                    model.parent != nil && state.rows.contains { $0.envelope == nil }
                let rows = state.rows.filter { row in
                    guard let parent = model.parent, !showsAllImages else { return true }
                    return row.envelope?.parent?.refersToSameEntry(as: parent) == true
                }
                let saved = rows.filter { $0.object.status == .active }.count
                if requiresReview && !showsAllImages {
                    Text("\(saved) verified linked \(saved == 1 ? "photo" : "photos")")
                        .accessibilityIdentifier("photo-active-count")
                    Text("Some images need review before Pulse can link them to an entry.")
                        .font(.body).foregroundStyle(PulseTheme.muted)
                        .accessibilityIdentifier("photo-linked-availability")
                } else {
                    Text("\(saved) saved \(saved == 1 ? "photo" : "photos")")
                        .accessibilityIdentifier("photo-active-count")
                }
                if model.parent != nil && (requiresReview || showsAllImages) {
                    Button(showsAllImages ? "Show linked images" : "Review all images") {
                        showsAllImages.toggle()
                    }
                    .buttonStyle(PulseSecondaryButtonStyle()).accessibilityIdentifier(
                        "photo-review-all")
                }
                if rows.isEmpty && !requiresReview {
                    Text("No current generated images in this sample journal.")
                        .foregroundStyle(.secondary).accessibilityIdentifier("photo-empty")
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 10) {
                        if let value = row.envelope {
                            Text("\(value.purpose.title) · \(value.localDay)").font(.headline)
                            Text(value.timeZone).font(.caption).foregroundStyle(.secondary)
                            if let source = value.parent {
                                Text("Linked entry revision \(source.revision)").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("View \(value.purpose.title.lowercased()) generated image") {
                                model.previewSaved(row)
                                previewPresented = true
                            }
                            .accessibilityIdentifier(
                                "photo-preview-saved-\(row.id.uuidString.lowercased())")
                        } else {
                            Text(
                                row.object.status == .pending
                                    ? "Pending image" : "Saved image unavailable"
                            )
                            .font(.headline)
                            Text(row.readError ?? "Image unavailable.").font(.callout)
                                .accessibilityIdentifier(
                                    "photo-unreadable-\(row.id.uuidString.lowercased())")
                        }
                        Button("Remove this sample image", role: .destructive) { removal = row }
                            .accessibilityIdentifier(
                                "photo-remove-\(row.id.uuidString.lowercased())")
                    }
                    .accessibilityElement(children: .contain)
                    PulseRule()
                }
                .disabled(model.isWorking || model.isSaveUnconfirmed)
            }
        }
    }
    private var previewSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let value = model.selectedPreview {
                        Text("\(value.purpose.title) · \(value.localDay)").font(
                            PulseTheme.sectionTitle
                        ).accessibilityIdentifier("photo-preview-title")
                        if let image = UIImage(data: value.png) {
                            Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                                .frame(maxWidth: 240)
                                .accessibilityLabel(
                                    "Generated abstract \(value.purpose.title.lowercased()) image"
                                )
                                .accessibilityIdentifier("photo-generated-image")
                        }
                        Text("Generated sample image. This is not an owner photograph.")
                            .accessibilityIdentifier("photo-generated-disclaimer")
                        Text("Journal day: \(value.localDay) in \(value.timeZone)")
                        if let parent = value.parent {
                            Text(
                                "Exact parent: \(parent.kind.rawValue) · \(parent.id) · revision \(parent.revision)"
                            )
                            .textSelection(.enabled).accessibilityIdentifier("photo-preview-parent")
                        } else {
                            Text("Photo-only entry; no parent reference.").accessibilityIdentifier(
                                "photo-preview-parent")
                        }
                        if model.draft?.envelope.objectID == value.objectID {
                            if model.isSaveUnconfirmed {
                                Text("Save status unconfirmed. Retry this same image.")
                                    .accessibilityIdentifier("photo-preview-unconfirmed")
                            } else {
                                Text("Preview only. Nothing is saved until you choose Save.")
                                    .accessibilityIdentifier("photo-preview-unsaved")
                            }
                            Button(model.isSaveUnconfirmed ? "Retry save" : "Save generated image")
                            {
                                Task {
                                    await model.savePreview()
                                    if model.draft == nil { previewPresented = false }
                                }
                            }
                            .buttonStyle(PulsePrimaryButtonStyle())
                            .disabled(
                                model.isWorking || (!model.isSaveUnconfirmed && model.state == nil)
                            )
                            .accessibilityIdentifier("photo-save-preview")
                            if let error = model.errorMessage {
                                Text(error).foregroundStyle(PulseTheme.danger)
                                    .accessibilityIdentifier("photo-preview-error")
                            }
                        }
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("photo-preview-scroll")
            .navigationTitle("Generated preview")
            .navigationBarTitleDisplayMode(.inline)
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { previewPresented = false }.disabled(model.isWorking)
                        .accessibilityIdentifier("photo-preview-close")
                }
            }
            .interactiveDismissDisabled(model.isWorking)
        }
    }
    private func removalSheet(_ row: SamplePhotoRow) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Remove this image?").font(PulseTheme.sectionTitle).accessibilityAddTraits(
                        .isHeader)
                    Text(
                        row.envelope.map { "\($0.purpose.title) · \($0.localDay)" }
                            ?? "Image date unavailable"
                    )
                    .font(.body.weight(.semibold))
                    Text(
                        "Pulse removes this image and its saved copy. Other entries stay available."
                    )
                    .font(.body).accessibilityIdentifier("photo-remove-consequence")
                    Text("Pulse keeps an encrypted removal receipt.")
                        .font(.subheadline).foregroundStyle(PulseTheme.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("photo-remove-scroll")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    PulseRule()
                    Button(role: .destructive) {
                        Task {
                            await model.remove(row)
                            removal = nil
                        }
                    } label: {
                        Text("Remove image").font(.headline).multilineTextAlignment(.center)
                            .foregroundStyle(PulseTheme.paper).padding(.horizontal, 18).padding(
                                .vertical, 12
                            )
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(PulseTheme.danger, in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain).opacity(model.isWorking ? 0.55 : 1)
                    .disabled(model.isWorking).accessibilityIdentifier("photo-remove-confirm")
                    Button("Keep image") { removal = nil }
                        .buttonStyle(PulseSecondaryButtonStyle()).disabled(model.isWorking)
                        .accessibilityIdentifier("photo-remove-cancel")
                }
                .padding(.horizontal, 20).padding(.vertical, 10).background(PulseTheme.paper)
            }
            .navigationTitle("Photo Journal")
            .navigationBarTitleDisplayMode(.inline)
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .interactiveDismissDisabled(model.isWorking)
        }
    }
}
