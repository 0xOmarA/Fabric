import FabricE2EE
import Testing

/// How long a claim waits before asking again for devices still owed a key that got none (`ClaimKeysKind`, the audit's
/// B-3): 2 s after the first such round, doubling, and never more than 600 s.
struct OwedClaimPaceTests {
    /// The pauses after rounds 1 to 12 double from 2 s and stop at 600 s.
    @Test func thePauseDoublesFromTwoSecondsAndStopsAtTenMinutes() {
        // Arrange
        let rounds = 1...12

        // Act
        let pauses = rounds.map { ClaimKeysKind.pause(afterRound: $0).components.seconds }

        // Assert
        #expect(pauses == [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600])
        #expect(ClaimKeysKind.pause(afterRound: 10_000) == .seconds(600))
    }
}
