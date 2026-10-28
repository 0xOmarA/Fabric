import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN-T20: an in-room verification request addressed to the user has one notification, its alert, which a
/// deadline at `expires_at` withdraws without any EI commit (PN 1.7.3, R2-NOTIFICATIONS-13).
@Suite(.scratchDirectory)
struct VerificationAlertTests {
    /// The requester.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!group:example.org")
    /// The homeserver's time of the request.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// A verification request event addressed to `to`.
    static func request(_ id: String, to: UserId) -> TestEvent {
        .event(
            id, from: alice, type: "m.room.message",
            content: ["msgtype": "m.key.verification.request", "body": "verify?", "from_device": "ALICEDEV", "methods": ["m.sas.v1"], "to": .string(to.rawValue)])
    }

    /// The in-room request to the user is `suppressed(.representedByAlert)` and the alert is its one notification;
    /// the deadline at `expires_at` withdraws the alert through `notify.deadlinesDue`; a request to someone else is an
    /// ordinary candidate.
    @Test func verificationRequestHasOneNotificationAndExpires() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])
        let key = AlertKey.verificationFlow("$toMe")
        let text = NotificationText.verificationRequest(account: AccountLabel(user: LedgerFixture.me), requester: .user(.userId(Self.alice)), supportedMethod: true)

        // Act
        try await fixture.sync(Self.room, [Self.request("$toMe", to: LedgerFixture.me), Self.request("$toBob", to: Self.bob)], origin: LedgerOrigins.live())
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try fixture.ledger.raiseAlert(key, room: nil, text: text, expiresAt: Self.start.advanced(by: .seconds(600)), in: &txn)
        }
        let beforeExpiry = try await fixture.presented()
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue([.alertExpiry(key)], in: &txn)
        }
        let afterExpiry = try await fixture.presented()
        let toMe = try await fixture.candidate(Self.room, try EventId("$toMe"))
        let toBob = try await fixture.candidate(Self.room, try EventId("$toBob"))
        let alert = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.alert(key, in: snapshot) }

        // Assert
        #expect(toMe?.state == .suppressed(.representedByAlert))
        #expect(toBob?.state == .shown(.individual))
        #expect(beforeExpiry.filter { $0.request?.category == .verificationRequest }.count == 1)
        #expect(beforeExpiry.filter { $0.request?.category == .message }.count == 1)
        #expect(afterExpiry.first { $0.row.identifier == beforeExpiry.first { $0.request?.category == .verificationRequest }?.row.identifier }?.row.state == .withdrawn)
        #expect(alert?.state == .withdrawn)
        await fixture.release()
    }
}
