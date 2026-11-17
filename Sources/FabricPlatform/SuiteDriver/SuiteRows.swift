package import AppKit
internal import Foundation

/// A view that stands for one row of a list, which the in-app driver reads as it is drawn (`rows`, `rows-record`):
/// the timeline's message element, which answers for its row view.
@MainActor
package protocol SuiteDrawnRow: NSView {
    /// What the row draws now; nil when the view stands for no row (a reused view not placed yet).
    var suiteRowState: SuiteRowState? { get }
}

/// One row as the driver reads it.
package struct SuiteRowState: Sendable, Equatable {
    /// The row view's identity in this process: the same while the table keeps that view for the row, another once the
    /// row is made again.
    package let view: String
    /// How many times that view was configured.
    package let configurations: Int
    /// The row's label, as assistive tools read it.
    package let label: String
    /// The kind of cell it is (its reuse identifier).
    package let kind: String
    /// Whether it draws text lines.
    package let textDrawn: Bool

    /// A row's state from its parts.
    package init(view: String, configurations: Int, label: String, kind: String, textDrawn: Bool) {
        self.view = view
        self.configurations = configurations
        self.label = label
        self.kind = kind
        self.textDrawn = textDrawn
    }
}

/// The driver's reads of drawn rows: `rows <pid>` answers every row the windows show now, one JSON line each;
/// `rows-record <pid> start` reads them at every tick of a 60 Hz timer on the main run loop (in every mode, the rate of
/// a test copy's timer frames, `FABRIC_SUITE_FRAMES=timer`), and `rows-record <pid> stop` answers the reads, one JSON
/// line per tick with the tick's number, its time since the start in seconds and its rows, and stops. A recording ends
/// by itself after `limit` ticks. Each row: the view's identity and configure count, its label, its cell kind, whether
/// it draws text, its frame in its window (x, y, width, height) and whether its list shows it.
///
/// A real-app row reads from it that a send leaves every other row's view, configuration and frame alone in every
/// frame, and that the sent message is one row with its text drawn throughout (owner 2026-11-17).
@MainActor
package enum SuiteRows {
    /// The ticks a recording keeps at most: a minute of frames, after which its timer stops by itself, so a recording a
    /// row never stopped (it failed before its `stop`) costs the copy nothing after that minute. A test may lower it.
    static var limit = 3_600
    /// The recording asked for last, running or stopped by its limit; nil once `stop` answered it.
    private static var recording: Recording?

    /// Whether a recording's timer is running now.
    static var isRecording: Bool {
        recording?.isRunning ?? false
    }

    /// One tick of the running recording now, as its timer gives them (tests step the recording with it, never with the
    /// clock).
    static func tick() {
        recording?.tickNow()
    }

    /// The rows `windows` show now, as JSON objects.
    static func rows(in windows: [NSWindow]) -> [[String: Any]] {
        var found: [[String: Any]] = []
        for window in windows {
            guard let content = window.contentView else {
                continue
            }
            var pending: [NSView] = [content]
            while let view = pending.popLast() {
                if view.isHidden {
                    continue
                }
                if let row = view as? any SuiteDrawnRow, let state = row.suiteRowState {
                    found.append(entry(of: row, state: state, in: window))
                    continue
                }
                pending.append(contentsOf: view.subviews)
            }
        }
        return found
    }

    /// One row's JSON object.
    private static func entry(of row: NSView, state: SuiteRowState, in window: NSWindow) -> [String: Any] {
        let frame = row.convert(row.bounds, to: nil)
        // A plain statement: an `if let` inside an `if` expression here crashed the compiler's emit-module (Swift 6.4).
        let clipFrame = row.enclosingScrollView.map { $0.contentView.convert($0.contentView.bounds, to: nil) }
        let shown = clipFrame?.intersects(frame) ?? true
        return [
            "view": state.view, "configurations": state.configurations, "label": state.label, "kind": state.kind, "text": state.textDrawn,
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 }, "shown": shown,
            "window": window.windowNumber,
        ]
    }

    /// `rows-record start` and `stop`.
    static func record(_ argument: String?, windows: @escaping @MainActor @Sendable () -> [NSWindow]) -> SuiteDriverCommands.Answer {
        switch argument {
        case "start":
            recording?.stop()
            recording = Recording(windows: windows)
            return .done("recording\n")
        case "stop":
            guard let running = recording else {
                return .failed(3, "no recording runs")
            }
            recording = nil
            running.stop()
            return .done(running.lines())
        default:
            return .failed(64, "usage: axdrive rows-record <pid> start|stop")
        }
    }

    /// The JSON line of `object`.
    static func line(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// One recording: a timer reading the rows at every tick.
    @MainActor
    private final class Recording {
        /// The reads, in tick order.
        private var ticks: [[String: Any]] = []
        /// The timer.
        private var timer: Timer?
        /// When it started.
        private let started = Date()
        /// The windows it reads.
        private let windows: @MainActor @Sendable () -> [NSWindow]

        /// Starts reading `windows`' rows at every tick.
        init(windows: @escaping @MainActor @Sendable () -> [NSWindow]) {
            self.windows = windows
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick(windows())
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick(windows())
        }

        /// One tick now.
        func tickNow() {
            guard isRunning else {
                return
            }
            tick(windows())
        }

        /// Reads the rows once.
        private func tick(_ windows: [NSWindow]) {
            guard ticks.count < SuiteRows.limit else {
                stop()
                return
            }
            ticks.append(["tick": ticks.count, "at": (Date().timeIntervalSince(started) * 1_000).rounded() / 1_000, "rows": SuiteRows.rows(in: windows)])
            if ticks.count >= SuiteRows.limit {
                stop()
            }
        }

        /// Whether its timer still runs.
        var isRunning: Bool {
            timer != nil
        }

        /// Stops the timer.
        func stop() {
            timer?.invalidate()
            timer = nil
        }

        /// The reads as JSON lines.
        func lines() -> String {
            ticks.map(SuiteRows.line).joined(separator: "\n") + "\n"
        }
    }
}
