package import AppKit
internal import FabricCore
internal import QuartzCore

/// The window's display link as every bundle has it, and beside it a second display link that times every refresh of
/// the window's display (`FrameWatch`): only a suite bundle that asks for it (`FABRIC_SUITE_FRAMES=watched`,
/// `SuiteFramesChoice.watchedDisplay`), so row I2 can read frame time from the unified log without a tool that attaches
/// to the process (`SuiteFramesChoice`, FabricAppRole). The window's own source still pauses when it has nothing to draw; the watch never pauses.
package final class WatchedDisplayLinkFrames: FrameSourceMaking {
    /// One watch per window, kept for the window's life.
    private var watches: [FrameWatch] = []

    /// The factory.
    package init() {}

    /// `DisplayLinkFrameSource` over `window`, and a watch on its display.
    package func makeSource(for window: NSWindow) -> any FrameSource {
        watches.append(FrameWatch(window: window))
        return DisplayLinkFrameSource(window: window)
    }
}

/// What a watch counted over one stretch of refreshes: how many intervals between consecutive refreshes it saw, how
/// many were late (over one and a half of the display's period: a refresh the main thread missed), how many were over
/// the 16.7 ms budget of ES-B4, and the longest.
nonisolated package struct FrameTally: Sendable, Equatable {
    /// ES-B4's longest allowed frame, in seconds.
    package static let budget = 1.0 / 60.0

    /// Intervals counted.
    package private(set) var intervals = 0
    /// Intervals over one and a half periods.
    package private(set) var late = 0
    /// Intervals over `budget`.
    package private(set) var overBudget = 0
    /// The longest interval, in seconds.
    package private(set) var longest = 0.0

    /// An empty tally.
    package init() {}

    /// Counts one interval of `interval` seconds on a display refreshing every `period` seconds.
    package mutating func record(interval: Double, period: Double) {
        intervals += 1
        if interval > period * 1.5 {
            late += 1
        }
        if interval > Self.budget + 0.0005 {
            overBudget += 1
        }
        longest = max(longest, interval)
    }

    /// The log line of the tally over `seconds` of a display refreshing every `period` seconds, every figure a whole
    /// number of microseconds or a count, so nothing in it is text the app was given.
    package func line(seconds: Double, period: Double) -> FrameWatchLine {
        FrameWatchLine(
            intervals: intervals, late: late, overBudget: overBudget, longestMicroseconds: Int((longest * 1_000_000).rounded()),
            periodMicroseconds: Int((period * 1_000_000).rounded()), spanMilliseconds: Int((seconds * 1_000).rounded()))
    }
}

/// One log line of a watch.
nonisolated package struct FrameWatchLine: Sendable, Equatable {
    /// Intervals counted.
    package let intervals: Int
    /// Intervals over one and a half periods.
    package let late: Int
    /// Intervals over 16.7 ms.
    package let overBudget: Int
    /// The longest interval, in microseconds.
    package let longestMicroseconds: Int
    /// The display's period, in microseconds.
    package let periodMicroseconds: Int
    /// The display time the line covers, in milliseconds.
    package let spanMilliseconds: Int

    /// A line of these figures.
    package init(intervals: Int, late: Int, overBudget: Int, longestMicroseconds: Int, periodMicroseconds: Int, spanMilliseconds: Int) {
        self.intervals = intervals
        self.late = late
        self.overBudget = overBudget
        self.longestMicroseconds = longestMicroseconds
        self.periodMicroseconds = periodMicroseconds
        self.spanMilliseconds = spanMilliseconds
    }
}

/// Times every refresh of one window's display with a display link of its own that never pauses, and logs a tally
/// every two seconds of display time: "frame watch: N intervals in S ms, period P µs, L late, B over 16.7 ms, longest
/// X µs". A refresh's `timestamp` is the display time of the frame it prepares, so a main thread busy for three
/// refreshes shows as one interval of four periods. The watch ends at the first refresh after its window has gone.
@MainActor
final class FrameWatch: NSObject {
    /// Seconds of display time each log line covers.
    static let span = 2.0

    /// The watch's link.
    private var link: CADisplayLink?
    /// The previous refresh's display time.
    private var previous: CFTimeInterval?
    /// Where the current line's span began.
    private var spanStart: CFTimeInterval?
    /// The current line's tally.
    private var tally = FrameTally()
    /// The window watched; the watch ends once it is gone.
    private weak var window: NSWindow?

    /// A running watch on `window`'s display.
    init(window: NSWindow) {
        self.window = window
        super.init()
        let link = window.displayLink(target: self, selector: #selector(refresh(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        Log.ui.notice("frame watch: timing every refresh of the window's display (suite setting)")
    }

    /// One refresh.
    @objc private func refresh(_ link: CADisplayLink) {
        guard window != nil else {
            end()
            return
        }
        let now = link.timestamp
        let period = max(link.targetTimestamp - link.timestamp, 0.001)
        if let previous {
            tally.record(interval: now - previous, period: period)
        }
        previous = now
        let start = spanStart ?? now
        spanStart = start
        guard now - start >= Self.span else {
            return
        }
        let line = tally.line(seconds: now - start, period: period)
        Log.ui.notice(
            """
            frame watch: \(line.intervals, privacy: .public) intervals in \(line.spanMilliseconds, privacy: .public) ms, \
            period \(line.periodMicroseconds, privacy: .public) µs, \(line.late, privacy: .public) late, \
            \(line.overBudget, privacy: .public) over 16.7 ms, longest \(line.longestMicroseconds, privacy: .public) µs
            """)
        tally = FrameTally()
        spanStart = now
    }

    /// Stops the link.
    private func end() {
        link?.invalidate()
        link = nil
    }
}
