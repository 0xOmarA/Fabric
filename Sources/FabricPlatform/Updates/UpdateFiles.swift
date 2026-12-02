internal import Darwin
internal import Foundation

/// The inode remains in place between updates. Closing the descriptor releases the kernel lock even after a crash.
final class UpdateFileLock: Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }

    deinit { _ = close(descriptor) }

    enum Mode {
        case reading
        case writing
    }

    static func take(_ file: URL, mode: Mode, wait: Bool, sharedInode: Bool = false) throws -> UpdateFileLock? {
        let flags: Int32 = mode == .reading && sharedInode ? O_RDONLY : O_RDWR
        let descriptor = unsafe open(file.path, flags | O_CLOEXEC | O_NOFOLLOW | (sharedInode ? 0 : O_CREAT), 0o600)
        guard descriptor >= 0 else { throw UpdateProblem.protectedLocation }
        var info = stat()
        let isValid = unsafe fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_nlink == 1 && info.st_mode & (sharedInode ? 0o022 : 0o077) == 0 &&
            (mode == .reading && sharedInode || info.st_uid == geteuid())
        guard isValid else {
            _ = close(descriptor)
            throw UpdateProblem.protectedLocation
        }
        let operation = (mode == .reading ? LOCK_SH : LOCK_EX) | (wait ? 0 : LOCK_NB)
        while flock(descriptor, operation) != 0 {
            let failure = errno
            if failure == EINTR { continue }
            _ = close(descriptor)
            if failure == EWOULDBLOCK { return nil }
            throw UpdateProblem.protectedLocation
        }
        return UpdateFileLock(descriptor)
    }
}

enum UpdateFiles {
    static func makePrivateDirectory(_ directory: URL, intermediates: Bool = false) throws {
        if intermediates {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } else if unsafe mkdir(directory.path, 0o700) != 0, errno != EEXIST {
            throw UpdateProblem.protectedLocation
        }
        var info = stat()
        guard unsafe lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw UpdateProblem.protectedLocation }
    }

    static func read<T: Decodable>(_ file: URL, as: T.Type, limit: Int = 2_100_000) throws -> T? {
        let descriptor = unsafe open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if descriptor < 0, errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw UpdateProblem.protectedLocation }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_mode & 0o022 == 0, info.st_size <= limit,
              let data = try handle.read(upToCount: limit + 1), data.count == info.st_size else {
            throw UpdateProblem.needsRepair
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func write<T: Encodable>(_ value: T, to file: URL, permissions: mode_t = 0o600) throws {
        let directory = file.deletingLastPathComponent()
        let temporary = directory.appending(path: ".write-\(UUID().uuidString)")
        let descriptor = unsafe open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, permissions)
        guard descriptor >= 0 else { throw UpdateProblem.protectedLocation }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try handle.write(contentsOf: JSONEncoder().encode(value))
        try flush(handle.fileDescriptor)
        guard unsafe rename(temporary.path, file.path) == 0 else { throw UpdateProblem.needsRepair }
        try synchronize(directory)
        try flush(handle.fileDescriptor)
    }

    static func flush(_ descriptor: Int32) throws {
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw UpdateProblem.needsRepair }
    }

    static func synchronize(_ directory: URL) throws {
        let descriptor = unsafe open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw UpdateProblem.protectedLocation }
        defer { _ = close(descriptor) }
        guard fsync(descriptor) == 0 else { throw UpdateProblem.needsRepair }
    }
}
