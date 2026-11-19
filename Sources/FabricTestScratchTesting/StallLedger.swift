internal import Foundation

/// What the stall watch knows of its process's tests from the process's event stream (`StallWatch`): the tests started
/// and not ended, in start order, and when a test last ended.
///
/// A stall is tests running while none ended for `bound`, counted from the last end, or from the first start while
/// none ended yet: the rule of the runner's watchdog (scripts/test.sh, "Hang guard"), which counts the end of a test
/// and of each case of a parameterized test. A stall is reported once; the next is reported only after a test ended.
///
/// ```swift
/// var ledger = StallLedger(bound: .seconds(240))
/// ledger.record(line, at: .seconds(3))
/// if let stall = ledger.stall(at: .seconds(250)) { StallWatch.report(stall, thread: 0, to: STDERR_FILENO) }
/// ```
package struct StallLedger {
    /// How long no test may end while tests run.
    package let bound: Duration
    /// The tests started and not ended, in start order.
    private var running: [String] = []
    /// The number of runs that started and have yet to record an end.
    private var openRuns = 0
    /// When a test or a case last ended, or the first test started while none ended yet.
    private var progress: Duration?
    /// Whether the stall since `progress` was reported.
    private var reported = false

    /// A ledger of no events.
    package init(bound: Duration) {
        self.bound = bound
    }

    /// Takes one line of the event stream, read at `instant`: a run's or test's start or end, or a case's end.
    package mutating func record(_ line: String, at instant: Duration) {
        guard let event = StreamEvent(line: line) else {
            return
        }
        switch event.kind {
        case "runStarted":
            openRuns += 1
        case "runEnded":
            openRuns -= 1
        case "testStarted":
            running.append(event.test)
            if progress == nil {
                progress = instant
            }
        case "testEnded":
            running.removeAll { $0 == event.test }
            ended(at: instant)
        case "testCaseEnded":
            ended(at: instant)
        default:
            break
        }
    }

    /// The process-exit diagnostic when a run began and Swift Testing never recorded its end.
    package var unfinishedRunMessage: String? {
        guard openRuns > 0 else { return nil }
        let active = running.isEmpty ? "none" : running.joined(separator: ", ")
        return "test process exited before Swift Testing recorded runEnded. Tests and suites still running: \(active)\n"
    }

    /// The stall at `now`, once: tests running and none ended for `bound`.
    package mutating func stall(at now: Duration) -> Stall? {
        guard !reported, !running.isEmpty, let progress, now - progress >= bound else {
            return nil
        }
        reported = true
        return Stall(quiet: now - progress, running: running)
    }

    /// A test or a case ended at `instant`.
    private mutating func ended(at instant: Duration) {
        progress = instant
        reported = false
    }
}

/// Tests running while none ended for a while.
package struct Stall: Equatable, Sendable {
    /// How long no test ended.
    package let quiet: Duration
    /// The tests started and not ended, in start order, by their event-stream IDs.
    package let running: [String]

    /// Tests `running` while none ended for `quiet`.
    package init(quiet: Duration, running: [String]) {
        self.quiet = quiet
        self.running = running
    }
}

/// One event of the stream: its kind and the test it names.
private struct StreamEvent {
    /// The payload's kind (`testStarted`, `testEnded`, `testCaseEnded`, ...).
    let kind: String
    /// The payload's `testID`, empty when it names none.
    let test: String

    /// The event of one line of the stream, nil for a line that is not an event.
    init?(line: String) {
        guard
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            object["kind"] as? String == "event", let payload = object["payload"] as? [String: Any],
            let kind = payload["kind"] as? String
        else {
            return nil
        }
        self.kind = kind
        test = payload["testID"] as? String ?? ""
    }
}
