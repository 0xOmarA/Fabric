import FabricAccount
import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal honours a notification wipe stopped at its crash point (PN-S41, EI 1.11): it stops as
/// `afterNotificationsRemoved` before the next step (the directory leaving its place, or with the directory gone the
/// remains and the sealing key), and the next run finishes the wipe.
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

    /// A pass whose directory already left its place (an earlier pass stopped at the sealing key) removes the
    /// notifications without the lease; a wipe that answers `interrupted` there ends the drive
    /// `interrupted(.afterNotificationsRemoved)` with the sealing-key item kept, and the next run deletes it.
    @Test func interruptedWipeAfterTheDirectoryLeftStopsBeforeTheSealingKeyGoes() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        _ = try await fixture.journal().beginLogout(fixture.account, consent: fixture.consent)
        fixture.leases.refuse(with: .cancelled)
        _ = await fixture.journal().resume(fixture.account)
        fixture.leases.grant()
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        _ = await fixture.journal().resume(fixture.account)
        fixture.keychain.answerNormally()

        // Act
        let stopped = await fixture.journal(wipeEnd: .interrupted).resume(fixture.account)
        let keyAfterStop = fixture.keychain.value(of: fixture.custody.item)
        let lastEventAfterStop = fixture.events.recorded.last
        let finished = await fixture.journal().resume(fixture.account)

        // Assert
        #expect(stopped == .interrupted(.afterNotificationsRemoved))
        #expect(keyAfterStop != nil)
        #expect(lastEventAfterStop == .notificationsRemoved(.free, .gone))
        #expect(finished == .completed(.sessionEnded))
        #expect(fixture.keychain.value(of: fixture.custody.item) == nil)
    }
}
