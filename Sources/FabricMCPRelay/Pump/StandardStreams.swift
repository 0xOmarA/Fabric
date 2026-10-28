package import Foundation

/// The process's own stdin, stdout and stderr as a `RelayTerminal` (the bridge and the test host's relay). A read
/// blocks a dispatch thread, never a task: a cancelled read answers `nil` at once, so the pump ends within its 100 ms
/// even while the client keeps stdin open. Writing to a client that went away fails quietly instead of raising
/// `SIGPIPE`.
package final class StandardStreams: RelayTerminal, Sendable {
    /// Where reads block.
    private let queue = DispatchQueue(label: "fabric-mcp.stdin")
    /// Where the bytes come from: stdin, or in tests a file or pipe standing in for it.
    private let input: FileHandle
    /// How a read of `input` is bounded, settled once because a descriptor never changes kind.
    private let kind: InputKind

    /// The process's streams reading `input` (stdin unless a test names another); broken pipes become write errors.
    package init(input: FileHandle = .standardInput) {
        signal(SIGPIPE, SIG_IGN)
        self.input = input
        kind = InputKind(of: input)
    }

    /// The next input bytes, at most `maximum` of them from a regular file, `nil` at end of input or once the task is
    /// cancelled.
    package func read(maximum: Int) async -> Data? {
        let answer = OneAnswer<Data?>()
        let queue = queue
        let input = input
        let kind = kind
        return await withTaskCancellationHandler {
            await answer.wait {
                queue.async {
                    let data = kind.read(input, maximum: maximum)
                    answer.give(data.isEmpty ? nil : data)
                }
            }
        } onCancel: {
            answer.give(nil)
        }
    }

    /// Writes stdout bytes; a closed stdout is ignored (the client is gone).
    package func writeOutput(_ bytes: Data) {
        try? FileHandle.standardOutput.write(contentsOf: bytes)
    }

    /// Writes one fixed line to stderr.
    package func writeNotice(_ notice: BridgeNotice) {
        try? FileHandle.standardError.write(contentsOf: notice.bytes)
    }
}

/// What kind of descriptor the input is, because the two kinds bound a read differently (agent access 3.2: the bridge
/// never holds more than one inbound chunk of a read).
private enum InputKind: Sendable {
    /// A regular file: a read that names a count returns at once with up to that count, so the count bounds it; a
    /// read of whatever is available would read the whole file.
    case regularFile
    /// A pipe, socket or terminal: a read that names a count would wait for that count, so the read answers what
    /// has arrived, which the kernel's buffer for the descriptor bounds.
    case stream

    /// The kind of `handle`'s descriptor, from the descriptor's own entry in `/dev/fd`, which describes the open file
    /// itself rather than following a link. A descriptor that cannot be described is read as a stream, which never
    /// waits for more than has arrived.
    init(of handle: FileHandle) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: "/dev/fd/\(handle.fileDescriptor)")
        self = (attributes?[.type] as? FileAttributeType) == .typeRegular ? .regularFile : .stream
    }

    /// One read of `handle` by this kind's bound; empty at end of input or when the read fails, which ends the pump
    /// as end of input does.
    func read(_ handle: FileHandle, maximum: Int) -> Data {
        switch self {
        case .regularFile:
            (try? handle.read(upToCount: maximum)) ?? Data()
        case .stream:
            handle.availableData
        }
    }
}
