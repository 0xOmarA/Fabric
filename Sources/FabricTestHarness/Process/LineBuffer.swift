package import Foundation
internal import Synchronization

/// The output of a child process, split into lines, from the moment the process launched.
///
/// Peers and the proxy write one JSON document per line (ES 1.13.2) and tuwunel logs its listening address as a
/// line. Buffering from launch means a test that attaches after an early event still sees it. Appends come from the
/// pipe's readability handler (or the log watcher) on an arbitrary thread, reads and waits from the test's task;
/// one lock guards both.
///
/// Nothing that reads the buffer polls it: a waiter registers a watcher, which the appending thread calls with every
/// new line, in order, and once more at the end of the stream (ES 1.13.1). A wait therefore ends the moment its line
/// arrives or the writer closes the stream, and never because some time passed; a hang is the test's to report.
package final class LineBuffer: Sendable {
    /// The guarded state.
    private let state = Mutex<State>(State())

    /// Creates an empty buffer.
    package init() {}

    /// Adds bytes read from the pipe; complete lines become available, a trailing partial line waits.
    ///
    /// Every watcher sees each new line before this returns, inside the lock, so the order of lines is the same
    /// for every watcher and for `lines`.
    package func append(_ data: Data) {
        state.withLock { state in
            state.pending.append(contentsOf: data)
            while let newline = state.pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: state.pending[..<newline], as: UTF8.self)
                state.pending.removeSubrange(...newline)
                let index = state.lines.count
                state.lines.append(line)
                state.watchers = state.watchers.filter { _, entry in
                    index < entry.firstIndex || entry.watcher.onLine(line) == .keepWatching
                }
            }
        }
    }

    /// Marks the stream as ended and tells every watcher; a second call does nothing.
    package func close() {
        let ended = state.withLock { state -> [LineWatcher] in
            guard state.end == .open else {
                return []
            }
            state.end = .closed
            defer { state.watchers = [:] }
            return state.watchers.values.map(\.watcher)
        }
        for watcher in ended {
            watcher.onEnd()
        }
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

    /// How many watchers are registered right now: a finished, cancelled or ended wait leaves none behind, which the
    /// harness's own tests count.
    var watcherCount: Int {
        state.withLock { $0.watchers.count }
    }

    /// Calls `watcher` with every line from `index` on (the ones already buffered first, then each new one as it
    /// arrives) until it answers `LineWatchStep.stopWatching`, and with the end of the stream; returns the
    /// token that `unwatch(_:)` takes. An `index` beyond the buffered lines skips the new lines below it too, so a
    /// wait for the fifth line of a process that printed two so far gets the fifth, not the third.
    ///
    /// The calls happen inside the buffer's lock, on the appending thread or, for the lines already buffered,
    /// on the caller's: a watcher records or hands on what it sees and must not call back into the buffer.
    @discardableResult
    package func watch(from index: Int = 0, _ watcher: LineWatcher) -> LineWatchToken {
        let token = LineWatchToken()
        let ended = state.withLock { state -> Bool in
            for line in state.lines.dropFirst(index) where watcher.onLine(line) == .stopWatching {
                return false
            }
            guard state.end == .open else {
                return true
            }
            state.watchers[token] = RegisteredWatcher(watcher: watcher, firstIndex: index)
            return false
        }
        if ended {
            watcher.onEnd()
        }
        return token
    }

    /// Stops calling the watcher of `token`; it gets no end call either. Unknown or finished tokens do nothing.
    package func unwatch(_ token: LineWatchToken) {
        _ = state.withLock { $0.watchers.removeValue(forKey: token) }
    }

    /// The first line from `index` on that satisfies `predicate`, waiting for it as long as the stream is open.
    ///
    /// The wait ends with the line, with the end of the stream (the process and every process holding its output
    /// are gone), or with the cancellation of the calling task (a test's time limit), never after a time.
    package func firstLine(
        from index: Int = 0, where predicate: @escaping @Sendable (String) -> Bool
    ) async -> LineSearch {
        let wait = LineWait()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<LineSearch, Never>) in
                guard wait.arm(continuation) else {
                    return
                }
                let token = watch(
                    from: index,
                    LineWatcher(
                        onLine: { line in
                            guard predicate(line) else {
                                return .keepWatching
                            }
                            wait.finish(.found(line))
                            return .stopWatching
                        },
                        onEnd: { wait.finish(.ended) }))
                wait.attach(token: token, to: self)
            }
        } onCancel: {
            wait.finish(.cancelled)
        }
    }

    /// The lines from `index` on as an asynchronous sequence that follows the stream: the buffered ones first,
    /// then each new one as it arrives; it finishes at the end of the stream or when its consumer goes away.
    package func stream(from index: Int = 0) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        let token = watch(
            from: index,
            LineWatcher(
                onLine: { line in
                    switch continuation.yield(line) {
                    case .terminated: .stopWatching
                    case .enqueued, .dropped: .keepWatching
                    @unknown default: .keepWatching
                    }
                },
                onEnd: { continuation.finish() }))
        continuation.onTermination = { [weak self] _ in
            self?.unwatch(token)
        }
        return stream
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
        /// The watchers still interested in new lines, by token.
        var watchers: [LineWatchToken: RegisteredWatcher] = [:]
    }

    /// A watcher with the index of the first line it asked for.
    private struct RegisteredWatcher {
        /// What to call.
        let watcher: LineWatcher
        /// The index `watch(from:_:)` was given; lines below it are not the watcher's.
        let firstIndex: Int
    }
}

/// What a watcher of a `LineBuffer` does with each line and with the end of the stream.
///
/// Both closures run inside the buffer's lock (see `LineBuffer.watch(from:_:)`), so they only record, resume or
/// yield; they never block and never call back into the buffer.
package struct LineWatcher: Sendable {
    /// Called with each line in order; the answer says whether the watcher wants the next one.
    package let onLine: @Sendable (String) -> LineWatchStep
    /// Called once when the stream ends while the watcher still watches.
    package let onEnd: @Sendable () -> Void

    /// A watcher made of its two reactions.
    package init(onLine: @escaping @Sendable (String) -> LineWatchStep, onEnd: @escaping @Sendable () -> Void) {
        self.onLine = onLine
        self.onEnd = onEnd
    }
}

/// Whether a line watcher wants more lines.
package enum LineWatchStep: Sendable, Equatable {
    /// Call the watcher with the next line too.
    case keepWatching
    /// The watcher is done; it gets no further line and no end call.
    case stopWatching
}

/// The identity of one registered watcher, so its owner can take it out again.
package struct LineWatchToken: Hashable, Sendable {
    /// A unique value per registration.
    private let identifier = UUID()

    /// A fresh token.
    init() {}
}

/// How a wait for a line ended.
package enum LineSearch: Sendable, Equatable {
    /// The first line that matched.
    case found(String)
    /// The stream ended without such a line.
    case ended
    /// The waiting task was cancelled first.
    case cancelled
}

/// The one-shot rendezvous of `LineBuffer.firstLine(from:where:)`: whichever of the line, the end and the
/// cancellation comes first resumes the waiter, and the watcher is taken out of the buffer once it is known.
private final class LineWait: Sendable {
    /// Where the wait stands.
    private let state = Mutex(Stage.idle)

    /// The stages of the rendezvous.
    private enum Stage {
        /// Nothing armed yet; a cancellation that comes now is kept for `arm`.
        case idle
        /// Waiting, with the continuation and, once registered, the watcher to take out.
        case waiting(CheckedContinuation<LineSearch, Never>, LineWatchRegistration)
        /// Over: cancelled before arming, or resumed.
        case done(LineSearch)
    }

    /// Stores `continuation`; answers `false` (resuming it at once) when the wait was cancelled before.
    func arm(_ continuation: CheckedContinuation<LineSearch, Never>) -> Bool {
        let earlier = state.withLock { stage -> LineSearch? in
            switch stage {
            case .idle:
                stage = .waiting(continuation, .pending)
                return nil
            case .waiting:
                /* `firstLine` arms each wait once; a second continuation is refused rather than leaked. */
                return .cancelled
            case .done(let outcome):
                return outcome
            }
        }
        guard let earlier else {
            return true
        }
        continuation.resume(returning: earlier)
        return false
    }

    /// Records the watcher's token; when the wait already ended, takes the watcher out at once.
    func attach(token: LineWatchToken, to buffer: LineBuffer) {
        let finished = state.withLock { stage -> Bool in
            guard case .waiting(let continuation, _) = stage else {
                return true
            }
            stage = .waiting(continuation, .registered(token, buffer))
            return false
        }
        if finished {
            buffer.unwatch(token)
        }
    }

    /// Resumes the waiter with `outcome` unless it was resumed already; a cancelled waiter's watcher is taken out
    /// of the buffer (a found line or the end already took it out from inside the buffer).
    func finish(_ outcome: LineSearch) {
        let waiting = state.withLock { stage -> Waiting? in
            switch stage {
            case .idle:
                stage = .done(outcome)
                return nil
            case .waiting(let continuation, let registration):
                stage = .done(outcome)
                return Waiting(continuation: continuation, registration: registration)
            case .done:
                return nil
            }
        }
        guard let waiting else {
            return
        }
        waiting.continuation.resume(returning: outcome)
        if outcome == .cancelled, case .registered(let token, let buffer) = waiting.registration {
            buffer.unwatch(token)
        }
    }

    /// A waiter taken out of `state` to be resumed outside the lock.
    private struct Waiting {
        /// The suspended caller.
        let continuation: CheckedContinuation<LineSearch, Never>
        /// Its watcher in the buffer.
        let registration: LineWatchRegistration
    }
}

/// Whether the watcher of a `LineWait` is registered yet.
private enum LineWatchRegistration {
    /// `watch` has not returned yet.
    case pending
    /// Registered under this token in this buffer.
    case registered(LineWatchToken, LineBuffer)
}
