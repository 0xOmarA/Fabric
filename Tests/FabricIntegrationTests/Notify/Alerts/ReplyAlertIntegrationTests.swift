import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The integration variant of PN-S50 (attack R1-B10): a reply typed into a notification, into an encrypted room whose
/// peer reset their identity, is imported from the inbox with `CommandOrigin.notificationResponse`, and DC's send
/// parks it `blockedByPolicy` (C69); the alert sources present exactly one `responseNotSent` notification naming the
/// room and the reason in the parking transaction. Acknowledging the change in the app (EI's `e2ee.pin` command, with
/// no retry: the acknowledgement reopens the send it blocked, EI 1.18) sends the reply, and the notification is
/// withdrawn. bob is the EI driver (nio) whose cross-signing identity tuwunel stores and
/// replaces; nio decrypting the reply is the oracle that it really went out. Level L1 for the identity change
/// (tuwunel's `device_lists.changed` and key objects) and the delivery (nio, vodozemac); the agent-only system
/// variant runs in W11.6.
@Suite(.scratchDirectory)
struct ReplyAlertIntegrationTests {
    /// The notification the reply answers.
    static let notification = try! NotificationIdentifier("fab1.0123456789abcdef0123456789abcdef.00000000.e.1.1.0")

    /// The parked reply has one pending `responseNotSent` notification for the room with the reason
    /// `blockedByPolicy`; after the acknowledgement the reply is sent, nio decrypts it, and that one
    /// notification is withdrawn with no other presented. The reply's row is read once after its import; its park and
    /// its send are read as the intent's committed settlement, and Bob's identity at the owner's commits after a sync
    /// pass with sync off.
    @Test
    func notificationReplyThatParksRaisesOneNotSentAlert() async throws {
        try await LedgerEngine.with { fixture in
            // Arrange
            let bobAccount = try await fixture.net.server.registerUser(prefix: "bob")
            let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
            let bob = VerifyDriver(nio: try await NioPeer.start(account: bobAccount, homeserver: fixture.net.server.serverURL, extensions: [extensions]))
            try await bob.nio.syncOnce()
            _ = try await bob.identity()
            let room = try await fixture.sharedRoom(with: bob.nio, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await ReplyOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            try await Self.awaitIdentity(of: bobAccount.userID, .pinned, owner)
            try await owner.write { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(bobAccount.userID),
                    case .found(let pin) = try IdentityPins.pin(of: nid, in: txn)
                else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "expected the peer's master pin"))
                }
                _ = try IdentityPins.adoptVerified(bobAccount.userID, master: pin.masterKey, in: &txn)
            }
            _ = try await bob.identity(password: bobAccount.password)
            try await Self.awaitIdentity(of: bobAccount.userID, .verifiedThenChanged, owner)
            let reply = try SendRoomEventCommand.text("typed into the banner", in: room)

            // Act
            let parked = try await owner.running { _ in
                _ = try await SendSubmitter(submitter: owner.submitter, submissions: setup.submissions).submit(reply, origin: .notificationResponse(Self.notification))
                _ = try await owner.importer.importPending()
                guard case .found(let record) = try await owner.outgoing(reply.transaction) else {
                    throw ReplyAlertTestFailure.notImported
                }
                let intent = record.intent
                let settlement = try await owner.settled(intent, "the reply parks")
                let alert = try await owner.read { snapshot throws(StoreFailure) in try StoredAlert.read(.intent(intent), in: snapshot) }
                return ParkedReply(intent: intent, settlement: settlement, alert: alert)
            }
            _ = try await owner.submitter.submit(try Command(PinCommand(.acknowledgeChange, user: bobAccount.userID), lane: .independent, origin: .ui))
            _ = try await owner.importer.importPending()
            let sent = try await owner.running { _ in try await owner.settled(parked.intent, "the reply is sent") }
            try #require(sent == .gone)
            let afterSend = try await owner.read { snapshot throws(StoreFailure) in try StoredAlert.read(.intent(parked.intent), in: snapshot) }
            await owner.release()
            try await bob.nio.syncOnce()
            let received = try await bob.nio.waitForMessage(body: "typed into the banner")
            await bob.nio.stop()

            // Assert
            #expect(parked.settlement == .parked)
            #expect(parked.alert.row?.state == .shown)
            #expect(parked.alert.presented.map(\.state) == [.pending])
            #expect(parked.alert.presented.map { $0.request?.category } == [.responseNotSent])
            #expect(parked.alert.presented.map { $0.request?.text } == [.responseNotSent(room: RoomLabel(.named(UserText("Shared"))), reason: .blockedByPolicy)])
            #expect(sent == .gone)
            #expect(afterSend.row?.state == .withdrawn)
            #expect(afterSend.presented.map(\.state) == [.withdrawn])
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// Runs Alice's intent engine with sync off, syncs once (`SendRun.syncPass(_:)`: the sync engine follows
    /// `device_lists.changed`) and reads until her store shows `user`'s identity in `state` (EI queries the keys and the
    /// trust graph pins them): the store is read now and after each commit of the owner's writer, and with sync off the
    /// wait fails at idle when the identity never reaches `state`, instead of holding the run until the watchdog.
    private static func awaitIdentity(of user: UserId, _ state: UserIdentityState, _ owner: SendOwner) async throws {
        try await owner.running(sync: .off) { run in
            try await run.syncPass("sync brings \(user.rawValue)'s device list")
            _ = try await owner.untilCommitted("\(user.rawValue)'s identity is \(state)") { snapshot throws(StoreFailure) -> Bool? in
                try TrustGraph.userIdentity(of: user, in: snapshot) == state ? true : nil
            }
        }
    }
}

/// Why the reply-alert test could not go on.
private enum ReplyAlertTestFailure: Error {
    /// The reply had no outgoing row right after its import.
    case notImported
}

/// What the test saw once the reply parked.
private struct ParkedReply: Sendable {
    /// The reply's intent.
    let intent: IntentID
    /// How it settled.
    let settlement: IntentSettlement
    /// Its alert as the ledger stored it.
    let alert: StoredAlert
}
