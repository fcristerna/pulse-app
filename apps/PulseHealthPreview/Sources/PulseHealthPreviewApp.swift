import SwiftUI

@main
struct PulseHealthPreviewApp: App {
    private let reader = HealthPreviewService(reader: AppleHealthPreviewReader())

    var body: some Scene {
        WindowGroup { HealthPreviewView(service: reader) }
    }
}

private enum PreviewSpan: Int, CaseIterable, Identifiable {
    case hour = 1, sixHours = 6, day = 24, week = 168, fourWeeks = 672

    var id: Self { self }
    var title: String {
        switch self {
        case .hour: "1 hour"
        case .sixHours: "6 hours"
        case .day: "24 hours"
        case .week: "7 days"
        case .fourWeeks: "28 days"
        }
    }
    var duration: TimeInterval { TimeInterval(rawValue * 60 * 60) }
}

private struct HealthPreviewView: View {
    let service: HealthPreviewService
    @Environment(\.scenePhase) private var scenePhase
    @State private var family: HealthPreviewFamily = .workouts
    @State private var span: PreviewSpan = .day
    @State private var end = Date.now
    @State private var report: HealthPreviewReport?
    @State private var issue: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        ZStack {
            PulseTheme.paper.ignoresSafeArea()
            if scenePhase != .active {
                PulseBrand()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        PulseBrand()
                        Text("Apple Health preview")
                            .font(PulseTheme.pageTitle)
                            .accessibilityAddTraits(.isHeader)
                        Text(
                            "Read one type for a time window you choose. The preview clears when you leave the app."
                        )
                        .foregroundStyle(PulseTheme.muted)
                        controls
                        PulseRule()
                        result
                    }
                    .foregroundStyle(PulseTheme.ink)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 600, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: scenePhase) { _, next in
            if next == .background { clear() }
        }
        .onChange(of: family) { _, _ in clear() }
        .onChange(of: span) { _, _ in clear() }
        .onChange(of: end) { _, _ in clear() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Data type", selection: $family) {
                ForEach(HealthPreviewFamily.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Window length", selection: $span) {
                ForEach(PreviewSpan.allCases) { Text($0.title).tag($0) }
            }
            DatePicker("Window ends", selection: $end, in: ...Date.now)
            Text(
                "Starts "
                    + end.addingTimeInterval(-span.duration).formatted(
                        date: .abbreviated, time: .shortened)
            )
            .font(.subheadline)
            .foregroundStyle(PulseTheme.muted)
            Button(operation == nil ? "Read selected type" : "Reading…", action: read)
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(operation != nil)
        }
    }

    @ViewBuilder private var result: some View {
        if let issue {
            Text(issue).foregroundStyle(PulseTheme.muted)
        } else if let report {
            HStack(alignment: .firstTextBaseline) {
                Text(report.family.title)
                    .font(PulseTheme.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Clear", action: clear)
                    .frame(minHeight: 44)
            }
            switch report.outcome {
            case .noReadableRecords:
                Text(
                    "Apple Health returned no readable records in this window. Review access in Health or try another time."
                )
                .foregroundStyle(PulseTheme.muted)
            case .readable(let samples):
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(samples) { sample in
                        sampleRow(sample)
                        PulseRule()
                    }
                }
            }
        }
    }

    private func sampleRow(_ sample: HealthPreviewSample) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch sample.value {
            case .quantity(let amount):
                Text(
                    amount.formatted(.number.precision(.fractionLength(0...2))) + " "
                        + (sample.family.unit ?? "")
                )
                .font(.headline)
            case .workout(let kind, let sourceDuration):
                Text(kind.title).font(.headline)
                Text("Ends " + sample.end.formatted(date: .abbreviated, time: .shortened))
                Text(
                    "Source duration "
                        + sourceDuration.formatted(.number.precision(.fractionLength(0...2))) + " s"
                )
            }
            Text(sample.start.formatted(date: .abbreviated, time: .shortened))
            Text(sample.sourceName)
            if let zone = sample.creationZone {
                Text("Recorded zone " + zone)
            }
        }
        .font(.subheadline)
    }

    private func read() {
        guard operation == nil else { return }
        clear()
        let selected = family
        let window: HealthPreviewWindow
        do {
            window = try HealthPreviewWindow(
                start: end.addingTimeInterval(-span.duration), end: end)
        } catch {
            issue = "Choose another time window."
            return
        }
        operation = Task {
            defer {
                if !Task.isCancelled { operation = nil }
            }
            do {
                let result = try await service.read(selected, in: window)
                try Task.checkCancellation()
                report = result
            } catch is CancellationError {
                return
            } catch HealthPreviewError.resultBound {
                if !Task.isCancelled {
                    issue = "This window has too many records to preview. Choose a shorter window."
                }
            } catch HealthPreviewError.sourceUnavailable {
                if !Task.isCancelled {
                    issue =
                        "Apple Health is unavailable here. Try again on a supported, unlocked iPhone."
                }
            } catch {
                if !Task.isCancelled {
                    issue = "The read could not be completed. Try again or choose another time."
                }
            }
        }
    }

    private func clear() {
        operation?.cancel()
        operation = nil
        report = nil
        issue = nil
    }
}
