import FabricAccount
import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal honours a notification wipe stopped at its crash point (PN-S41, EI 1.11): it stops as
/// `afterNotificationsRemoved` with the directory in place, and the next run finishes the wipe.
@Suite(.scratchDirectory)
struct WipeInterruptionTests {
    /// A wipe that answers `interrupted` ends the drive `interrupted(.afterNotificationsRemoved)` under the lease,
    /// releases the lease and leaves the account directory; a later run whose wipe completes ends the session.
    @Test func interruptedWipeStopsTheJournalBeforeTheDirectoryLeaves() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        _ = try await fixture.journal().beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let stopped = await fixture.journal(wipeEnd: .interrupted).resume(fixture.account)
        let directoryAfterStop = FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false))
        let eventsAfterStop = fixture.events.recorded
        let finished = await fixture.journal().resume(fixture.account)

        // Assert
        #expect(stopped == .interrupted(.afterNotificationsRemoved))
        #expect(directoryAfterStop)
        #expect(eventsAfterStop == [.leaseAcquired, .notificationsRemoved(.held, .present), .leaseReleased])
        #expect(finished == .completed(.sessionEnded))
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false)))
    }
}
