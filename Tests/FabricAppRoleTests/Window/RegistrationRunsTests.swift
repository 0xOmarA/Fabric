@testable import FabricAppRole
import FabricCore
import FabricTestTime
import Synchronization
import Testing

/// The background part's registration passes wait for the launch's rewrite of older approvals (agent access 4.2;
/// `RegistrationRuns`): while closed, a request starts no pass, so this build's background part is never registered
/// while an approval is still in the form an older build reads as asking nothing; opening runs one pass for the requests
/// made meanwhile; and a quit before the rewrite ended leaves nothing to run.
@Suite
struct RegistrationRunsTests {
    /// Two requests while closed start nothing; opening starts one pass, which runs.
    @Test func requestsWhileClosedRunOnePassOnceOpened() async throws {
        // Arrange
        let passes = PassLog()
        let runs = RegistrationRuns(activity: ManualTimeSource().timeSource.activity, open: false) { passes.ran() }

        // Act
        runs.request()
        runs.request()
        let whileClosed = runs.running
        let ranWhileClosed = passes.count
        runs.open()
        await passes.waitForFirst()

        // Assert
        #expect(whileClosed == 0)
        #expect(ranWhileClosed == 0)
        #expect(passes.count == 1)
    }

    /// Opening with nothing asked starts nothing, and a later request runs at once.
    @Test func openingWithNothingAskedStartsNothing() async throws {
        // Arrange
        let passes = PassLog()
        let runs = RegistrationRuns(activity: ManualTimeSource().timeSource.activity, open: false) { passes.ran() }

        // Act
        runs.open()
        let afterOpen = runs.running
        runs.request()
        await passes.waitForFirst()

        // Assert
        #expect(afterOpen == 0)
        #expect(passes.count == 1)
    }

    /// A quit while closed (`stopAll`) forgets the request: opening afterwards starts nothing.
    @Test func quitBeforeTheRewriteEndedRunsNothing() async throws {
        // Arrange
        let passes = PassLog()
        let runs = RegistrationRuns(activity: ManualTimeSource().timeSource.activity, open: false) { passes.ran() }

        // Act
        runs.request()
        runs.stopAll()
        runs.open()

        // Assert
        #expect(runs.running == 0)
        #expect(passes.count == 0)
    }
}

/// The passes that ran, with a wait for the first.
final class PassLog: Sendable {
    /// How many ran.
    private let runs = Mutex(0)
    /// The first pass's signal.
    private let first: AsyncStream<Void>
    /// Its continuation.
    private let continuation: AsyncStream<Void>.Continuation

    /// A log with no pass.
    init() {
        (first, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// How many ran.
    var count: Int {
        runs.withLock { $0 }
    }

    /// One pass ran.
    func ran() {
        runs.withLock { $0 += 1 }
        continuation.yield(())
    }

    /// Returns once a pass ran.
    func waitForFirst() async {
        for await _ in first {
            return
        }
    }
}
