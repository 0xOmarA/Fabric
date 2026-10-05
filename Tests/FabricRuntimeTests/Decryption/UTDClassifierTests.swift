import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import Testing

/// `UTDClassifier` (EI 1.20): the reason is a pure function of stored facts, decided by precedence, and never a
/// guess when the facts are not known (backbone 5.5).
struct UTDClassifierTests {
    /// One classification: the facts that differ from a baseline and the reason they must give.
    struct Case: Sendable, CustomTestStringConvertible {
        /// What the case shows.
        let name: String
        /// The facts.
        let facts: UTDFacts
        /// The expected reason.
        let reason: UndecryptableReason

        /// The case's name in the test report.
        var testDescription: String { name }
    }

    /// The facts of a newly sent event in a visible room on a device that existed when it was sent, with
    /// `change` applied.
    static func facts(_ change: (inout FactParts) -> Void) -> UTDFacts {
        var parts = FactParts()
        change(&parts)
        return UTDFacts(
            session: parts.session, withheld: parts.withheld, membership: parts.membership, deviceSince: parts.deviceSince,
            sentAt: parts.sentAt, backup: parts.backup, channel: parts.channel)
    }

    /// The cases, one per rule of the precedence.
    static let cases: [Case] = [
        Case(name: "visible new event", facts: facts { _ in }, reason: .keyNotYetReceived),
        Case(
            name: "held copy starts too late, even with a notice", facts: facts { $0.session = .ratchetedPast(MessageIndex(4)); $0.withheld = .unverified },
            reason: .ratchetedPastIndex(firstKnown: MessageIndex(4))),
        Case(name: "withheld before membership", facts: facts { $0.withheld = .unverified; $0.membership = .known(.notVisible) }, reason: .withheld(.unverified)),
        Case(name: "pending backup fetch", facts: facts { $0.backup = .fetchPending }, reason: .awaitingBackup),
        Case(
            name: "unusable backup copy", facts: facts { $0.backup = .copyUnusable(.decryptionFailed) },
            reason: .backupCopyUnusable(.decryptionFailed)),
        Case(name: "sent before our join", facts: facts { $0.membership = .known(.notVisible) }, reason: .sentBeforeJoin),
        Case(name: "older than this device", facts: facts { $0.sentAt = ServerInstant(milliseconds: 500) }, reason: .sentBeforeThisDevice),
        Case(name: "channel being repaired", facts: facts { $0.channel = .repairing }, reason: .olmChannelBroken),
        Case(name: "membership not loaded", facts: facts { $0.membership = .unknown(.notYetLoaded) }, reason: .unknown),
        Case(name: "device age not known", facts: facts { $0.deviceSince = .unknown(.notYetLoaded) }, reason: .unknown),
    ]

    /// Each fact decides the reason in its turn of the precedence; with membership or the device's age unknown
    /// the reason is `unknown`, not `keyNotYetReceived`.
    @Test(arguments: cases) func classifierPicksTheReasonItsPrecedenceNames(_ classification: Case) {
        // Arrange
        let facts = classification.facts

        // Act
        let reason = UTDClassifier.classify(facts)

        // Assert
        #expect(reason == classification.reason)
    }
}

/// The parts of `UTDFacts`, with a baseline that classifies as `keyNotYetReceived`.
struct FactParts {
    /// No copy held.
    var session = HeldSession.absent
    /// No notice.
    var withheld: WithheldCode?
    /// Visible.
    var membership = Knowledge<MembershipAtEvent>.known(.visible)
    /// The device started at 1,000 ms.
    var deviceSince = Knowledge<ServerInstant>.known(ServerInstant(milliseconds: 1_000))
    /// Sent at 2,000 ms.
    var sentAt = ServerInstant(milliseconds: 2_000)
    /// No backup.
    var backup = BackupForSession.noUsableBackup
    /// A healthy channel.
    var channel = OlmChannelHealth.healthy
}
