internal import Darwin
import Foundation

/// The bridge's file access for `FileInput` transfers (agent access 3.2 step 6, 7.7): `open` with `O_NOFOLLOW` (a
/// symbolic link as the last component is refused) and `fstat` on the open descriptor, so what is checked is what is
/// read, and reads with the client's own rights. The resolved path is the path with its folders' links resolved,
/// accepted only when it names the same device and inode as the open descriptor (`F_GETPATH` is a variadic `fcntl`,
/// which Swift cannot call). Bytes are never parsed or logged.
///
/// This is the unsafe island of backbone 1.6 for the relay: `open`, `fstat` and `stat` take C strings and
/// out-pointers.
package struct PosixRelayFiles: RelayFiles {
    /// The system's file access.
    package init() {}

    /// What is at `path`, read from the opened descriptor.
    package func stat(_ path: String) -> FileStatAnswer {
        switch Self.open(path) {
        case .failure(let reason):
            return .refused(reason)
        case .success(let opened):
            defer { Darwin.close(opened.descriptor) }
            return .found(opened.stat)
        }
    }

    /// The file's bytes in chunks, refused unless the opened file still equals `expected` and fits `maxBytes`.
    package func read(_ path: String, expected: FileStat, maxBytes: Int64, chunkBytes: Int) -> AsyncStream<FileReadPart> {
        AsyncStream { continuation in
            switch Self.open(path) {
            case .failure(let reason):
                continuation.yield(.refused(reason))
            case .success(let opened):
                let handle = FileHandle(fileDescriptor: opened.descriptor, closeOnDealloc: true)
                if opened.stat != expected {
                    continuation.yield(.refused(.changed))
                } else if opened.stat.size > maxBytes {
                    continuation.yield(.refused(.tooLarge))
                } else {
                    Self.stream(handle, size: opened.stat.size, chunkBytes: chunkBytes, into: continuation)
                }
                try? handle.close()
            }
            continuation.finish()
        }
    }

    /// Streams the opened file; a file that grew or shrank while it was read is `changed`.
    private static func stream(
        _ handle: FileHandle, size: Int64, chunkBytes: Int, into continuation: AsyncStream<FileReadPart>.Continuation
    ) {
        var sent: Int64 = 0
        while let chunk = try? handle.read(upToCount: chunkBytes), !chunk.isEmpty {
            sent += Int64(chunk.count)
            guard sent <= size else {
                continuation.yield(.refused(.changed))
                return
            }
            continuation.yield(.chunk(chunk))
        }
        continuation.yield(sent == size ? .end(size: sent) : .refused(.changed))
    }

    /// An opened regular file and its stat.
    private struct Opened {
        /// The descriptor.
        let descriptor: Int32
        /// Its stat.
        let stat: FileStat
    }

    /// Opens `path` read-only without following a final symbolic link, and stats the descriptor.
    private static func open(_ path: String) -> Result<Opened, FileRefusal> {
        let descriptor = unsafe Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return .failure(refusal(errno))
        }
        var info = Darwin.stat()
        guard unsafe fstat(descriptor, &info) == 0 else {
            Darwin.close(descriptor)
            return .failure(.notPermitted)
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            return .failure(.notRegular)
        }
        let resolved = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        var named = Darwin.stat()
        guard unsafe lstat(resolved, &named) == 0, named.st_dev == info.st_dev, named.st_ino == info.st_ino else {
            Darwin.close(descriptor)
            return .failure(.changed)
        }
        let stat = FileStat(
            resolvedPath: resolved, device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec))
        return .success(Opened(descriptor: descriptor, stat: stat))
    }

    /// The refusal for an `open` error.
    private static func refusal(_ code: Int32) -> FileRefusal {
        switch code {
        case ENOENT, ENOTDIR: .notFound
        case ELOOP, EISDIR: .notRegular
        default: .notPermitted
        }
    }
}

extension FileRefusal: Error {}
