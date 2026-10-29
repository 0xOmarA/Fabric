import FabricAccount
import FabricCore
import FabricStore
import FabricTestTime
import Testing

/// The refresher's transactions begin at the injected continuous clock's reading (backbone 3.7, CR-W6-4), never at
/// the system clock behind it, so a host's or a test's clock drives every commit instant of the process.
struct RefresherClockTests {
    /// A refresher commit made after the process clock moved an hour begins, and is received, an hour after the
    /// clock's start.
    @Test func refresherCommitBeginsAtTheInjectedClocksInstant() async {
        // Arrange
        let clocks = ManualTimeSource()
        let time = clocks.timeSource
        let start = time.continuousNow
        await clocks.advance(by: .seconds(3_600))

        // Act
        let context = TokenRefresher.commitContext(time)

        // Assert
        #expect(start.duration(to: context.now) == .seconds(3_600))
        #expect(context.receivedAt == context.now)
    }
}
