import AppKit
import FabricAppRole
import FabricPresentation
import FabricUI
import Testing

/// `app.scroll10k`'s scroll (ES 1.10, ES-B4) moves with the dates the frame meter gives each refresh, never with the
/// time the machine took to run them: hand-driven frames dated a fixed period apart scroll for a fixed number of
/// refreshes and a fixed distance, however busy the machine is.
@MainActor
struct ScrollRunTests {
    /// A 50 ms run over refreshes dated 10 ms apart lasts six refreshes (the first dates its start, each later one
    /// moves the clip view by 10 ms of travel) and moves the clip view 50 points towards older rows at 1,000 pt/s.
    @Test func aRunOverRefreshesDatedAPeriodApartLastsAFixedNumberOfRefreshes() async throws {
        // Arrange
        let frames = HandFrames()
        let meter = FrameMeter(base: frames, pace: .fixed(try RefreshPeriod(milliseconds: 10)))
        let scrollView = ScrollRunTests.scrollView(at: 5_000)
        let scheduler = FrameScheduler(source: meter.makeSource(for: scrollView))
        let run = ScrollRun(scheduler: scheduler, meter: meter, scrollView: scrollView, speed: 1_000, duration: .milliseconds(50))
        let source = try #require(frames.sources.last)

        // Act
        let scrolling = Task { await run.run() }
        await frames.refreshAsRequested { source.refreshes > 0 && !source.running }
        await scrolling.value

        // Assert
        #expect(source.refreshes == 6)
        #expect(scrollView.contentView.bounds.origin.y == 4_950)
    }

    /// A meter of a fixed pace dates each refresh one period after the previous one, whatever time passed between them.
    @Test func aFixedPaceDatesEachRefreshOnePeriodAfterThePrevious() async throws {
        // Arrange
        let frames = HandFrames()
        let meter = FrameMeter(base: frames, pace: .fixed(try RefreshPeriod(milliseconds: 16)))
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let scheduler = FrameScheduler(source: meter.makeSource(for: view))
        let dates = RefreshDates(meter: meter, scheduler: scheduler, count: 3)
        let source = try #require(frames.sources.last)

        // Act
        dates.start()
        await frames.refreshAsRequested { source.refreshes > 0 && !source.running }

        // Assert
        #expect(zip(dates.seen.dropFirst(), dates.seen).map { $0.nanoseconds &- $1.nanoseconds } == [16_000_000, 16_000_000])
    }

    /// A refresh period of no time is refused: its dates would never advance and a run would never end.
    @Test nonisolated func aPeriodOfNoTimeIsRefused() {
        // Arrange
        let milliseconds: UInt16 = 0

        // Act
        let made = Result { () throws(RefreshPeriodError) in try RefreshPeriod(milliseconds: milliseconds) }

        // Assert
        #expect(throws: RefreshPeriodError.zero) { try made.get() }
    }

    /// A scroll view over a document 10,000 points tall, its clip view at `offset`.
    static func scrollView(at offset: CGFloat) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 10_000))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        return scrollView
    }
}

/// A frame client reading the meter's date at each of `count` refreshes.
@MainActor
private final class RefreshDates: FrameClient {
    /// The meter read.
    private let meter: FrameMeter
    /// Where frames come from.
    private let scheduler: FrameScheduler
    /// How many refreshes to read.
    private let count: Int
    /// The dates read, in order.
    private(set) var seen: [UptimeInstant] = []

    /// A reader of `count` refreshes of `scheduler`, dated by `meter`.
    init(meter: FrameMeter, scheduler: FrameScheduler, count: Int) {
        self.meter = meter
        self.scheduler = scheduler
        self.count = count
    }

    /// Asks for the first refresh.
    func start() {
        scheduler.requestFrame(for: self)
    }

    /// Reads the date once per refresh (later passes of the same refresh carry the same date) and asks for more until
    /// `count` refreshes were read.
    func frame(_ tick: FrameTick) {
        if seen.last != meter.refreshDate {
            seen.append(meter.refreshDate)
        }
        guard seen.count < count else {
            return
        }
        scheduler.requestFrame(for: self)
    }
}
