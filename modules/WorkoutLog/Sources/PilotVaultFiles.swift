import Darwin
import Foundation

/// Owns two ciphertext slots in one private directory. Call slot operations under withLock.
final class PilotVaultFiles: Sendable {
    enum Slot: String {
        case active = "active.pulsevault"
        case recovery = "recovery.pulsevault"
    }

    private static let lockName = ".vault.lock"
    private static let pendingName = ".vault.pending"
    private let directory: URL
    private let descriptor: Int32

    init(directory: URL) throws {
        guard directory.isFileURL else { throw Self.scopeError }
        let descriptor = try Self.openDirectory(directory)
        do {
            try Self.verifyDirectory(descriptor)
            #if os(iOS)
                var folder = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
            #endif
        } catch {
            close(descriptor)
            throw error
        }
        self.directory = directory
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try Self.verifyDirectory(descriptor)
        let flags = O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        var fd: Int32 = -1
        // Concurrent first use can interrupt or briefly miss creation of the same lock.
        for _ in 0..<8 {
            fd = openat(descriptor, Self.lockName, flags, 0o600)
            if fd >= 0 { break }
            guard errno == ENOENT || errno == EINTR else { throw Self.scopeError }
        }
        guard fd >= 0 else { throw Self.ioError }
        defer { close(fd) }
        _ = try verifiedFile(fd)
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw Self.ioError }
        }
        defer { _ = flock(fd, LOCK_UN) }
        // A process that stops before publication may have left only sealed bytes here.
        if try metadata(Self.pendingName) != nil {
            guard unlinkat(descriptor, Self.pendingName, 0) == 0 else { throw Self.ioError }
        }
        return try body()
    }

    func hasPayloads() throws -> Bool {
        let active = try metadata(Slot.active.rawValue)
        let recovery = try metadata(Slot.recovery.rawValue)
        return active != nil || recovery != nil
    }

    func read(_ slot: Slot, maxBytes: Int) throws -> Data? {
        guard maxBytes > 0, maxBytes < Int.max else { throw Self.sizeError }
        let fd = openat(descriptor, slot.rawValue, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw Self.scopeError }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let info = try verifiedFile(fd)
        guard info.st_size >= 0, info.st_size <= maxBytes else { throw Self.sizeError }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: min(16 * 1024, maxBytes - bytes.count + 1)),
            !chunk.isEmpty
        {
            bytes.append(chunk)
            guard bytes.count <= maxBytes else { throw Self.sizeError }
        }
        return bytes
    }

    func publish(_ bytes: Data, to slot: Slot, beforeCommit: () throws -> Void = {}) throws {
        _ = try metadata(slot.rawValue)
        let fd = openat(
            descriptor, Self.pendingName,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.ioError }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = unlinkat(descriptor, Self.pendingName, 0)
        }
        _ = try verifiedFile(fd)
        #if os(iOS) && !targetEnvironment(simulator)
            let pending = directory.appendingPathComponent(Self.pendingName)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: pending.path)
        #endif
        try handle.write(contentsOf: bytes)
        guard fsync(fd) == 0 else { throw Self.ioError }
        try beforeCommit()
        guard renameat(descriptor, Self.pendingName, descriptor, slot.rawValue) == 0 else {
            throw Self.ioError
        }
    }

    func remove(_ slot: Slot, beforeCommit: () throws -> Void = {}) throws {
        guard try metadata(slot.rawValue) != nil else { return }
        try beforeCommit()
        guard unlinkat(descriptor, slot.rawValue, 0) == 0 else { throw Self.ioError }
    }

    private static func openDirectory(_ url: URL) throws -> Int32 {
        var components = canonicalComponents(url)
        guard url.pathComponents.first == "/", !components.isEmpty,
            components.allSatisfy({ $0 != "." && $0 != ".." })
        else { throw scopeError }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        #if os(iOS)
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            let homeComponents = canonicalComponents(home)
            guard !homeComponents.isEmpty, components.count > homeComponents.count,
                components.starts(with: homeComponents)
            else { throw scopeError }
            components.removeFirst(homeComponents.count)
            var parent = open(home.path, flags)
        #else
            var parent = open("/", flags)
        #endif
        guard parent >= 0 else { throw ioError }
        do {
            for name in components {
                var child = openat(parent, name, flags)
                if child < 0, errno == ENOENT {
                    if mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw ioError }
                    child = openat(parent, name, flags)
                }
                guard child >= 0 else { throw scopeError }
                close(parent)
                parent = child
            }
            return parent
        } catch {
            close(parent)
            throw error
        }
    }

    private static func canonicalComponents(_ url: URL) -> [String] {
        var parts = Array(url.pathComponents.dropFirst())
        // Darwin exposes these system directories at two names. Other links are refused.
        if parts.first == "var" || parts.first == "tmp" { parts.insert("private", at: 0) }
        return parts
    }

    private static func verifyDirectory(_ fd: Int32) throws {
        var identity = stat()
        guard fstat(fd, &identity) == 0, identity.st_uid == geteuid(),
            identity.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
            identity.st_mode & 0o777 == 0o700
        else { throw scopeError }
    }

    private func metadata(_ name: String) throws -> stat? {
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Self.ioError
        }
        try validate(info)
        return info
    }

    private func verifiedFile(_ descriptor: Int32) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.ioError }
        try validate(info)
        return info
    }

    private func validate(_ info: stat) throws {
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == geteuid(),
            info.st_mode & 0o777 == 0o600, info.st_nlink == 1
        else { throw Self.scopeError }
    }

    private static var scopeError: WorkoutError {
        WorkoutError(
            "pilot-file-scope",
            "Pulse could not verify the private pilot storage. Its contents were left in place.")
    }

    private static var ioError: WorkoutError {
        WorkoutError(
            "pilot-file-io",
            "Pulse could not access private pilot storage. Unlock the device and try again.")
    }

    private static var sizeError: WorkoutError {
        WorkoutError("pilot-file-too-large", "The stored pilot file is above its supported size.")
    }
}
