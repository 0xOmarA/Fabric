import FabricCore
import FabricSync
import Testing

/// `EphemeralWakes` keeps a subscriber only while its stream lives (DC 6.4 "Ephemeral"): a reader that dropped its
/// stream leaves the fan-out at once, so subscribers do not pile up over an account's lifetime. Counted exactly.
struct EphemeralWakesTests {
    /// Five readers subscribe and then release their streams: the set holds five while they live and none after, and a
    /// later wakeup brings none of them back.
    @Test func releasedSubscriptionsLeaveTheFanOutAndAWakeupAfterwardsFindsNone() {
        // Arrange
        let wakes = EphemeralWakes()
        var streams = (0..<5).map { _ in wakes.subscribe() }
        let opened = wakes.subscriberCount

        // Act
        streams.removeAll()
        let afterRelease = wakes.subscriberCount
        wakes.publish()

        // Assert
        #expect(opened == 5)
        #expect(afterRelease == 0)
        #expect(wakes.subscriberCount == 0)
    }
}
