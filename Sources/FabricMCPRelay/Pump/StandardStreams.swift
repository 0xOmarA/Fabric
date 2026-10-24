package import Foundation
import Synchronization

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
        let box = ReadResult()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.install(continuation)
                queue.async {
                    let data = FileHandle.standardInput.availableData
                    box.finish(data.isEmpty ? nil : data)
                }
            }
        } onCancel: {
            box.finish(nil)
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

/// One read's result, delivered once: by the read or by the cancellation, whichever comes first.
private final class ReadResult: Sendable {
    /// The state.
    private let state = Mutex<State>(.waiting)

    /// Where the result is.
    private enum State {
        /// Nothing yet.
        case waiting
        /// The continuation waits for the result.
        case installed(CheckedContinuation<Data?, Never>)
        /// The result came before the continuation was installed.
        case early(Data?)
        /// Delivered.
        case done
    }

    /// Installs the continuation, resuming it at once if the result is already there.
    func install(_ continuation: CheckedContinuation<Data?, Never>) {
        let early: Data?? = state.withLock { state in
            switch state {
            case .waiting:
                state = .installed(continuation)
                return .none
            case .early(let data):
                state = .done
                return .some(data)
            case .installed, .done:
                return .none
            }
        }
        if let early {
            continuation.resume(returning: early)
        }
    }

    /// Delivers the result once.
    func finish(_ data: Data?) {
        let waiting: CheckedContinuation<Data?, Never>? = state.withLock { state in
            switch state {
            case .waiting:
                state = .early(data)
                return nil
            case .installed(let continuation):
                state = .done
                return continuation
            case .early, .done:
                return nil
            }
        }
        waiting?.resume(returning: data)
    }
}
