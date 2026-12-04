import SwiftUI

/// Pulse for Mac: the same Today, Trends, History and Data health as the iPhone, read from the
/// private copy the Mac job takes. It never reads Apple Health and never writes to the iPhone.
@main
struct PulseMacApp: App {
    @StateObject private var library = ReplicaLibrary()

    var body: some Scene {
        Window("Pulse", id: "main") {
            MacHome(library: library)
                .tint(PulseTheme.ink)
                .frame(minWidth: 820, minHeight: 560)
                .task {
                    #if DEBUG
                        if MacSnapshot.requested { await MacSnapshot.run(library); return }
                    #endif
                    library.watch()
                }
        }
        .commands { PulseCommands(library: library) }
    }
}

private struct PulseCommands: Commands {
    @ObservedObject var library: ReplicaLibrary
    @FocusedValue(\.removeCopy) private var removeCopy

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Update from iPhone") { Task { await library.refreshNow() } }
                .keyboardShortcut("r")
                .disabled(library.refreshing || !library.paired)
            Divider()
            Button("Remove Copy from This Mac…") { removeCopy?() }
                .disabled(removeCopy == nil || !library.paired)
        }
    }
}
