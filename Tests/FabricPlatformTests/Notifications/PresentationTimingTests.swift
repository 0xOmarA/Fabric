import FabricNotify
import FabricPlatform
import Testing
import UserNotifications

/// A request shown at once has no trigger; one shown after a delay (PN 1.4's update notice) has a one-time interval
/// trigger of that delay, which a removal of its identifier before then cancels.
struct PresentationTimingTests {
    /// `now` is no trigger; `after(20 s)` is a 20 s interval that does not repeat.
    @Test func aDelayedRequestHasAOneTimeIntervalTrigger() {
        // Arrange
        let delay = Duration.seconds(20)

        // Act
        let now = UserNotificationPresenter.trigger(of: .now)
        let later = UserNotificationPresenter.trigger(of: .after(delay))

        // Assert
        #expect(now == nil)
        #expect(later?.timeInterval == 20)
        #expect(later?.repeats == false)
    }
}
