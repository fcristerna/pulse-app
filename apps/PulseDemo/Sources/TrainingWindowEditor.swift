import SwiftUI

@MainActor
struct TrainingWindowEditor: View {
    let title: String
    let weekStart: String
    let timeZone: String
    let showKinds: Bool
    let isSaving: Bool
    let error: String?
    let onSave: (String, String, String, [TrainingKind]) async -> Bool
    private let morningDuration: TimeInterval

    @Environment(\.dismiss) private var dismiss
    @State private var day: String
    @State private var start: Date
    @State private var end: Date
    @State private var kinds: Set<TrainingKind>
    @State private var localError: String?

    init(
        title: String, weekStart: String, timeZone: String, day: String,
        start: String = "09:00", end: String = "10:30",
        kinds: [TrainingKind] = [.strength, .hybrid, .walk],
        showKinds: Bool = true, isSaving: Bool, error: String?,
        onSave: @escaping (String, String, String, [TrainingKind]) async -> Bool
    ) {
        self.title = title; self.weekStart = weekStart; self.timeZone = timeZone
        self.showKinds = showKinds; self.isSaving = isSaving; self.error = error;
        self.onSave = onSave
        _day = State(initialValue: day)
        _start = State(
            initialValue: TrainingPlanFormat.localDate(day: day, time: start, zone: timeZone))
        _end = State(
            initialValue: TrainingPlanFormat.localDate(day: day, time: end, zone: timeZone))
        _kinds = State(initialValue: Set(kinds))
        morningDuration =
            showKinds
            ? 90 * 60
            : TrainingPlanFormat.localDate(day: day, time: end, zone: timeZone)
                .timeIntervalSince(
                    TrainingPlanFormat.localDate(day: day, time: start, zone: timeZone))
    }

    private let orderedKinds: [TrainingKind] = [.strength, .hybrid, .walk]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Sample week · February 2035").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text(showKinds ? "When are you free?" : "Choose a new time")
                            .font(PulseTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Day").font(.body.weight(.medium))
                            Menu {
                                ForEach(
                                    TrainingPlanFormat.days(starting: weekStart, zone: timeZone),
                                    id: \.self
                                ) { date in
                                    Button(TrainingPlanFormat.dayLabel(date, zone: timeZone)) {
                                        day = date
                                    }
                                    .accessibilityIdentifier("availability-day-" + date)
                                }
                            } label: {
                                Label(
                                    TrainingPlanFormat.dayLabel(day, zone: timeZone),
                                    systemImage: "calendar"
                                )
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(PulseSecondaryButtonStyle())
                            .accessibilityIdentifier("availability-day")
                        }
                        VStack(spacing: 16) {
                            DatePicker(
                                "Start", selection: $start, displayedComponents: .hourAndMinute
                            )
                            .accessibilityIdentifier("availability-start")
                            DatePicker("End", selection: $end, displayedComponents: .hourAndMinute)
                                .accessibilityIdentifier("availability-end")
                        }
                        .datePickerStyle(.compact)
                        .environment(\.timeZone, TimeZone(identifier: timeZone) ?? .gmt)
                        Text(
                            TrainingPlanFormat.time(start, zone: timeZone) + "–"
                                + TrainingPlanFormat.time(end, zone: timeZone)
                        )
                        .font(.subheadline).monospacedDigit().foregroundStyle(PulseTheme.muted)
                        .accessibilityIdentifier("availability-window-summary")
                        Button(
                            "Use morning window · 09:00–"
                                + TrainingPlanFormat.time(
                                    TrainingPlanFormat.localDate(
                                        day: day, time: "09:00", zone: timeZone
                                    ).addingTimeInterval(morningDuration), zone: timeZone)
                        ) {
                            start = TrainingPlanFormat.localDate(
                                day: day, time: "09:00", zone: timeZone)
                            end = start.addingTimeInterval(morningDuration)
                            localError = nil
                        }
                        .font(.subheadline.weight(.medium)).buttonStyle(.plain)
                        .frame(minHeight: 44).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("availability-morning")
                        if showKinds {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("What could fit here?").font(PulseTheme.sectionTitle)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(orderedKinds, id: \.rawValue) { kind in
                                    Toggle(
                                        TrainingPlanFormat.kindTitle(kind),
                                        isOn: Binding(
                                            get: { kinds.contains(kind) },
                                            set: { enabled in
                                                if enabled {
                                                    kinds.insert(kind)
                                                } else {
                                                    kinds.remove(kind)
                                                }
                                            })
                                    )
                                    .accessibilityIdentifier("availability-kind-" + kind.rawValue)
                                }
                            }
                        }
                        if let message = localError ?? error {
                            Text(message).foregroundStyle(PulseTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("availability-error")
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity)
                }
                .accessibilityIdentifier("availability-editor-scroll")
                VStack(spacing: 0) {
                    PulseRule()
                    Button {
                        let startText = TrainingPlanFormat.time(start, zone: timeZone)
                        let endText = TrainingPlanFormat.time(end, zone: timeZone)
                        guard startText < endText else {
                            localError = "End must be after Start."; return
                        }
                        guard !showKinds || !kinds.isEmpty else {
                            localError = "Choose at least one training type."; return
                        }
                        localError = nil
                        let selectedKinds = orderedKinds.filter { kinds.contains($0) }
                        Task {
                            if await onSave(day, startText, endText, selectedKinds) { dismiss() }
                        }
                    } label: {
                        Text(isSaving ? "Saving…" : showKinds ? "Save window" : "Move plan")
                    }
                    .buttonStyle(PulsePrimaryButtonStyle()).disabled(isSaving)
                    .accessibilityIdentifier("availability-save")
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving).accessibilityIdentifier(
                        "availability-cancel")
                }
            }
        }
        .tint(PulseTheme.ink)
        .onChange(of: day) { _, selected in
            start = TrainingPlanFormat.localDate(
                day: selected, time: TrainingPlanFormat.time(start, zone: timeZone), zone: timeZone)
            end = TrainingPlanFormat.localDate(
                day: selected, time: TrainingPlanFormat.time(end, zone: timeZone), zone: timeZone)
        }
    }
}

enum TrainingPlanFormat {
    static func kindTitle(_ kind: TrainingKind) -> String {
        switch kind {
        case .strength: "Strength"
        case .hybrid: "Hybrid class"
        case .walk: "Walk / cardio"
        }
    }

    static func localDate(day: String, time: String, zone: String) -> Date {
        let formatter = formatter("yyyy-MM-dd HH:mm", zone: zone)
        return formatter.date(from: day + " " + time) ?? Date(timeIntervalSince1970: 0)
    }

    static func time(_ date: Date, zone: String) -> String {
        formatter("HH:mm", zone: zone).string(from: date)
    }
    static func day(_ date: Date, zone: String) -> String {
        formatter("yyyy-MM-dd", zone: zone).string(from: date)
    }
    static func dayLabel(_ day: String, zone: String) -> String {
        formatter("EEEE, MMM d", zone: zone).string(
            from: localDate(day: day, time: "12:00", zone: zone))
    }

    static func days(starting day: String, zone: String) -> [String] {
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        let first = localDate(day: day, time: "12:00", zone: zone)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }.map {
            self.day($0, zone: zone)
        }
    }

    static func instant(_ raw: String) -> Date? {
        let parser = ISO8601DateFormatter();
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: raw) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: raw)
    }

    static func sessionTime(_ session: TrainingPlanSession, zone: String) -> String {
        guard let start = instant(session.start), let end = instant(session.end) else {
            return "Time unavailable"
        }
        return dayLabel(day(start, zone: zone), zone: zone) + " · " + time(start, zone: zone) + "–"
            + time(end, zone: zone)
    }

    static func sessionTitle(_ session: TrainingPlanSession) -> String {
        if session.activity == .strength, let focus = session.strengthFocus {
            return focus.capitalized + " · Strength"
        }
        return PulseFormat.activity(session.activity)
    }

    private static func formatter(_ format: String, zone: String) -> DateFormatter {
        let result = DateFormatter(); result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(identifier: zone) ?? .gmt; result.dateFormat = format;
        result.isLenient = false
        return result
    }
}
