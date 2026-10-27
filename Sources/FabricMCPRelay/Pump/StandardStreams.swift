package import Foundation

/// The process's own stdin, stdout and stderr as a `RelayTerminal` (the bridge and the test host's relay). A read
/// blocks a dispatch thread, never a task: a cancelled read answers `nil` at once, so the pump ends within its 100 ms
/// even while the client keeps stdin open. Writing to a client that went away fails quietly instead of raising
/// `SIGPIPE`.
package final class StandardStreams: RelayTerminal, Sendable {
    /// Where reads block.
    private let queue = DispatchQueue(label: "fabric-mcp.stdin")

    /// The process's streams; broken pipes become write errors.
    package init() {
        signal(SIGPIPE, SIG_IGN)
    }

    /// The next stdin bytes, `nil` at end of input or once the task is cancelled.
    package func read(maximum: Int) async -> Data? {
        let answer = OneAnswer<Data?>()
        let queue = queue
        return await withTaskCancellationHandler {
            await answer.wait {
                queue.async {
                    let data = FileHandle.standardInput.availableData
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
