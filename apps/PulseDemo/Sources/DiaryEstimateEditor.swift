import SwiftUI

enum DiaryEstimateField: String, Identifiable {
    case bedtime, wake
    var id: String { rawValue }
    var title: String { self == .bedtime ? "Bedtime estimate" : "Wake estimate" }
}

struct DiaryEstimateSelection: Identifiable {
    let field: DiaryEstimateField
    let initial: String?
    var id: String { field.rawValue }
}

@MainActor
struct DiaryEstimateEditor: View {
    let field: DiaryEstimateField
    let morningDay: String
    let timeZone: String
    let onUse: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDay: String
    @State private var time: Date

    init(
        field: DiaryEstimateField, morningDay: String, timeZone: String, initial: String?,
        onUse: @escaping (String) -> Void
    ) {
        self.field = field; self.morningDay = morningDay; self.timeZone = timeZone;
        self.onUse = onUse
        let priorDay = DiaryPresentation.offsetDay(morningDay, by: -1, zone: timeZone)
        let defaultDay = field == .bedtime ? priorDay : morningDay
        let initialDate =
            initial.flatMap(DiaryPresentation.instant)
            ?? DiaryPresentation.localDate(
                day: defaultDay, time: field == .bedtime ? "23:00" : "07:00", zone: timeZone)
        _time = State(initialValue: initialDate)
        _selectedDay = State(initialValue: DiaryPresentation.day(initialDate, zone: timeZone))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Sample data only").font(.subheadline).foregroundStyle(
                            PulseTheme.muted)
                        Text(field.title).font(PulseTheme.sectionTitle).accessibilityAddTraits(
                            .isHeader)
                        Text("Choose an approximate time.")
                            .font(.body).foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                        if field == .bedtime {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Which date?").font(.body.weight(.semibold))
                                dateButton(
                                    DiaryPresentation.offsetDay(morningDay, by: -1, zone: timeZone),
                                    prefix: "Previous day")
                                dateButton(morningDay, prefix: "Check-in day")
                            }
                        } else {
                            Text(DiaryPresentation.dayLabel(morningDay, zone: timeZone))
                                .font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.compact).frame(minHeight: 52)
                            .environment(\.timeZone, TimeZone(identifier: timeZone) ?? .gmt)
                            .accessibilityLabel(field.title)
                            .accessibilityIdentifier("diary-estimate-time")
                        Text(
                            DiaryPresentation.estimateLabel(
                                DiaryPresentation.timestamp(time, zone: timeZone), zone: timeZone)
                        )
                        .font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("diary-estimate-preview")
                        Text("This estimate is added to the form. Save the check-in to record it.")
                            .font(.subheadline).foregroundStyle(PulseTheme.muted).fixedSize(
                                horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 660, alignment: .leading).padding(20).frame(
                        maxWidth: .infinity)
                }
                .accessibilityIdentifier("diary-estimate-scroll")
                VStack(spacing: 0) {
                    PulseRule()
                    Button("Use estimate") {
                        let date = DiaryPresentation.localDate(
                            day: selectedDay,
                            time: DiaryPresentation.time(time, zone: timeZone), zone: timeZone)
                        onUse(DiaryPresentation.timestamp(date, zone: timeZone))
                        dismiss()
                    }
                    .buttonStyle(PulsePrimaryButtonStyle()).accessibilityIdentifier(
                        "diary-estimate-use"
                    )
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
            .background(PulseTheme.paper).foregroundStyle(PulseTheme.ink)
            .navigationTitle("Choose an estimate").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("diary-estimate-cancel")
                }
            }
        }
        .tint(PulseTheme.ink)
        .onChange(of: selectedDay) { _, day in
            time = DiaryPresentation.localDate(
                day: day, time: DiaryPresentation.time(time, zone: timeZone), zone: timeZone)
        }
    }

    private func dateButton(_ date: String, prefix: String) -> some View {
        Button {
            selectedDay = date
        } label: {
            HStack(spacing: 12) {
                Text(prefix + " · " + DiaryPresentation.dayLabel(date, zone: timeZone))
                    .font(.body).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selectedDay == date ? "checkmark.circle.fill" : "circle")
                    .font(.title3).accessibilityHidden(true)
            }
            .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("diary-estimate-date-" + date)
        .accessibilityValue(selectedDay == date ? "Selected" : "Not selected")
    }
}

enum DiaryPresentation {
    static func energyAnchor(_ energy: Int) -> String {
        switch energy {
        case 1: "Very low"
        case 2: "Low"
        case 3: "Moderate"
        case 4: "High"
        case 5: "Very high"
        default: "Not recorded"
        }
    }

    static func energySummary(_ energy: Int) -> String {
        "Energy \(energy) / 5 · " + energyAnchor(energy)
    }

    static func instant(_ raw: String) -> Date? {
        let parser = ISO8601DateFormatter();
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: raw) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: raw)
    }

    static func timestamp(_ date: Date, zone: String) -> String {
        let formatter = ISO8601DateFormatter(); formatter.timeZone = TimeZone(identifier: zone)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func localDate(day: String, time: String, zone: String) -> Date {
        formatter("yyyy-MM-dd HH:mm", zone: zone).date(from: day + " " + time)
            ?? Date(timeIntervalSince1970: 0)
    }

    static func day(_ date: Date, zone: String) -> String {
        formatter("yyyy-MM-dd", zone: zone).string(from: date)
    }
    static func time(_ date: Date, zone: String) -> String {
        formatter("HH:mm", zone: zone).string(from: date)
    }
    static func dayLabel(_ day: String, zone: String) -> String {
        formatter("EEEE, MMM d", zone: zone).string(
            from: localDate(day: day, time: "12:00", zone: zone))
    }

    static func estimateLabel(_ raw: String, zone: String) -> String {
        guard let date = instant(raw) else { return "Estimate unavailable" }
        return formatter("EEE, MMM d · HH:mm", zone: zone).string(from: date)
    }

    static func offsetDay(_ day: String, by days: Int, zone: String) -> String {
        var calendar = Calendar(identifier: .gregorian);
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        let noon = localDate(day: day, time: "12:00", zone: zone)
        return self.day(calendar.date(byAdding: .day, value: days, to: noon) ?? noon, zone: zone)
    }

    private static func formatter(_ format: String, zone: String) -> DateFormatter {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian);
        formatter.timeZone = TimeZone(identifier: zone) ?? .gmt
        formatter.dateFormat = format; formatter.isLenient = false
        return formatter
    }
}
