#if DEBUG
    import AppKit
    import SwiftUI

    /// Design review captures of every section in light and dark, without screen recording rights.
    /// Debug builds only: PULSE_MAC_SNAPSHOT=<folder> captures offscreen windows to PNG files and quits.
    @MainActor
    enum MacSnapshot {
        static var requested: Bool {
            ProcessInfo.processInfo.environment["PULSE_MAC_SNAPSHOT"] != nil
        }

        static func run(_ library: ReplicaLibrary) async {
            let folder = URL(
                fileURLWithPath: ProcessInfo.processInfo.environment["PULSE_MAC_SNAPSHOT"]!)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSApp.windows.forEach { $0.orderOut(nil) }
            // A locked or sleeping screen makes macOS skip drawing every window, so the files would be blank.
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            if session?["CGSSessionScreenIsLocked"] as? Bool == true
                || CGDisplayIsAsleep(CGMainDisplayID()) != 0
            {
                FileHandle.standardError.write(
                    Data(
                        "The screen is locked or asleep, so macOS draws nothing to capture. Unlock it and run again.\n"
                            .utf8))
                exit(3)
            }
            library.load()
            let size = NSSize(width: 1180, height: 860)
            let metric = ProcessInfo.processInfo.environment["PULSE_MAC_METRIC"]
            for look in [NSAppearance.Name.aqua, .darkAqua] {
                for section in MacSection.allCases {
                    let view = MacHome(library: library, selection: section).tint(PulseTheme.ink)
                    await capture(
                        view, size: size, look: look,
                        to: folder.appendingPathComponent(
                            "\(section.rawValue)-\(look == .aqua ? "light" : "dark").png"))
                }
                if let metric, let model = library.model,
                    let detail = HealthMetricCatalog.metric(metric)
                {
                    let view = NavigationStack { MetricDetailView(model: model, metric: detail) }
                        .tint(PulseTheme.ink)
                    await capture(
                        view, size: NSSize(width: 900, height: 860), look: look,
                        to: folder.appendingPathComponent(
                            "metric-\(look == .aqua ? "light" : "dark").png"))
                }
            }
            if blanks > 0 {
                FileHandle.standardError.write(Data("\(blanks) captures came out empty.\n".utf8))
                exit(4)
            }
            NSApp.terminate(nil)
        }

        private static var blanks = 0

        /// An image of one color means nothing was drawn.
        private static func empty(_ image: CGImage) -> Bool {
            let bitmap = NSBitmapImageRep(cgImage: image)
            let first = bitmap.colorAt(x: 0, y: bitmap.pixelsHigh / 2)
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 29) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 29)
                where bitmap.colorAt(x: x, y: y) != first { return false }
            }
            return true
        }

        /// Window capture by window number. The SDK marks it unavailable in favour of ScreenCaptureKit,
        /// which needs screen recording rights; capturing a window this process owns needs none.
        private typealias WindowImage =
            @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

        private static let windowImage: WindowImage? = {
            guard
                let handle = dlopen(
                    "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
                let symbol = dlsym(handle, "CGWindowListCreateImage")
            else { return nil }
            return unsafeBitCast(symbol, to: WindowImage.self)
        }()

        private static func capture<V: View>(
            _ view: V, size: NSSize, look: NSAppearance.Name, to file: URL
        ) async {
            // Off every screen, so nothing flashes while the captures run.
            let window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: look)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1.5))
            let includingWindow: UInt32 = 1 << 3, ignoreFraming: UInt32 = 1 << 0,
                bestResolution: UInt32 = 1 << 3
            if let image = windowImage?(
                .null, includingWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?
                .takeRetainedValue(),
                !empty(image)
            {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: file)
            } else {
                blanks += 1
            }
            window.close()
        }
    }
#endif
