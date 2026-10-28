import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest's encrypted chats with nio (EI 1.36, 1.22; strong oracle: nio is a different implementation with its own
/// vodozemac-backed crypto): everything works without cross-signing, backup or key requests.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestEncryptionInteropTests {
    /// A guest signed in through the production sign-in and owned by the production `ProcessRuntime`, behind
    /// `guest_strict`: tuwunel lists its device keys and hands nio one of its one-time keys; nio's message in an
    /// encrypted room decrypts in the guest's store and the guest's message decrypts in nio; a message whose room key nio
    /// keeps from the guest's device stays undecryptable, with no key request, until nio releases the key, and then
    /// decrypts; with the guest not running, nio writes thread replies among main messages, and the guest owner's own
    /// pagination fills the thread gap through `/messages`, places the replies in order and decrypts them. The guest
    /// never sends `m.room_key_request` (no `key_request` row or `e2ee.requestKey` intent in its store, no such to-device
    /// send in the proxy's log); a key request nio addresses to the guest's device gets no to-device answer at all
    /// (neither `m.forwarded_room_key` nor `m.room_key.withheld`), and no cross-signing, signature or backup request
    /// carries the guest's token, nor does any of the owner's work end refused by the coordinator's guest rule (work outside
    /// the module's list composed for a guest). `guest_strict` refuses nothing.
    @Test func guestEncryptedChatWorksWithoutCrossSigningOrBackup() async throws {
        try await GuestPeerScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let nio = try await scenario.peer(member)
            let mac = try await scenario.mac(named: "guest")
            let start = try await scenario.proxy.logMark()
            let guest = try await OwnedAccount.start(on: mac, proxy: scenario.proxy) { mac in try await mac.signInAsGuest() }
            let user = guest.row.userId
            let device = guest.row.deviceId
            let room = try await GuestPeerSteps.room(as: member, encrypted: true, in: scenario)
            try await GuestPeerSteps.join(room, as: guest)
            try await nio.syncOnce()
            try await nio.syncOnce()

            // Act
            let published = try await GuestEncryption.publishedKeys(of: user, device: device, as: member, in: scenario)
            let incoming = try await nio.sendText("from nio", to: room)
            let decryptedIncoming = try await GuestPeerSteps.waitForDecryption(incoming, of: guest)
            try await GuestPeerSteps.send("from the guest", in: room, as: guest)
            let outgoing = try await GuestEncryption.receive("from the guest", by: nio)
            let withheld = try await nio.sendWithheld("kept back", to: room, from: user, device: device)
            try await GuestEncryption.waitUntilPlaced(withheld.event, in: room, of: guest)
            try await guest.waitForSync(after: try await scenario.proxy.logMark(), proxy: scenario.proxy)
            let beforeRelease = try await guest.readers().read { snapshot throws(StoreFailure) in
                try GuestPeerSteps.decryptedBody(withheld.event, snapshot)
            }.value
            try await nio.releaseWithheld(withheld, to: user, device: device)
            let released = try await GuestPeerSteps.waitForDecryption(withheld.event, of: guest)
            let root = try await nio.sendText("thread root", to: room)
            try await GuestEncryption.waitUntilPlaced(root, in: room, of: guest)
            await guest.stop()
            var replies: [EventId] = []
            for index in 0..<40 {
                if index % 8 == 7 {
                    replies.append(try await nio.sendThreadReply("reply \(replies.count)", root: root, to: room))
                } else {
                    try await nio.sendText("main \(index)", to: room)
                }
            }
            replies.append(try await nio.sendThreadReply("reply \(replies.count)", root: root, to: room))
            let relaunched = try await guest.relaunched(proxy: scenario.proxy)
            let gap = try await GuestEncryption.waitForThreadGap(of: root, in: relaunched)
            let controller = try await relaunched.owner().paginationController(sender: mac.coordinator, time: .system)
            let filled = await controller.paginate(.threadGap(try ThreadGapID(gap), targetReplies: try VisibleItemTarget(500)))
            let order = try await GuestPeerSteps.threadOrder(of: root, in: relaunched)
            var replyBodies: [String] = []
            for reply in replies {
                replyBodies.append(try await GuestPeerSteps.waitForDecryption(reply, of: relaunched))
            }
            _ = try await nio.drainToDevice()
            let requestMark = try await scenario.proxy.logMark()
            try await nio.sendToDevice(
                "m.room_key_request", to: user, device: device,
                content: [
                    "action": "request", "requesting_device_id": .string(member.deviceID.rawValue), "request_id": "nio-asks-the-guest",
                    "body": [
                        "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room.rawValue), "session_id": .string(withheld.session),
                        "sender_key": .string(try await GuestEncryption.curveKey(of: member, in: scenario)),
                    ],
                ])
            try await relaunched.waitForSync(after: try await scenario.proxy.logMark(), proxy: scenario.proxy)
            try await relaunched.waitForSync(after: try await scenario.proxy.logMark(), proxy: scenario.proxy)
            let answers = try await nio.drainToDevice()
            let afterRequest = try await scenario.proxy.log(since: requestMark).filter { $0.accessToken == relaunched.token }
            let log = try await scenario.proxy.log(since: start).filter { $0.accessToken == relaunched.token }
            let keyRequests = try await GuestPeerSteps.keyRequests(of: relaunched)
            let refusals = try await GuestPeerSteps.guestRefusals(of: relaunched)
            let forbidden = try await scenario.proxy.guestState().forbidden
            await relaunched.stop()
            await nio.stop()

            // Assert
            #expect(published.deviceKeys)
            #expect(published.oneTimeKey)
            #expect(decryptedIncoming == "from nio")
            #expect(outgoing)
            #expect(beforeRelease == nil)
            #expect(released == "kept back")
            #expect(GuestEncryption.stop(of: filled) == .gapClosed, "\(filled)")
            #expect(order == replies.map(\.rawValue))
            #expect(replyBodies == replies.indices.map { "reply \($0)" })
            #expect(log.filter { $0.path.hasSuffix("/messages") }.count >= 1)
            #expect(log.filter { $0.path.contains("/sendToDevice/m.room_key_request/") }.isEmpty)
            #expect(keyRequests == 0)
            #expect(afterRequest.filter { $0.path.contains("/sendToDevice/") }.isEmpty, "\(afterRequest.map(\.path))")
            #expect(!answers.contains("m.room_key.withheld") && !answers.contains("m.room.encrypted") && !answers.contains("m.forwarded_room_key"), "\(answers)")
            #expect(log.filter(GuestEncryption.isIdentityOrBackupRequest).isEmpty, "\(log.filter(GuestEncryption.isIdentityOrBackupRequest).map(\.path))")
            #expect(refusals.isEmpty, "\(refusals)")
            #expect(forbidden == 0)
        }
    }
}

/// What tuwunel publishes of the guest's device.
struct PublishedKeys: Sendable {
    /// `/keys/query` lists the device with both keys.
    let deviceKeys: Bool
    /// `/keys/claim` handed out a signed one-time or fallback key.
    let oneTimeKey: Bool
}

/// The steps of the encrypted scenario.
enum GuestEncryption {
    /// The guest device's keys as `member` reads them from tuwunel.
    static func publishedKeys(of user: UserId, device: DeviceId, as member: TestAccount, in scenario: GuestPeerScenario) async throws -> PublishedKeys {
        let query = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.rawValue): .array([])]]), as: member
        ).requiring(status: 200..<300, path: "keys/query").document().root
        let keys = query["device_keys"]?[JSONKey(user.rawValue)]?[JSONKey(device.rawValue)]?["keys"]
        let listed = keys?[JSONKey("ed25519:\(device.rawValue)")] != nil && keys?[JSONKey("curve25519:\(device.rawValue)")] != nil
        let claim = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/keys/claim",
                body: ["one_time_keys": [JSONKey(user.rawValue): [JSONKey(device.rawValue): "signed_curve25519"]]]),
            as: member
        ).requiring(status: 200..<300, path: "keys/claim").document().root
        let claimed = (try? claim["one_time_keys"]?[JSONKey(user.rawValue)]?[JSONKey(device.rawValue)]?.members().isEmpty == false) ?? false
        return PublishedKeys(deviceKeys: listed, oneTimeKey: claimed)
    }

    /// `member`'s own device's Curve25519 key as tuwunel lists it.
    static func curveKey(of member: TestAccount, in scenario: GuestPeerScenario) async throws -> String {
        let query = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(member.userID.rawValue): .array([])]]),
            as: member
        ).requiring(status: 200..<300, path: "keys/query").document().root
        guard let key = query["device_keys"]?[JSONKey(member.userID.rawValue)]?[JSONKey(member.deviceID.rawValue)]?["keys"]?[JSONKey("curve25519:\(member.deviceID.rawValue)")]
        else {
            throw HarnessFailure.malformed(what: "keys/query", reason: "nio's device has no curve25519 key")
        }
        return try key.string()
    }

    /// Syncs nio until it decrypted a message whose body is `body`.
    static func receive(_ body: String, by nio: NioPeer) async throws -> Bool {
        for _ in 0..<30 {
            try await nio.syncOnce(timeout: .seconds(1))
            /* The peer prints the events of a sync before its answer, so they are in once syncOnce returned. */
            if nio.peer.events(named: "room_message").contains(where: { (try? $0.data.decode(String.self, at: "body")) == body }) {
                return true
            }
        }
        return false
    }

    /// Waits until the guest's store placed `event` in `room`.
    static func waitUntilPlaced(_ event: EventId, in room: RoomId, of owned: OwnedAccount) async throws {
        _ = try await eventuallyFinds("the guest's store placed the event", timeout: .seconds(60)) {
            try await GuestPeerSteps.isPlaced(event, in: room, of: owned) ? true : nil
        }
    }

    /// Waits until `root`'s thread holds a gap in the store; its ID.
    static func waitForThreadGap(of root: EventId, in owned: OwnedAccount) async throws -> Int64 {
        try await eventuallyFinds("the thread holds a gap", timeout: .seconds(60)) { try await GuestPeerSteps.threadGaps(of: root, in: owned).first }
    }

    /// Why a paged result stopped.
    static func stop(of result: PaginationResult) -> PaginationStop? {
        guard case .paged(let report) = result else {
            return nil
        }
        return report.stop
    }

    /// Whether a logged request belongs to cross-signing, signatures or key backup.
    static func isIdentityOrBackupRequest(_ entry: ProxyLogEntry) -> Bool {
        entry.path.contains("/keys/device_signing/") || entry.path.contains("/keys/signatures/") || entry.path.contains("/room_keys/")
    }
}
