package import AppKit
package import FabricUI

/// The frame source of a bench bundle running an `app.*` scenario (ES 1.10): the display link as usual, with every
/// refresh timed on `CLOCK_UPTIME_RAW` while the scenario records, so frame times (the intervals between refreshes)
/// and the main thread's work per frame (each refresh's own duration: the scheduler's passes over every model and view)
/// come from the display link itself, not from the code under test.
///
/// The meter also dates every refresh, whether or not it records (`refreshDate`): a run that moves with display time
/// (`ScrollRun`) reads how far to move from the dates of consecutive refreshes. A bench bundle dates each refresh when
/// it starts; frames a test drives by hand are dated a fixed period apart, so such a run takes the same number of
/// refreshes however busy the machine is.
///
/// ```swift
/// let meter = FrameMeter(base: DisplayLinkFrames(), pace: .displayLink)
/// meter.recording = true
/// let intervals = meter.samples.intervals
/// ```
package final class FrameMeter: FrameSourceMaking {
    /// The source measured.
    private let base: any FrameSourceMaking
    /// How refreshes are dated.
    private let pace: RefreshPace
    /// Whether refreshes are recorded now.
    package var recording = false
    /// The refreshes recorded, in order.
    package private(set) var samples: [FrameSample] = []
    /// The date of the latest refresh (the meter's creation before the first): what a run moving with display time
    /// reads inside a refresh.
    package private(set) var refreshDate = UptimeInstant.now()

    /// A meter over `base`'s sources dating refreshes as `pace` says.
    package init(base: any FrameSourceMaking, pace: RefreshPace) {
        self.base = base
        self.pace = pace
    }

    /// A source over `window` whose refreshes are measured.
    package func makeSource(for window: NSWindow) -> any FrameSource {
        MeteredFrameSource(base: base.makeSource(for: window), meter: self)
    }

    /// Forgets every sample.
    package func reset() {
        samples.removeAll()
    }

    /// Dates a refresh that starts at `start`, before its handler runs.
    fileprivate func date(refreshStartingAt start: UptimeInstant) {
        switch pace {
        case .displayLink:
            refreshDate = start
        case .fixed(let period):
            refreshDate = UptimeInstant(nanoseconds: refreshDate.nanoseconds &+ period.nanoseconds)
        }
    }

    /// Records one refresh.
    fileprivate func record(_ sample: FrameSample) {
        guard recording else {
            return
        }
        samples.append(sample)
    }
}

/// How a meter dates refreshes.
nonisolated package enum RefreshPace: Sendable, Equatable {
    /// Each refresh is dated when it starts, on `CLOCK_UPTIME_RAW`: the display link's own pace (a bench bundle).
    case displayLink
    /// Each refresh is dated one period after the previous one: frames a test drives by hand stand in for a display
    /// refreshing at this period, so a run moving with display time takes a fixed number of refreshes.
    case fixed(RefreshPeriod)
}

/// The time between two refreshes of a display a test stands in for: whole milliseconds, at least one, so dates always
/// advance.
nonisolated package struct RefreshPeriod: Sendable, Equatable {
    /// The period in nanoseconds.
    package let nanoseconds: UInt64

    /// Validates a period of `milliseconds`.
    package init(milliseconds: UInt16) throws(RefreshPeriodError) {
        guard milliseconds >= 1 else {
            throw .zero
        }
        nanoseconds = UInt64(milliseconds) &* 1_000_000
    }
}

/// Why a refresh period was refused.
nonisolated package enum RefreshPeriodError: Error, Equatable {
    /// A period of no time: every refresh would carry the same date and a run moving with display time would never end.
    case zero
}

/// One refresh: when it started and how long the main thread worked in it.
nonisolated package struct FrameSample: Sendable, Equatable {
    /// The refresh's start.
    package let start: UptimeInstant
    /// Its duration in nanoseconds.
    package let nanoseconds: UInt64
}

/// What a series of refreshes measured.
nonisolated extension Array where Element == FrameSample {
    /// The intervals between consecutive refresh starts, in nanoseconds.
    package var intervals: [UInt64] {
        zip(dropFirst(), self).map { later, earlier in later.start.nanoseconds &- earlier.start.nanoseconds }
    }

    /// The main thread's work of the refreshes started in `[from, to)`, in nanoseconds.
    package func work(from: UptimeInstant, to: UptimeInstant) -> UInt64 {
        filter { $0.start >= from && $0.start < to }.reduce(UInt64(0)) { total, sample in
            let (sum, overflow) = total.addingReportingOverflow(sample.nanoseconds)
            return overflow ? .max : sum
        }
    }
}

/// A frame source whose refreshes the meter times.
private final class MeteredFrameSource: FrameSource {
    /// The source measured.
    private let base: any FrameSource
    /// Where samples go.
    private weak var meter: FrameMeter?

    /// A source over `base` reporting to `meter`.
    init(base: any FrameSource, meter: FrameMeter) {
        self.base = base
        self.meter = meter
    }

    /// Wraps the handler in a timing.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        base.connect { [weak self] in
            let start = UptimeInstant.now()
            self?.meter?.date(refreshStartingAt: start)
            handler()
            let end = UptimeInstant.now()
            self?.meter?.record(FrameSample(start: start, nanoseconds: end.nanoseconds &- start.nanoseconds))
        }
    }

    /// Resumes the measured source.
    func resume() {
        base.resume()
    }

    /// Pauses the measured source.
    func pause() {
        base.pause()
    }
}
