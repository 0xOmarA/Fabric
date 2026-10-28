package import FabricCore
internal import os

/// The timing of the stream's requests (DC 6.3 step 2): every incremental request after the first asks the server to
/// hold it open for `pollTimeout` (CR-W13-37).
///
/// Production always uses `standard`, 30 s. A test on a manual clock or behind a proxy with a virtual long poll may
/// shorten it; the validating initialiser refuses a timeout that would turn every long poll into an immediate request.
///
/// ```swift
/// let timing = SyncTiming.standard
/// let shortPolls = try SyncTiming(pollTimeout: .seconds(2))
/// ```
package struct SyncTiming: Sendable, Equatable {
    /// The long poll's server timeout (`timeout` of `/sync`).
    package let pollTimeout: Duration

    /// DC 6.3's 30 s long poll.
    package static let standard = SyncTiming(validated: .seconds(30))

    /// A timing whose long poll waits `pollTimeout`, which must be positive.
    package init(pollTimeout: Duration) throws(SyncTimingError) {
        guard pollTimeout > .zero else {
            throw .notPositive
        }
        self.init(validated: pollTimeout)
    }

    /// A timing whose timeout is known to be positive.
    private init(validated pollTimeout: Duration) {
        self.pollTimeout = pollTimeout
    }
}

/// Why a sync timing was refused.
package enum SyncTimingError: Error, Sendable, Equatable {
    /// The long poll's timeout was zero or negative.
    case notPositive
}

/// Where the engine's per-unit log lines go (backbone 7.1, CR-W13-37): the unified log in production, a recorder in a
/// test, which then asserts the exact lines instead of reading the process's log back.
///
/// ```swift
/// let parts = SyncEngineParts(..., log: .unified)
/// let recorded = SyncLogSink { line in lines.append(line) }
/// ```
package struct SyncLogSink: Sendable {
    /// Writes one line.
    private let writing: @Sendable (SyncLogLine) -> Void

    /// A sink over a writing function.
    package init(_ writing: @escaping @Sendable (SyncLogLine) -> Void) {
        self.writing = writing
    }

    /// The unified log's `sync` category, every value public (backbone 7.2: only counts, reason names and traces).
    package static let unified = SyncLogSink { line in
        Log.sync.error("\(line.text, privacy: .public)")
    }

    /// Writes `line`.
    func write(_ line: SyncLogLine) {
        writing(line)
    }
}

/// One line the engine logs.
package enum SyncLogLine: Sendable, Equatable {
    /// A committed unit's count of malformed timeline items, with the trace of the request that delivered it
    /// (`MalformedTimelineItems.line(trace:)` is its text).
    case malformedTimeline(MalformedTimelineItems, trace: TraceID)

    /// The line's text, every part of it public (backbone 7.2).
    package var text: String {
        switch self {
        case .malformedTimeline(let items, let trace): items.line(trace: trace)
        }
    }
}
