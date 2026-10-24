package import Foundation

/// The bridge's file access for `FileInput` transfers (agent access 3.2 step 6, 7.7): it opens with `O_NOFOLLOW`,
/// reads with the client's own rights and never parses or logs a byte. The bridge's implementation is
/// `PosixRelayFiles`; tests supply their own.
package protocol RelayFiles: Sendable {
    /// What is at `path`, read from the opened descriptor, or why it was refused. Reads nothing.
    func stat(_ path: String) -> FileStatAnswer
    /// The file's bytes in chunks of at most `chunkBytes`, refused with `changed` unless it still equals `expected`,
    /// and with `tooLarge` past `maxBytes`.
    func read(_ path: String, expected: FileStat, maxBytes: Int64, chunkBytes: Int) -> AsyncStream<FileReadPart>
}

/// The answer to a stat.
package enum FileStatAnswer: Sendable, Hashable {
    /// A regular file.
    case found(FileStat)
    /// Refused, with a closed reason.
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
