import Foundation
import Synchronization

/// The bridge's file access for `FileInput` transfers (agent access 3.2 step 6, 7.7): `open` with `O_NOFOLLOW` (a
/// symbolic link as the last component is refused) and `O_NONBLOCK` (opening a FIFO or a device never waits for a
/// peer or a carrier; the flag is cleared once the descriptor is known to be a regular file), and `fstat` on the open
/// descriptor, so what is checked is what is read, and reads with the client's own rights. The resolved path is the
/// path with its folders' links resolved, accepted only when it names the same device and inode as the open descriptor
/// (`F_GETPATH` is a variadic `fcntl`, which Swift cannot call). A read opens the file and then reads one chunk per
/// call, so at most one chunk is ever held (CR-W12-67). Bytes are never parsed or logged.
///
/// `open`, `fstat` and `lstat` take C strings and out-pointers, so they live in the relay's unsafe island of backbone
/// 1.6 (`RelayFileCalls`); every check here reads their plain results.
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

    /// Opens the file for a chunked read, refused unless it still equals `expected` and fits `maxBytes`.
    package func open(_ path: String, expected: FileStat, maxBytes: Int64) -> FileOpening {
        switch Self.open(path) {
        case .failure(let reason):
            return .refused(reason)
        case .success(let opened):
            guard opened.stat == expected else {
                Darwin.close(opened.descriptor)
                return .refused(.changed)
            }
            guard opened.stat.size <= maxBytes else {
                Darwin.close(opened.descriptor)
                return .refused(.tooLarge)
            }
            return .opened(PosixFileReader(descriptor: opened.descriptor, size: opened.stat.size))
        }
    }

    /// An opened regular file and its stat.
    private struct Opened {
        /// The descriptor.
        let descriptor: Int32
        /// Its stat.
        let stat: FileStat
    }

    /// Opens `path` read-only without following a final symbolic link and without waiting on a FIFO or a device,
    /// stats the descriptor, and clears `O_NONBLOCK` once it is a regular file.
    private static func open(_ path: String) -> Result<Opened, FileRefusal> {
        let descriptor: Int32
        switch RelayFileCalls.openWithoutFollowing(path) {
        case .failed(let code):
            return .failure(refusal(code))
        case .opened(let opened):
            descriptor = opened
        }
        guard let info = RelayFileCalls.status(of: descriptor) else {
            Darwin.close(descriptor)
            return .failure(.notPermitted)
        }
        guard info.kind == .regular else {
            Darwin.close(descriptor)
            return .failure(.notRegular)
        }
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            Darwin.close(descriptor)
            return .failure(.notPermitted)
        }
        let resolved = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        guard let named = RelayFileCalls.entryStatus(at: resolved), named.device == info.device, named.inode == info.inode else {
            Darwin.close(descriptor)
            return .failure(.changed)
        }
        let stat = FileStat(
            resolvedPath: resolved, device: info.device, inode: info.inode, size: info.size,
            modifiedSeconds: info.modifiedSeconds, modifiedNanoseconds: info.modifiedNanoseconds)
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

/// One opened regular file, read a chunk per call; a file that grew or shrank while it was read is `changed`.
final class PosixFileReader: RelayFileReader {
    /// The read so far, or its end.
    private let state: Mutex<ReaderState>

    /// Where a read is.
    private enum ReaderState {
        /// Open: the handle, the size the user allowed and the bytes read so far.
        case reading(FileHandle, size: Int64, sent: Int64)
        /// Ended or closed.
        case finished
    }

    /// A reader of `descriptor`, which it closes, expecting `size` bytes.
    init(descriptor: Int32, size: Int64) {
        state = Mutex(.reading(FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), size: size, sent: 0))
    }

    /// Reads the next chunk; the end and every refusal close the file.
    func next(chunkBytes: Int) -> FileReadPart {
        state.withLock { state in
            guard case .reading(let handle, let size, let sent) = state else {
                return .refused(.changed)
            }
            let part: FileReadPart
            let total: Int64
            switch Result(catching: { try handle.read(upToCount: chunkBytes) }) {
            case .success(let chunk?) where !chunk.isEmpty:
                total = sent + Int64(chunk.count)
                part = total <= size ? .chunk(chunk) : .refused(.changed)
            case .success:
                total = sent
                part = sent == size ? .end(size: sent) : .refused(.changed)
            case .failure:
                total = sent
                part = .refused(.changed)
            }
            if case .chunk = part {
                state = .reading(handle, size: size, sent: total)
            } else {
                try? handle.close()
                state = .finished
            }
            return part
        }
    }

    /// Closes the file.
    func close() {
        state.withLock { state in
            if case .reading(let handle, _, _) = state {
                try? handle.close()
            }
            state = .finished
        }
    }
}

extension FileRefusal: Error {}
