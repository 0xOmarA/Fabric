package import Foundation

/// The bridge's file access for `FileInput` transfers (agent access 3.2 step 6, 7.7): it opens with `O_NOFOLLOW`,
/// reads with the client's own rights and never parses or logs a byte. The bridge's implementation is
/// `PosixRelayFiles`; tests supply their own.
///
/// Every call may block (a slow volume, a file system that stalls), so the pump never makes one on its own actor: its
/// `FileWorker` runs them on a dispatch queue of their own, and the pump keeps relaying lines meanwhile (CR-W12-67).
package protocol RelayFiles: Sendable {
    /// What is at `path`, read from the opened descriptor, or why it was refused. Reads nothing.
    func stat(_ path: String) -> FileStatAnswer
    /// Opens `path` for one read, refused with `changed` unless it still equals `expected`, and with `tooLarge` past
    /// `maxBytes`. Reads nothing: the reader reads one chunk per call, so the bridge never holds more than one.
    func open(_ path: String, expected: FileStat, maxBytes: Int64) -> FileOpening
}

/// One opened file, read a chunk at a time.
package protocol RelayFileReader: Sendable {
    /// The next part: at most `chunkBytes` of the file, its end once every byte was read, or why it stopped (a file
    /// that grew or shrank while it was read is `changed`). After an end or a refusal it answers `changed`.
    func next(chunkBytes: Int) -> FileReadPart
    /// Closes the file; a read in progress finishes first.
    func close()
}

/// The answer to a stat.
package enum FileStatAnswer: Sendable, Hashable {
    /// A regular file.
    case found(FileStat)
    /// Refused, with a closed reason.
    case refused(FileRefusal)
}

/// The answer to an open for reading.
package enum FileOpening: Sendable {
    /// The file, ready to be read in chunks.
    case opened(any RelayFileReader)
    /// Refused, with a closed reason; nothing was read.
    case refused(FileRefusal)
}

/// One step of a file read.
package enum FileReadPart: Sendable, Hashable {
    /// The next bytes.
    case chunk(Data)
    /// The read finished after this many bytes.
    case end(size: Int64)
    /// The read was refused or stopped.
    case refused(FileRefusal)
}

/// A request the agent made, queued for the pump's one file worker.
enum FileRequest: Sendable {
    /// `AgentFrame.statFile`.
    case stat(transfer: TransferID, path: String)
    /// `AgentFrame.readFile`.
    case read(transfer: TransferID, path: String, expected: FileStat, maxBytes: Int64)
}

/// Runs the blocking file calls of one pump, one at a time, on a dispatch queue of their own, so neither the pump's
/// actor nor a thread of the cooperative pool ever waits on the file system. A cancelled call answers its fallback at
/// once; the blocked call, if any, finishes on the queue and its answer is dropped.
struct FileWorker: Sendable {
    /// The file access.
    private let files: any RelayFiles
    /// Where the calls run, in order.
    private let queue = DispatchQueue(label: "fabric-mcp.files")

    /// A worker over `files`.
    init(files: any RelayFiles) {
        self.files = files
    }

    /// `RelayFiles.stat` off the caller.
    func stat(_ path: String) async -> FileStatAnswer {
        let files = files
        return await run(ifCancelled: .refused(.notPermitted)) { files.stat(path) }
    }

    /// `RelayFiles.open` off the caller; a reader opened after the caller was cancelled is closed.
    func open(_ path: String, expected: FileStat, maxBytes: Int64) async -> FileOpening {
        let files = files
        return await run(ifCancelled: .refused(.notPermitted)) {
            files.open(path, expected: expected, maxBytes: maxBytes)
        } discarding: { opening in
            if case .opened(let reader) = opening {
                reader.close()
            }
        }
    }

    /// The reader's next chunk, off the caller.
    func next(_ reader: any RelayFileReader, chunkBytes: Int) async -> FileReadPart {
        await run(ifCancelled: .refused(.changed)) { reader.next(chunkBytes: chunkBytes) }
    }

    /// Closes the reader after any call already queued for it.
    func close(_ reader: any RelayFileReader) {
        queue.async { reader.close() }
    }

    /// Runs `work` on the queue; a cancelled caller gets `fallback` at once, and an answer that arrives after that is
    /// handed to `discard`.
    private func run<Answer: Sendable>(
        ifCancelled fallback: Answer, _ work: @escaping @Sendable () -> Answer,
        discarding discard: @escaping @Sendable (Answer) -> Void = { _ in }
    ) async -> Answer {
        let answer = OneAnswer<Answer>()
        let queue = queue
        return await withTaskCancellationHandler {
            await answer.wait {
                queue.async {
                    let value = work()
                    if !answer.give(value) {
                        discard(value)
                    }
                }
            }
        } onCancel: {
            _ = answer.give(fallback)
        }
    }
}
