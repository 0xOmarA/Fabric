import FabricCore
import FabricE2EE
import FabricTestTime
import Testing

/// The account's one clock (backbone 3.7, EI 1.10, EI E9): the encryption service's view (`ObservedHomeserverClock`)
/// and the token refresher's estimate (`ServerClockEstimate`) are one clock, so a token's schedule and a session's age
/// are read on the same time, the server's or the Mac's standing in for it.
struct SharedAccountClockTests {
    /// A request that got no answer starts no stand-in; an answer without a `Date` fed through the encryption view makes
    /// the Mac's clock stand in for the estimate too; a `Date` fed to the estimate replaces it for the view too.
    @Test func theEncryptionViewAndTheEstimateTellOneTime() {
        // Arrange
        let time = ManualTimeSource()
        let estimate = ServerClockEstimate(time: time.timeSource)
        let clock = ObservedHomeserverClock(sharing: estimate)
        let date = ServerInstant(milliseconds: 1_760_000_000_000)

        // Act
        estimate.observe(.unknown(.notYetLoaded))
        let afterAFailure = estimate.now
        clock.observeUndated()
        let standingIn = estimate.reading
        estimate.observe(.known(date))
        let replaced = clock.reading()

        // Assert
        #expect(afterAFailure == .unknown(.notYetLoaded))
        #expect(standingIn == .macStandIn(time.mac.now()))
        #expect(replaced == .server(date))
    }
}
