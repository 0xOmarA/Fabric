import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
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
    /// withheld it (its reason and its row's words are those it had before the notice); once Bob's device sends the key,
    /// the message shows Bob's words.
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
            try await Self.advance(app, "Bob's message shown without its key", until: {
                if case .undecryptable = (try? app.shownItem(event))?.content { true } else { false }
            })
            let beforeNotice = (try? app.shownItem(event))?.content
            let labelBefore = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""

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
            try await Self.advance(app, "two syncs after the notice", until: {
                ((try? await app.listener.finishedLog(since: mark) { $0.path.contains("/sync") }) ?? []).count >= 2
            })
            let afterNotice = (try? app.shownItem(event))?.content
            let label = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            let released = try await bob.nio.peer.send(
                "ext_sync_release_held", ["session_ids": [.string(session)], "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            try await Self.advance(app, "Bob's message readable", until: { (try? app.shownMessages().contains { $0.event == event }) == true })

            // Assert
            guard case .undecryptable(_, let before) = beforeNotice, case .undecryptable(_, let after) = afterNotice else {
                Issue.record("Bob's message is not shown without its key: \(String(describing: beforeNotice)), \(String(describing: afterNotice))")
                return
            }
            if case .withheld = after {
                Issue.record("the forged notice labelled Bob's message withheld")
            }
            #expect(after == before)
            #expect(label == labelBefore)
            #expect(try released.decode(Int.self, at: "released") == 1)
            #expect(try app.shownMessages().first { $0.event == event }?.text == "Meet at noon")
        }
    }

    /// Advances the app's clock deadline by deadline, at most a minute in all, until `done` holds.
    static func advance(_ app: CapabilityApp, _ what: String, until done: () async -> Bool) async throws {
        var passed = Duration.zero
        while true {
            try await app.server.timeline.settle()
            if await done() {
                return
            }
            guard let next = app.time.nextDeadline, passed < .seconds(60) else {
                throw CapabilityFailure.rested(what, report: "\(passed) passed: \(app.time.report)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            try await app.server.timeline.advance(by: step)
            passed += step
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
