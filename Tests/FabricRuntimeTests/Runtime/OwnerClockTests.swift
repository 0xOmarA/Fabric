import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestTime
import Testing

/// The owner's own transactions, the acquisition's first transaction and the pending schema migrations, begin on the
/// process's injected continuous clock (backbone 3.7, CR-W6-4): a later transaction's `now` minus this one's must be
/// the process time between them, so a commit made after the clock jumped (a machine sleep in a test host) begins at
/// the jumped instant, never at the system clock behind it.
struct OwnerClockTests {
    /// The plain context the owner commits its acquisition and migrations with, taken after the process clock moved an
    /// hour, begins and is received at the moved instant and carries no attention facts.
    @Test func ownerPlainContextBeginsAtTheInjectedClocksInstant() async {
        // Arrange
        let clock = ManualTimeSource()
        let time = clock.timeSource
        let start = time.continuousNow
        await clock.advance(by: .seconds(3_600))

        // Act
        let context = OwnerParts.plainContext(time)

        // Assert
        #expect(start.duration(to: context.now) == .seconds(3_600))
        #expect(context.receivedAt == context.now)
        #expect(context.attention == .none)
    }
}
