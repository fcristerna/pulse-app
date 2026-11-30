import Darwin
import Foundation

/// This bounded spike accepts only a regular rollback-journal primary without sidecars.
/// Current staged stores use that mode. No immutable=1 or sidecar suppression is used.
enum ExistingSQLitePrimary {
    static func validate(_ file: URL) throws {
        guard file.isFileURL, file.path == file.standardizedFileURL.path,
            !file.path.utf8.contains(0), file.query == nil, file.fragment == nil
        else {
            throw WorkoutError("existing-sqlite-scope", "A bound local primary file is required.")
        }
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if errno == ENOENT {
                throw WorkoutError("existing-sqlite-absent", "The bound primary does not exist.")
            }
            throw WorkoutError(
                "existing-sqlite-unavailable", "The existing database file is inaccessible.")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
            info.st_size >= 100, info.st_size <= 8 * 1_024 * 1_024
        else {
            throw WorkoutError(
                "existing-sqlite-scope", "The existing primary is unsupported or exceeds its bound."
            )
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            var sidecar = stat()
            guard lstat(file.path + suffix, &sidecar) != 0, errno == ENOENT else {
                throw WorkoutError(
                    "existing-sqlite-sidecar",
                    "This reader requires a quiet rollback-journal primary.")
            }
        }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw WorkoutError(
                "existing-sqlite-unavailable", "The existing database primary could not be read.")
        }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == info.st_dev,
            opened.st_ino == info.st_ino,
            opened.st_size == info.st_size
        else {
            throw WorkoutError(
                "existing-sqlite-unavailable", "The existing primary changed while it was opened.")
        }
        var header = [UInt8](repeating: 0, count: 100)
        let readCount = header.withUnsafeMutableBytes {
            pread(descriptor, $0.baseAddress, $0.count, 0)
        }
        guard readCount == 100, Array(header.prefix(16)) == Array("SQLite format 3\0".utf8),
            header[18] == 1, header[19] == 1
        else {
            throw WorkoutError(
                "existing-sqlite-format",
                "The existing primary is not a supported rollback-journal SQLite file.")
        }
    }
}
