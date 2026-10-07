import FabricPresentation
import FabricUI
import Testing

/// The frame scheduler (ES 1.8.3, PERF-05): one run per client per frame, clients asked for during a frame run in
/// the same frame, and no running source while nothing waits.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FrameSchedulerTests {
    /// A client recording the frames it ran in, optionally asking for another client during its frame.
    final class RecordingClient: FrameClient {
        /// The frames it ran in.
        private(set) var ticks: [FrameTick] = []
        /// What it asks for during its frame.
        var during: () -> Void = {}

        /// A client.
        init() {}

        /// Records the frame.
        func frame(_ tick: FrameTick) {
            ticks.append(tick)
            during()
        }
    }

    /// A client asked for three times before a refresh runs once, and the source pauses after that frame because
    /// nothing waits any more.
    @Test func repeatedRequestsRunTheClientOnceThenTheSourcePauses() {
        // Arrange
        let source = HandFrameSource()
        let scheduler = FrameScheduler(source: source)
        let client = RecordingClient()

        // Act
        scheduler.requestFrame(for: client)
        scheduler.requestFrame(for: client)
        scheduler.requestFrame(for: client)
        let runningBefore = scheduler.state
        source.refresh()

        // Assert
        #expect(runningBefore == .running)
        #expect(client.ticks == [FrameTick(number: 1)])
        #expect(scheduler.state == .paused)
        #expect(source.running == false)
        #expect(scheduler.statistics.frames == 1)
        #expect(scheduler.statistics.clientRuns == 1)
        #expect(scheduler.statistics.resumes == 1)
        #expect(scheduler.statistics.pauses == 1)
    }

    /// A client asked for by another client during a frame runs in the same frame, with the same frame number.
    @Test func clientAskedForDuringAFrameRunsInTheSameFrame() {
        // Arrange
        let source = HandFrameSource()
        let scheduler = FrameScheduler(source: source)
        let model = RecordingClient()
        let view = RecordingClient()
        model.during = { scheduler.requestFrame(for: view) }

        // Act
        scheduler.requestFrame(for: model)
        source.refresh()

        // Assert
        #expect(model.ticks == [FrameTick(number: 1)])
        #expect(view.ticks == [FrameTick(number: 1)])
        #expect(scheduler.state == .paused)
    }

    /// A client that keeps asking for itself runs at most `passesPerFrame` times in one refresh; the source keeps
    /// running for the next refresh.
    @Test func clientThatKeepsAskingIsBoundedPerFrame() {
        // Arrange
        let source = HandFrameSource()
        let scheduler = FrameScheduler(source: source)
        let client = RecordingClient()
        client.during = { scheduler.requestFrame(for: client) }

        // Act
        scheduler.requestFrame(for: client)
        source.refresh()

        // Assert
        #expect(client.ticks.count == FrameScheduler.passesPerFrame)
        #expect(Set(client.ticks) == [FrameTick(number: 1)])
        #expect(scheduler.state == .running)
    }

    /// A refresh with nothing waiting runs no frame and pauses the source.
    @Test func refreshWithNothingWaitingRunsNoFrame() {
        // Arrange
        let source = HandFrameSource()
        let scheduler = FrameScheduler(source: source)
        let client = RecordingClient()
        scheduler.requestFrame(for: client)
        source.refresh()

        // Act
        source.refresh()

        // Assert
        #expect(scheduler.statistics.frames == 1)
        #expect(client.ticks.count == 1)
        #expect(scheduler.state == .paused)
    }
}
