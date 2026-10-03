package import Foundation
internal import Synchronization

/// The standard output of a child process, split into lines, from the moment the process launched.
///
/// Peers and the proxy write one JSON document per line (ES 1.13.2). Buffering from launch means a test that
/// attaches after an early event still sees it. Appends come from the pipe's readability handler on an
/// arbitrary thread, reads from the test's task; one lock guards both.
package final class LineBuffer: Sendable {
    /// The guarded state.
    private let state = Mutex<State>(State())

    /// Creates an empty buffer.
    package init() {}

    /// Adds bytes read from the pipe; complete lines become available, a trailing partial line waits.
    package func append(_ data: Data) {
        state.withLock { state in
            state.pending.append(contentsOf: data)
            while let newline = state.pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = state.pending[..<newline]
                state.lines.append(String(decoding: line, as: UTF8.self))
                state.pending.removeSubrange(...newline)
            }
        }
    }

    /// Marks the stream as ended.
    package func close() {
        state.withLock { $0.end = .closed }
    }

    /// Every complete line so far.
    package var lines: [String] {
        state.withLock { $0.lines }
    }

    /// The lines from `index` on.
    package func lines(from index: Int) -> [String] {
        state.withLock { Array($0.lines.dropFirst(index)) }
    }

    /// Whether the stream ended.
    package var isClosed: Bool {
        state.withLock { $0.end == .closed }
    }

    /// Whether the stream is still being written.
    private enum StreamEnd: Sendable, Equatable {
        /// The writer may still send bytes.
        case open
        /// The writer closed the pipe.
        case closed
    }

    /// The buffered bytes and lines.
    private struct State {
        /// Bytes of an incomplete trailing line.
        var pending: [UInt8] = []
        /// Complete lines in arrival order.
        var lines: [String] = []
        /// Whether the writer closed the pipe.
        var end = StreamEnd.open
    }
}
