import CryptoKit
import Foundation
import SQLite3

/// One store inside a replica generation, as the Mac checks it.
struct ReplicaStore: Codable, Equatable, Sendable {
    let name: String
    let bytes: Int
    let sha256: String
    let applicationID: Int
    let userVersion: Int
}

/// The file the Mac reads first. It names the newest complete generation, or says the copy is off.
/// It holds sizes, digests and schema numbers only, never values.
struct ReplicaManifest: Codable, Equatable, Sendable {
    static let currentFormat = 1
    let format: Int
    let enabled: Bool
    let generation: Int
    let createdAt: String
    /// Random per install, so the Mac can refuse a copy from another phone or a reinstalled app.
    let install: String
    let app: String
    /// The Health namespace the stores use: live Apple Health, or generated data in the simulator.
    let namespace: String
    let timeZone: String
    /// The generation folder. Nil when the copy is off.
    let folder: String?
    let stores: [ReplicaStore]
}

/// A read-only snapshot of the Pulse stores for the Mac. The iPhone stays the only writer:
/// each store is copied with `VACUUM INTO` from its own read-only connection, which sees one consistent
/// state even while the app writes. A generation becomes visible only when its folder is complete,
/// and the two newest are kept so a copy in progress on the Mac is not cut off.
enum ReplicaExport {
    static let folderName = "PulseReplica"
    static let manifestName = "manifest.json"
    static let kept = 2
    private static let signatureName = ".source"

    enum Outcome: Equatable, Sendable {
        case written(ReplicaManifest)
        case unchanged
    }

    struct Failure: Error, Equatable {
        let reason: String
    }

    /// Writes a new generation when a store changed since the last one, or when forced.
    static func export(
        stores directory: URL, names: [String], to root: URL, install: String, app: String,
        namespace: String, timeZone: String, now: Date, force: Bool = false
    ) throws -> Outcome {
        let manager = FileManager.default
        try prepare(root)
        let signature = try sourceSignature(directory, names)
        let signatureFile = root.appendingPathComponent(signatureName)
        let previous = try? manifest(in: root)
        if !force, previous?.enabled == true, let folder = previous?.folder,
            manager.fileExists(atPath: root.appendingPathComponent(folder).path),
            (try? String(contentsOf: signatureFile, encoding: .utf8)) == signature
        {
            return .unchanged
        }
        let generation = (previous?.generation ?? 0) + 1
        let folder = String(format: "gen-%06d", generation)
        let incoming = root.appendingPathComponent(
            ".incoming-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(
            at: incoming, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do {
            var stores: [ReplicaStore] = []
            for name in names {
                let target = incoming.appendingPathComponent(name)
                try snapshot(directory.appendingPathComponent(name), into: target)
                try protect(target)
                stores.append(try describe(target))
            }
            try manager.moveItem(
                at: incoming, to: root.appendingPathComponent(folder, isDirectory: true))
            let written = ReplicaManifest(
                format: ReplicaManifest.currentFormat, enabled: true, generation: generation,
                createdAt: stamp(now), install: install, app: app, namespace: namespace,
                timeZone: timeZone, folder: folder, stores: stores)
            try write(written, to: root)
            try Data(signature.utf8).write(to: signatureFile, options: [.atomic])
            try protect(signatureFile)
            prune(root, keeping: folder)
            return .written(written)
        } catch {
            try? manager.removeItem(at: incoming)
            throw error
        }
    }

    /// Turns the copy off: every generation is removed and the manifest says so, so the Mac removes its copy too.
    static func disable(
        root: URL, install: String, app: String, namespace: String, timeZone: String,
        now: Date
    ) throws -> ReplicaManifest {
        try prepare(root)
        let previous = try? manifest(in: root)
        let off = ReplicaManifest(
            format: ReplicaManifest.currentFormat, enabled: false,
            generation: (previous?.generation ?? 0) + 1, createdAt: stamp(now), install: install,
            app: app, namespace: namespace, timeZone: timeZone, folder: nil, stores: [])
        try write(off, to: root)
        try? FileManager.default.removeItem(at: root.appendingPathComponent(signatureName))
        prune(root, keeping: nil)
        return off
    }

    static func manifest(in root: URL) throws -> ReplicaManifest {
        let data = try Data(contentsOf: root.appendingPathComponent(manifestName))
        let manifest = try JSONDecoder().decode(ReplicaManifest.self, from: data)
        guard manifest.format == ReplicaManifest.currentFormat else {
            throw Failure(reason: "manifest-format")
        }
        return manifest
    }

    static func sha256(_ file: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func date(_ stamp: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: stamp)
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // MARK: Steps

    private static func prepare(_ root: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
            var folder = root
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try folder.setResourceValues(resources)
            #if !targetEnvironment(simulator)
                attributes[.protectionKey] = FileProtectionType.complete
            #endif
        #endif
        try manager.setAttributes(attributes, ofItemAtPath: root.path)
    }

    private static func protect(_ file: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS) && !targetEnvironment(simulator)
            attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path)
    }

    /// Size and change time of every live store and its journal. A change in any of them means a new generation.
    private static func sourceSignature(_ directory: URL, _ names: [String]) throws -> String {
        var parts: [String] = []
        for name in names {
            for suffix in ["", "-journal", "-wal"] {
                var info = stat()
                let path = directory.appendingPathComponent(name + suffix).path
                if lstat(path, &info) == 0 {
                    parts.append(
                        "\(name)\(suffix):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
                    )
                } else if suffix.isEmpty {
                    throw Failure(reason: "store-missing")
                }
            }
        }
        return parts.joined(separator: "|")
    }

    /// The journal already refuses links and hard links among its stores; this checks again before reading.
    /// SQLite's no-follow flag is not used: it refuses any link in the path, and both macOS and iOS place
    /// app folders under /var, which is a link.
    private static func snapshot(_ source: URL, into target: URL) throws {
        var info = stat()
        guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1
        else {
            throw Failure(reason: "store-not-regular")
        }
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_PRIVATECACHE
        let opened = sqlite3_open_v2(source.path, &connection, flags, nil)
        defer { if let connection { sqlite3_close(connection) } }
        guard opened == SQLITE_OK, let connection else { throw Failure(reason: "store-open") }
        sqlite3_busy_timeout(connection, 5_000)
        let quoted = target.path.replacingOccurrences(of: "'", with: "''")
        guard sqlite3_exec(connection, "VACUUM INTO '\(quoted)'", nil, nil, nil) == SQLITE_OK else {
            throw Failure(reason: "store-snapshot")
        }
    }

    private static func describe(_ file: URL) throws -> ReplicaStore {
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { if let connection { sqlite3_close(connection) } }
        guard opened == SQLITE_OK, let connection else { throw Failure(reason: "snapshot-open") }
        func number(_ pragma: String) throws -> Int {
            var statement: OpaquePointer?
            guard
                sqlite3_prepare_v2(connection, "PRAGMA " + pragma, -1, &statement, nil) == SQLITE_OK
            else {
                throw Failure(reason: "snapshot-read")
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw Failure(reason: "snapshot-read")
            }
            return Int(sqlite3_column_int64(statement, 0))
        }
        let identity = try number("application_id"), version = try number("user_version")
        let size =
            (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?
            .intValue ?? -1
        return ReplicaStore(
            name: file.lastPathComponent, bytes: size, sha256: try sha256(file),
            applicationID: identity, userVersion: version)
    }

    private static func write(_ manifest: ReplicaManifest, to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = root.appendingPathComponent(manifestName)
        try encoder.encode(manifest).write(to: file, options: [.atomic])
        try protect(file)
    }

    /// Keeps the named generation and the one before it. Leftover incoming folders are removed.
    private static func prune(_ root: URL, keeping newest: String?) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(atPath: root.path) else { return }
        let generations = entries.filter { $0.hasPrefix("gen-") }.sorted(by: >)
        let keep = newest == nil ? [] : Array(generations.prefix(kept))
        for entry in entries
        where entry.hasPrefix(".incoming-") || (entry.hasPrefix("gen-") && !keep.contains(entry)) {
            try? manager.removeItem(at: root.appendingPathComponent(entry))
        }
    }
}
