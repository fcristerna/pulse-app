import Foundation

/// Finds the newest copy the Mac job accepted, checks it again and opens a private working copy.
/// The accepted copy stays untouched; the app reads its own copy, so nothing it does can change
/// what came from the iPhone, and nothing ever goes back to the iPhone.
@MainActor
final class ReplicaLibrary: ObservableObject {
    @Published private(set) var model: PersonalModel?
    @Published private(set) var problem: String?
    @Published private(set) var lastResult: String?
    @Published private(set) var refreshing = false
    let home: URL
    private var loaded: Int?
    private var timer: Timer?

    static var defaultHome: URL {
        if let custom = ProcessInfo.processInfo.environment["PULSE_REPLICA_HOME"] {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pulse Replica", isDirectory: true)
    }

    init(home: URL = ReplicaLibrary.defaultHome) {
        self.home = home
    }

    private var data: URL { home.appendingPathComponent("data.noindex", isDirectory: true) }
    private var open: URL { home.appendingPathComponent("open.noindex", isDirectory: true) }
    var paired: Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent("config.json").path)
    }

    struct Pointer: Decodable {
        let folder: String
        let generation: Int
        let copied: String
        let created: String
        let app: String
        let namespace: String
        let timeZone: String
    }

    func load() {
        lastResult = Self.result(home)
        guard let data = try? Data(contentsOf: self.data.appendingPathComponent("current.json")),
            let pointer = try? JSONDecoder().decode(Pointer.self, from: data)
        else {
            model = nil
            loaded = nil
            problem = nil
            try? FileManager.default.removeItem(at: open)
            return
        }
        if pointer.generation == loaded, let model {
            model.refresh()
            return
        }
        do {
            let copy = try prepare(pointer)
            let next = PersonalModel(copy: copy)
            next.refresh()
            model = next
            loaded = pointer.generation
            problem = next.error
        } catch {
            model = nil
            loaded = nil
            problem =
                "The copy on this Mac didn’t pass its checks. Refresh to take a new one from the iPhone."
        }
    }

    /// Checks every store against the manifest that came with it, then copies them into a private working folder.
    private func prepare(_ pointer: Pointer) throws -> PersonalCopy {
        let manager = FileManager.default
        guard pointer.folder.range(of: #"^gen-\d{6}$"#, options: .regularExpression) != nil else {
            throw ReplicaExport.Failure(reason: "folder")
        }
        let accepted = data.appendingPathComponent(pointer.folder, isDirectory: true)
        let manifest = try JSONDecoder().decode(
            ReplicaManifest.self,
            from: Data(contentsOf: accepted.appendingPathComponent("manifest.json")))
        guard manifest.generation == pointer.generation,
            manifest.stores.map(\.name) == PersonalJournal.storeNames
        else {
            throw ReplicaExport.Failure(reason: "manifest")
        }
        for store in manifest.stores
        where try ReplicaExport.sha256(accepted.appendingPathComponent(store.name)) != store.sha256
        {
            throw ReplicaExport.Failure(reason: "digest")
        }
        try manager.createDirectory(
            at: open, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for entry in (try? manager.contentsOfDirectory(atPath: open.path)) ?? []
        where entry != pointer.folder {
            try? manager.removeItem(at: open.appendingPathComponent(entry))
        }
        let root = open.appendingPathComponent(pointer.folder, isDirectory: true)
        let stores = root.appendingPathComponent("PulsePersonal", isDirectory: true)
        try? manager.removeItem(at: root)
        try manager.createDirectory(
            at: stores, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for store in manifest.stores {
            let target = stores.appendingPathComponent(store.name)
            try manager.copyItem(at: accepted.appendingPathComponent(store.name), to: target)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        }
        guard let created = ReplicaExport.date(pointer.created),
            let copied = Self.date(pointer.copied)
        else {
            throw ReplicaExport.Failure(reason: "dates")
        }
        return PersonalCopy(
            root: root, namespace: pointer.namespace, timeZone: pointer.timeZone,
            createdAt: created,
            copiedAt: copied, app: pointer.app, generation: pointer.generation)
    }

    /// The job writes Python ISO dates, with fractions and an offset.
    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ReplicaExport.date(text)
    }

    private static let results = [
        "copied": "This Mac has a new copy from the iPhone.",
        "current": "The copy on this Mac is up to date.",
        "waiting-unreachable":
            "The iPhone is not reachable. Bring it to the same Wi-Fi or connect it.",
        "waiting-locked": "Unlock the iPhone near this Mac to update the copy.",
        "missing":
            "Pulse on the iPhone has no copy for this Mac. Turn on Copy to my Mac in Data health.",
        "off": "Copy to my Mac is off on the iPhone, so the copy on this Mac was removed.",
        "refused-install":
            "The copy comes from another install of Pulse, so it was ignored. Pair again to accept it.",
        "refused-older": "The iPhone offered an older copy than this Mac has, so it was ignored.",
        "refused-format": "The copy uses a format this Mac does not know. Update Pulse for Mac.",
        "refused-check": "The copy did not pass its checks, so this Mac kept the previous one.",
        "refused-filevault": "FileVault is off on this Mac, so nothing was copied.",
        "failed-copy":
            "The copy from the iPhone was interrupted. It starts over at the next check.",
        "failed-error": "The copy stopped unexpectedly. This Mac kept the previous one.",
    ]

    private static func result(_ home: URL) -> String? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("state.json")),
            let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let outcome = state["outcome"] as? String
        else { return nil }
        return results[outcome]
    }

    func watch() {
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load() }
        }
    }

    /// Runs the copy job now. A run already in progress makes this one return at once.
    func refreshNow() async {
        guard paired, !refreshing else { return }
        refreshing = true
        _ = await Self.job(home, "run")
        refreshing = false
        load()
    }

    /// Stops the schedule and removes the copy, its history and the pairing from this Mac.
    func removeCopy() async {
        model = nil
        loaded = nil
        _ = await Self.job(home, "remove")
        try? FileManager.default.removeItem(at: open)
        load()
    }

    private static func job(_ home: URL, _ command: String) async -> Int32 {
        let script = home.appendingPathComponent("replica.py").path
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", script, "--home", home.path, command]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return -1 }
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }
}
