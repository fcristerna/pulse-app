import Darwin
import Foundation

// Disposable opaque markers test file semantics, not vault encryption or owner data.
private let prior = Data("SYNTHETIC-OPAQUE-PRIOR-CIPHERTEXT".utf8)
private let replacement = Data("SYNTHETIC-OPAQUE-REPLACEMENT-CIPHERTEXT".utf8)
private let recovery = Data("SYNTHETIC-OPAQUE-RECOVERY-CIPHERTEXT".utf8)
private let canary = Data("SYNTHETIC-OUTSIDE-SCOPE-CANARY".utf8)
private let markerName = ".synthetic-file-boundary"
private let rootPrefix = "pulse-pilot-file-boundary-"

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
private enum Injected: Error { case beforeCommit }

private func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try condition() else { throw CheckFailure(label) }
}

private func info(_ url: URL) throws -> stat {
    var value = stat()
    guard lstat(url.path, &value) == 0 else { throw CheckFailure("fixture-lstat-failed") }
    return value
}

private func exists(_ url: URL) -> Bool {
    var value = stat()
    return lstat(url.path, &value) == 0
}

private func privateDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true,
        attributes: [.posixPermissions: NSNumber(value: 0o700)])
    guard chmod(url.path, 0o700) == 0 else { throw CheckFailure("fixture-directory-mode-failed") }
}

private func privateFile(_ url: URL, _ bytes: Data) throws {
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CheckFailure("fixture-file-create-failed") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    defer { try? handle.close() }
    try handle.write(contentsOf: bytes)
    guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else {
        throw CheckFailure("fixture-file-seal-failed")
    }
}

private func requirePrivateFile(_ url: URL) throws {
    let value = try info(url)
    try check(value.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), "not-regular-file")
    try check(value.st_uid == geteuid() && value.st_nlink == 1, "file-owner-or-link-count")
    try check(value.st_mode & 0o7777 == 0o600, "file-not-exact-0600")
}

private func reject(_ code: String = "pilot-file-scope", _ action: () throws -> Void) throws {
    do {
        try action()
        throw CheckFailure("unsafe-operation-was-accepted")
    } catch let error as WorkoutError {
        try check(error.code == code, "unexpected-error-code-" + error.code)
    }
}

private final class BoundarySuite {
    let root: URL
    var groups: [String] = []
    var rejectedCases = 0

    init(root: URL) { self.root = root }

    func area(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try privateDirectory(url)
        return url
    }

    func seed(_ directory: URL) throws {
        let files = try PilotVaultFiles(directory: directory)
        try files.withLock {
            try files.publish(prior, to: .active)
            try files.publish(recovery, to: .recovery)
        }
    }

    func baseline() throws {
        let parent = try area("baseline")
        let directory = parent.appendingPathComponent("data", isDirectory: true)
        let files = try PilotVaultFiles(directory: directory)
        try files.withLock {
            try check(!files.hasPayloads(), "new-directory-has-payloads")
            try check(files.read(.active, maxBytes: 1024) == nil, "absent-active-not-nil")
            try files.publish(prior, to: .active)
            try files.publish(recovery, to: .recovery)
            try check(files.hasPayloads(), "published-payloads-missing")
            try check(files.read(.active, maxBytes: prior.count) == prior, "exact-boundary-read")
            try check(files.read(.recovery, maxBytes: 1024) == recovery, "recovery-read")
        }
        let directoryInfo = try info(directory)
        try check(directoryInfo.st_mode & 0o7777 == 0o700, "directory-not-exact-0700")
        for name in ["active.pulsevault", "recovery.pulsevault", ".vault.lock"] {
            try requirePrivateFile(directory.appendingPathComponent(name))
        }
        try check(
            !exists(directory.appendingPathComponent(".vault.pending")),
            "successful-publish-left-pending")
        try files.withLock {
            try files.remove(.active)
            try files.remove(.active)
            try check(files.read(.active, maxBytes: 1024) == nil, "removed-active-remains")
            try check(
                files.read(.recovery, maxBytes: 1024) == recovery, "active-remove-changed-recovery")
            try files.remove(.recovery)
            try check(!files.hasPayloads(), "empty-slots-not-empty")
        }
        groups.append("private-modes-two-slots-bounded-read-and-logical-remove")
    }

    func hostileDirectory() throws {
        for kind in ["leaf-symlink", "ancestor-symlink", "broad-mode", "regular-file"] {
            let parent = try area("directory-" + kind)
            let outside = parent.appendingPathComponent("outside", isDirectory: true)
            try privateDirectory(outside)
            let sentinel = outside.appendingPathComponent("canary")
            try privateFile(sentinel, canary)
            let directory: URL
            switch kind {
            case "leaf-symlink":
                directory = parent.appendingPathComponent("data", isDirectory: true)
                guard symlink(outside.path, directory.path) == 0 else {
                    throw CheckFailure("fixture-symlink-failed")
                }
            case "ancestor-symlink":
                let alias = parent.appendingPathComponent("parent-link", isDirectory: true)
                guard symlink(outside.path, alias.path) == 0 else {
                    throw CheckFailure("fixture-parent-symlink-failed")
                }
                directory = alias.appendingPathComponent("data", isDirectory: true)
            case "broad-mode":
                directory = parent.appendingPathComponent("data", isDirectory: true)
                try privateDirectory(directory)
                guard chmod(directory.path, 0o755) == 0 else {
                    throw CheckFailure("fixture-chmod-failed")
                }
            default:
                directory = parent.appendingPathComponent("data")
                try privateFile(directory, canary)
            }
            let outsideNames = try FileManager.default.contentsOfDirectory(atPath: outside.path)
                .sorted()
            try reject {
                let files = try PilotVaultFiles(directory: directory)
                try files.withLock { try files.publish(replacement, to: .active) }
            }
            rejectedCases += 1
            try check(
                Data(contentsOf: sentinel) == canary, "directory-probe-changed-outside-canary")
            try check(
                FileManager.default.contentsOfDirectory(atPath: outside.path).sorted()
                    == outsideNames,
                "directory-probe-created-outside-content")
        }
        groups.append("hostile-directory-leaf-ancestor-mode-and-type")
    }

    func hostileComponents() throws {
        let components = [
            "active.pulsevault", "recovery.pulsevault", ".vault.lock", ".vault.pending",
        ]
        let kinds = ["symlink", "hardlink", "broad-mode", "directory", "fifo"]
        for component in components {
            let operations =
                component.hasSuffix(".pulsevault")
                ? ["read", "publish", "remove", "presence"] : ["lock"]
            for kind in kinds {
                for operation in operations {
                    let parent = try area(component + "-" + kind + "-" + operation)
                    let directory = parent.appendingPathComponent("data", isDirectory: true)
                    try seed(directory)
                    let sentinel = parent.appendingPathComponent("outside-canary")
                    try privateFile(sentinel, canary)
                    let path = directory.appendingPathComponent(component)
                    if exists(path) { try FileManager.default.removeItem(at: path) }
                    switch kind {
                    case "symlink":
                        guard symlink(sentinel.path, path.path) == 0 else {
                            throw CheckFailure("fixture-symlink-failed")
                        }
                    case "hardlink":
                        guard link(sentinel.path, path.path) == 0 else {
                            throw CheckFailure("fixture-hardlink-failed")
                        }
                    case "broad-mode":
                        try privateFile(path, replacement)
                        guard chmod(path.path, 0o644) == 0 else {
                            throw CheckFailure("fixture-chmod-failed")
                        }
                    case "directory": try privateDirectory(path)
                    default:
                        guard mkfifo(path.path, 0o600) == 0 else {
                            throw CheckFailure("fixture-fifo-failed")
                        }
                    }
                    let before = try info(path)
                    let sentinelBefore = try info(sentinel)
                    try reject {
                        let files = try PilotVaultFiles(directory: directory)
                        try files.withLock {
                            let slot: PilotVaultFiles.Slot =
                                component == "recovery.pulsevault" ? .recovery : .active
                            switch operation {
                            case "read": _ = try files.read(slot, maxBytes: 1024)
                            case "publish": try files.publish(replacement, to: slot)
                            case "remove": try files.remove(slot)
                            default: _ = try files.hasPayloads()
                            }
                        }
                    }
                    rejectedCases += 1
                    let after = try info(path)
                    try check(
                        before.st_ino == after.st_ino && before.st_mode == after.st_mode,
                        "rejection-replaced-or-repaired-hostile-component")
                    try check(
                        Data(contentsOf: sentinel) == canary,
                        "component-probe-changed-outside-canary")
                    try check(
                        info(sentinel).st_nlink == sentinelBefore.st_nlink,
                        "component-probe-unlinked-outside-canary")
                    // The other committed ciphertext must survive every hostile component.
                    if component != "active.pulsevault" {
                        try check(
                            Data(contentsOf: directory.appendingPathComponent("active.pulsevault"))
                                == prior,
                            "hostile-component-changed-healthy-active")
                    }
                    if component != "recovery.pulsevault" {
                        try check(
                            Data(
                                contentsOf: directory.appendingPathComponent("recovery.pulsevault"))
                                == recovery,
                            "hostile-component-changed-healthy-recovery")
                    }
                }
            }
        }
        groups.append("hostile-slot-lock-pending-symlinks-hardlinks-modes-types-and-fifos")
    }

    func oversizedReadAndPendingCleanup() throws {
        let parent = try area("bounds-cleanup")
        let directory = parent.appendingPathComponent("data", isDirectory: true)
        try seed(directory)
        let files = try PilotVaultFiles(directory: directory)
        try files.withLock {
            try reject("pilot-file-too-large") {
                _ = try files.read(.active, maxBytes: prior.count - 1)
            }
            try reject("pilot-file-too-large") { _ = try files.read(.active, maxBytes: 0) }
        }
        rejectedCases += 2
        let pending = directory.appendingPathComponent(".vault.pending")
        try privateFile(pending, replacement)
        try files.withLock {
            try check(!exists(pending), "verified-stale-pending-not-cleaned-under-lock")
            try check(
                files.read(.active, maxBytes: 1024) == prior, "pending-cleanup-changed-active")
            try check(
                files.read(.recovery, maxBytes: 1024) == recovery,
                "pending-cleanup-changed-recovery")
        }
        groups.append("oversized-read-and-guarded-stale-pending-cleanup")
    }

    func thrownBeforeCommit() throws {
        let parent = try area("throw-before-commit")
        let directory = parent.appendingPathComponent("data", isDirectory: true)
        try seed(directory)
        let files = try PilotVaultFiles(directory: directory)
        for operation in ["publish", "remove"] {
            do {
                try files.withLock {
                    if operation == "publish" {
                        try files.publish(
                            replacement, to: .active, beforeCommit: { throw Injected.beforeCommit })
                    } else {
                        try files.remove(.active, beforeCommit: { throw Injected.beforeCommit })
                    }
                }
                throw CheckFailure("injected-precommit-failure-not-propagated")
            } catch Injected.beforeCommit {}
            try files.withLock {
                try check(
                    files.read(.active, maxBytes: 1024) == prior, "throw-lost-prior-ciphertext")
                try check(
                    files.read(.recovery, maxBytes: 1024) == recovery, "throw-changed-recovery")
                try check(
                    !exists(directory.appendingPathComponent(".vault.pending")),
                    "throw-left-pending-after-relock")
            }
        }
        groups.append("throw-before-publish-and-remove-preserves-committed-ciphertext")
    }

    func killedBeforeCommit() throws {
        for operation in ["publish", "remove"] {
            let parent = try area("kill-" + operation)
            let directory = parent.appendingPathComponent("data", isDirectory: true)
            try seed(directory)
            let sentinel = parent.appendingPathComponent("outside-canary")
            try privateFile(sentinel, canary)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            child.arguments = ["--kill-" + operation, directory.path]
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            try child.run()
            child.waitUntilExit()
            try check(
                child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                "child-did-not-stop-at-sigkill-hook")
            let pending = directory.appendingPathComponent(".vault.pending")
            if operation == "publish" {
                try requirePrivateFile(pending)
                try check(
                    Data(contentsOf: pending) == replacement,
                    "kill-did-not-leave-complete-opaque-pending")
            }
            try check(
                Data(contentsOf: directory.appendingPathComponent("active.pulsevault")) == prior,
                "kill-lost-prior-ciphertext-before-reopen")
            let reopened = try PilotVaultFiles(directory: directory)
            try reopened.withLock {
                try check(!exists(pending), "kill-pending-not-cleaned-on-relock")
                try check(
                    reopened.read(.active, maxBytes: 1024) == prior, "reopen-lost-prior-ciphertext")
                try check(
                    reopened.read(.recovery, maxBytes: 1024) == recovery, "kill-changed-recovery")
                try reopened.publish(replacement, to: .active)
                try check(
                    reopened.read(.active, maxBytes: 1024) == replacement, "retry-did-not-publish")
            }
            try check(Data(contentsOf: sentinel) == canary, "kill-changed-outside-canary")
        }
        groups.append("two-real-sigkill-precommit-stops-reopen-cleanup-and-retry")
    }

    func run() throws -> [String: Any] {
        try baseline()
        try hostileDirectory()
        try hostileComponents()
        try oversizedReadAndPendingCleanup()
        try thrownBeforeCommit()
        try killedBeforeCommit()
        return [
            "status": "PASS", "synthetic_only": true, "groups": groups,
            "rejected_cases": rejectedCases, "process_kills": 2,
            "real_owner_data": false, "encryption_verified": false,
            "physical_secure_erasure_verified": false, "power_loss_verified": false,
        ]
    }
}

@main
private struct PilotFileBoundaryChecks {
    static func child(_ operation: String, directory: URL) throws -> Never {
        let root = directory.deletingLastPathComponent().deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix(rootPrefix),
            root.path == root.resolvingSymlinksInPath().path
        else { throw CheckFailure("child-not-disposable-root") }
        let marker = root.appendingPathComponent(markerName)
        try requirePrivateFile(marker)
        try check(Data(contentsOf: marker) == canary, "child-not-synthetic-fixture")
        let files = try PilotVaultFiles(directory: directory)
        try files.withLock {
            let stop: () throws -> Void = {
                _ = Darwin.kill(getpid(), SIGKILL)
                Darwin._exit(73)
            }
            if operation == "--kill-publish" {
                try files.publish(replacement, to: .active, beforeCommit: stop)
            } else {
                try files.remove(.active, beforeCommit: stop)
            }
        }
        throw CheckFailure("child-never-reached-stop-hook")
    }

    static func main() throws {
        if CommandLine.arguments.count == 3,
            ["--kill-publish", "--kill-remove"].contains(CommandLine.arguments[1])
        {
            try child(
                CommandLine.arguments[1], directory: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        guard CommandLine.arguments.count == 1 else {
            throw CheckFailure("no-external-data-arguments-supported")
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(rootPrefix + UUID().uuidString, isDirectory: true)
        try privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        try privateFile(root.appendingPathComponent(markerName), canary)
        let result = try BoundarySuite(root: root).run()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
