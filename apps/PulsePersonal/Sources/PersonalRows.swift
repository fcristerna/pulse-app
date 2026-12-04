import SwiftUI

/// One workout as History and Today list it, on the iPhone and the Mac.
struct WorkoutRowLabel: View {
    let row: WorkoutHistoryEntry
    let journal: PersonalJournal?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(activityName(row.revision.activity)).font(.headline)
            if let start = personalInstant(row.revision.startedAt), let journal = journal {
                Text(
                    journal.day(start) + " · "
                        + personalClock(row.revision.startedAt, zone: journal.zone())
                ).font(.subheadline)
            }
            if let seconds = row.evidenceTiming?.durationSeconds {
                Text(healthDuration(seconds)).font(.subheadline)
            } else if let duration = row.revision.durationMinutes {
                Text("\(duration) min").font(.subheadline)
            }
            if let facts = try? journal?.workoutFacts(for: row) {
                if let summary = WorkoutFactText.summary(facts) { Text(summary).font(.subheadline) }
                if !facts.apps.isEmpty {
                    Text("Recorded with " + facts.apps.formatted(.list(type: .and))).font(.caption)
                        .foregroundStyle(PulseTheme.muted)
                }
            }
            if row.observation != nil {
                Label(
                    row.sourceRemoved ? "Removed from Apple Health" : "From Apple Health",
                    systemImage: "heart.text.square"
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            if let feeling = row.revision.feeling {
                Text(feeling.rawValue.capitalized).font(.subheadline)
            }
            if !row.revision.exercises.isEmpty {
                Text(row.revision.exercises.map(\.name).joined(separator: ", ")).font(.subheadline)
            }
            if row.revision.version > 1 {
                Text("Revision \(row.revision.version)").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3)
    }
}

/// A stored instant as a short local time.
func personalClock(_ text: String, zone: TimeZone) -> String {
    guard let date = personalInstant(text) else { return text }
    var style = Date.FormatStyle(date: .omitted, time: .shortened)
    style.timeZone = zone
    return date.formatted(style)
}

/// Hides journal content while the iPhone app is not active, so the app switcher shows no data.
/// The Mac keeps showing its window when another app is in front.
/// A warning in a list: the orange symbol carries the alarm, the text stays in the primary ink so it reads in light and dark.
struct WarningLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

struct PersonalPrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .accessibilityHidden(phase != .active)
                .overlay {
                    if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
                }
        #else
            content
        #endif
    }
}
