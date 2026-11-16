import FabricCore
import Testing

/// The one rule for how often a recovery (the path returned or changed, the Mac woke, the person acted) starts a loop's
/// attempts again (backbone 4.6, attack R1-P11): the first is admitted whenever it comes, then none until
/// `RetryPolicy.attemptResetInterval` after the last admitted one, so a burst of recoveries costs a loop at most one
/// extra try a minute.
struct RecoveryResetsTests {
    /// Recoveries at 5, 30, 64.999… and 65 s: the first and the one a minute after it are admitted, the others refused.
    @Test func oneRecoveryAMinuteIsAdmitted() {
        // Arrange
        var resets = RecoveryResets()
        let readings: [Duration] = [.seconds(5), .seconds(30), .seconds(65) - .nanoseconds(1), .seconds(65)]

        // Act
        let admitted = readings.map { resets.admit(at: $0) }

        // Assert
        #expect(admitted == [true, false, false, true])
        #expect(RetryPolicy.attemptResetInterval == .seconds(60))
    }

    /// A refused recovery does not move the minute: recoveries every 20 s from 0 s are admitted at 0, 60 and 120 s.
    @Test func aRefusedRecoveryDoesNotPostponeTheNext() {
        // Arrange
        var resets = RecoveryResets()

        // Act
        let admitted = stride(from: 0, through: 120, by: 20).filter { resets.admit(at: .seconds($0)) }

        // Assert
        #expect(admitted == [0, 60, 120])
    }

    /// Every request is counted, so a loop reading the count sees each one that came since it last looked.
    @Test func requestsAreCounted() {
        // Arrange
        let requests = RecoveryRequests()
        let before = requests.current

        // Act
        requests.request()
        requests.request()

        // Assert
        #expect(before == 0)
        #expect(requests.current == 2)
    }
}
