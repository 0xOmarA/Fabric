import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A withheld notice another member forges, through the app as it ships against tuwunel and Synapse (EI 1.20). Bob is a
/// nio client whose sync key-delivery commands (`Tests/Peers/sync/ext_sync_keys.py`) send a message while keeping its key
/// from the Mac; Mallory, another member, then sends the Mac a withheld notice in clear naming Bob's session and Bob's
/// device key. Before, any notice was looked up by session alone: Bob's message read "withheld" and the Mac stopped asking
/// for its key. Now only Bob's device can say that, over its Olm channel.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForgedWithheldCapabilityTests {
    /// Mallory's forged notice changes nothing: Bob's message still says its key has not arrived yet, never that Bob
    /// withheld it; once Bob's device sends the key, the message shows Bob's words.
    @Test(arguments: HomeserverKind.allCases) func aWithheldNoticeForgedByAnotherMemberChangesNothing(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob", keyDelivery: true)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let mallory = try await scenario.server.registerUser(prefix: "mallory")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice, mallory])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let mac = try app.device
            try await bob.sync()
            let held = try await bob.nio.peer.send(
                "ext_sync_send_withheld",
                [
                    "room": .string(room.rawValue), "count": 1, "bodies": ["Meet at noon"], "user_id": .string(alice.userID.rawValue),
                    "device_id": .string(mac.rawValue),
                ])
            let sent = try held.member("sent").elements()
            let event = try #require(try sent.first?.decode(EventId.self, at: "event_id"))
            let session = try #require(try sent.first?.decode(String.self, at: "session_id"))
            try await app.settle("Bob's message waiting for its key") {
                if case .undecryptable(_, .keyNotYetReceived) = (try? app.shownItem(event))?.content { true } else { false }
            }

            let bobCurve = try await Self.curve25519(of: bob, askedBy: mallory, on: scenario.server)
            let mark = try await app.listener.logMark()

            // Act
            let path = "/_matrix/client/v3/sendToDevice/m.room_key.withheld/forged1"
            let notice: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room.rawValue), "session_id": .string(session),
                "sender_key": .string(bobCurve), "code": "m.unverified", "reason": "forged by another member",
            ]
            let body: JSONValue = ["messages": [JSONKey(alice.userID.rawValue): [JSONKey(mac.rawValue): notice]]]
            _ = try await scenario.server.tenant.request(RawAdminRequest(method: .put, path: path, body: body), as: mallory)
                .requiring(status: 200..<300, path: path)
            try await app.settle("two syncs after the notice", untilAsync: {
                ((try? await app.listener.finishedLog(since: mark) { $0.path.contains("/sync") }) ?? []).count >= 2
            })
            let afterNotice = (try? app.shownItem(event))?.content
            let label = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            let released = try await bob.nio.peer.send(
                "ext_sync_release_held", ["session_ids": [.string(session)], "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            try await app.settle("Bob's message readable") { (try? app.shownMessages().contains { $0.event == event }) == true }

            // Assert
            if case .undecryptable(_, let reason) = afterNotice {
                #expect(reason == .keyNotYetReceived)
            } else {
                Issue.record("Bob's message is not waiting for its key after the forged notice: \(String(describing: afterNotice))")
            }
            #expect(label.contains("hasn't shared the key to this message yet"))
            #expect(try released.decode(Int.self, at: "released") == 1)
            #expect(try app.shownMessages().first { $0.event == event }?.text == "Meet at noon")
        }
    }

    /// The Curve25519 key Bob's device published, as `/keys/query` answers `account`.
    static func curve25519(of peer: SecurityPeer, askedBy account: TestAccount, on server: CapabilityServer) async throws -> String {
        let path = "/_matrix/client/v3/keys/query"
        let body: JSONValue = ["device_keys": [JSONKey(peer.user.rawValue): []]]
        let response = try await server.tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: account)
            .requiring(status: 200..<300, path: path)
        let keys = try response.document().root.member("device_keys")[JSONKey(peer.user.rawValue)]?[JSONKey(peer.device.rawValue)]?.member("keys")
        return try #require(try keys?.decode(String.self, at: JSONKey("curve25519:\(peer.device.rawValue)")))
    }
}
