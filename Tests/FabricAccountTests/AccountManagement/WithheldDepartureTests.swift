import FabricAccount
import FabricCore
import FabricWork
import Synchronization
import FabricTestTime
import Testing

/// A departure whose operation the server's facts withheld (`notPermittedByServer`, owner decision 15; EI 1.34
/// "Account departure"): nothing was sent, so when the server ended this device's session meanwhile the session ended
/// elsewhere and the journal is not entered, unlike an operation whose request may have left.
@Suite
struct WithheldDepartureTests {
    /// The withheld deactivation then a revoked device: the session ended elsewhere and the journal stays empty; a
    /// local fault in the same place may have sent the request, so that departure enters the journal unconfirmed.
    @Test func withheldOperationFollowedByARevokedDeviceIsNotTheDeparture() async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let consent = DestructiveConsent(confirming: .account(account))
        let revoked = DeviceSessionEnd.retired(.deviceRevoked(.hardLogout))
        let withheldJournal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let faultJournal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let withheld = AccountDeparture(
            account: account, runner: ScriptedRunner(end: .ended(.failed(.notPermittedByServer))), journal: withheldJournal,
            session: EndsAfterTheFirstRead(end: revoked), time: ManualTimeSource().timeSource)
        let fault = AccountDeparture(
            account: account, runner: ScriptedRunner(end: .ended(.failed(.localFault))), journal: faultJournal,
            session: EndsAfterTheFirstRead(end: revoked), time: ManualTimeSource().timeSource)

        // Act
        let withheldOutcome = await withheld.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: CancellingResponder())
        let faultOutcome = await fault.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: CancellingResponder())

        // Assert
        #expect(withheldOutcome == .sessionEndedElsewhere(revoked))
        #expect(withheldJournal.entries.isEmpty)
        #expect(faultOutcome == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(faultJournal.entries.count == 1)
    }
}

/// A session that exists at the departure's first read and has ended at every later one, as when the server revoked
/// the device while the operation ran; it never wakes the departure's watch (the operation ends first).
final class EndsAfterTheFirstRead: SessionWatch {
    /// How it ended.
    private let end: DeviceSessionEnd
    /// The reads so far.
    private let reads = Mutex(0)

    /// A session that ends as `end`.
    init(end: DeviceSessionEnd) {
        self.end = end
    }

    /// Exists at the first read, ended afterwards.
    func session(of account: AccountKey) async -> DeviceSessionStanding {
        let read = reads.withLock { count -> Int in
            count += 1
            return count
        }
        return read == 1 ? .exists : .ended(end)
    }

    /// No wake: the operation's end comes first.
    func sessionEnd(of account: AccountKey) async -> DeviceSessionEnd? {
        nil
    }
}
