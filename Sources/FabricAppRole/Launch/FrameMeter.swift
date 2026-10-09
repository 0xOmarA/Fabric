package import AppKit
package import FabricUI

/// The frame source of a bench bundle running an `app.*` scenario (ES 1.10): the display link as usual, with every
/// refresh timed on `CLOCK_UPTIME_RAW` while the scenario records, so frame times (the intervals between refreshes)
/// and the main thread's work per frame (each refresh's own duration: the scheduler's passes over every model and view)
/// come from the display link itself, not from the code under test.
///
/// ```swift
/// let meter = FrameMeter(base: DisplayLinkFrames())
/// meter.record = true
/// let intervals = meter.samples.intervals
/// ```
package final class FrameMeter: FrameSourceMaking {
    /// The source measured.
    private let base: any FrameSourceMaking
    /// Whether refreshes are recorded now.
    package var recording = false
    /// The refreshes recorded, in order.
    package private(set) var samples: [FrameSample] = []

    /// A meter over `base`'s sources.
    package init(base: any FrameSourceMaking) {
        self.base = base
    }

    /// A source over `view` whose refreshes are measured.
    package func makeSource(for view: NSView) -> any FrameSource {
        MeteredFrameSource(base: base.makeSource(for: view), meter: self)
    }

    /// Forgets every sample.
    package func reset() {
        samples.removeAll()
    }

    /// Records one refresh.
    fileprivate func record(_ sample: FrameSample) {
        guard recording else {
            return
        }
        samples.append(sample)
    }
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
