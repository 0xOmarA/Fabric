internal import Synchronization

/// The runs of each kind of keyed work one composition did while a test recorded them, and the steps they took
/// (backbone 6.4, CR-W13-145): the SQLite statements a launch runs before its first frame, by their SQL text. A live
/// count says how many statements are prepared, never which ones ran or how often, so a statement added to a path, or
/// one run once per room, leaves it unchanged; the tally names each statement and counts its runs, so a test asserts
/// the exact list a path runs and that it does not grow with the account.
///
/// It records nothing until `start()`: outside a recording a report is one uncontended lock and no key is built (the
/// key is a closure the tally calls only while it records), so it ships in release builds and a capability test counts
/// the production composition. A tally belongs to the census that made it (`ResourceCensus.tally(_:)`); two censuses
/// never share one, so parallel tests never see each other's work.
///
/// ```swift
/// let runs = census.tally(CensusName("sqlite.runs"))
/// runs.start()
/// try await launch()
/// #expect(runs.stop() == expected)
/// ```
package final class RunTally: Sendable {
    /// What the tally counts, as the census lists it.
    package let name: CensusName
    /// Whether it records, and what it recorded.
    private let state = Mutex(TallyState.idle)

    /// An idle tally; only a census makes one, so every tally is listed in exactly one census.
    init(name: CensusName) {
        self.name = name
    }

    /// Clears what an earlier recording kept and records every report from now on.
    package func start() {
        state.withLock { $0 = .recording([:]) }
    }

    /// What the recording holds now, by key; empty while the tally is idle.
    package var reading: [String: RunCount] {
        state.withLock { state in
            switch state {
            case .idle: [:]
            case .recording(let counts): counts
            }
        }
    }

    /// Ends the recording and returns what it held, by key; empty when the tally was idle.
    package func stop() -> [String: RunCount] {
        state.withLock { state in
            let held: [String: RunCount] =
                switch state {
                case .idle: [:]
                case .recording(let counts): counts
                }
            state = .idle
            return held
        }
    }

    /// One run of the work `key` names began; `key` is called only while the tally records.
    package func started(_ key: () -> String) {
        state.withLock { state in
            guard case .recording(var counts) = state else {
                return
            }
            state = .idle
            counts[key(), default: .none].runs &+= 1
            state = .recording(counts)
        }
    }

    /// A run of the work `key` names ended after `steps` steps; `key` is called only while the tally records.
    package func ended(steps: Int64, _ key: () -> String) {
        state.withLock { state in
            guard case .recording(var counts) = state else {
                return
            }
            state = .idle
            counts[key(), default: .none].steps &+= steps
            state = .recording(counts)
        }
    }
}

/// What a tally recorded for one key: the runs that began and the steps of the runs that ended.
package struct RunCount: Sendable, Hashable, CustomStringConvertible {
    /// Runs begun while the tally recorded.
    package var runs: Int64
    /// Steps of the runs that ended while it recorded (for SQLite, the virtual-machine steps).
    package var steps: Int64

    /// A count of `runs` runs that took `steps` steps.
    package init(runs: Int64, steps: Int64) {
        self.runs = runs
        self.steps = steps
    }

    /// No run and no step: where a key's count starts.
    package static let none = RunCount(runs: 0, steps: 0)

    /// The runs and steps, for a failing comparison.
    package var description: String { "runs \(runs), steps \(steps)" }
}

/// Whether a tally records.
private enum TallyState {
    /// Outside a recording: reports are dropped and their keys never built.
    case idle
    /// Recording since `start()`, the counts by key so far.
    case recording([String: RunCount])
}
