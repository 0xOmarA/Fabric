import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Withheld notices through the app as it ships against tuwunel and Synapse (EI 1.20). Bob is a nio client whose sync
/// key-delivery commands (`Tests/Peers/sync/ext_sync_keys.py`) keep a session's key from the Mac. A notice counts only for
/// the messages of the user who sent it: one Mallory forges about Bob's session names nothing (before, a notice was looked
/// up by session alone, so Bob's message read "withheld" and the Mac stopped asking for its key), and Bob's own notice in
/// clear, as every client sends it, names his reason while the Mac goes on asking its other devices for the key.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForgedWithheldCapabilityTests {
    /// The forged notice changes nothing: Bob's message that arrives after it is shown waiting for its key (as the one before
    /// it), never as withheld by Bob; once Bob's device sends the key, both show his words.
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
            let first = try #require(try sent.first?.decode(EventId.self, at: "event_id"))
            let session = try #require(try sent.first?.decode(String.self, at: "session_id"))
            try await Self.advance(app, "Bob's first message shown without its key", until: { Self.undecryptable(first, in: app) != nil })
            let firstReason = Self.undecryptable(first, in: app)
            let bobCurve = try await Self.curve25519(of: bob, askedBy: mallory, on: scenario.server)

            // Act
            let path = "/_matrix/client/v3/sendToDevice/m.room_key.withheld/forged1"
            let notice: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room.rawValue), "session_id": .string(session),
                "sender_key": .string(bobCurve), "code": "m.unverified", "reason": "forged by another member",
            ]
            let body: JSONValue = ["messages": [JSONKey(alice.userID.rawValue): [JSONKey(mac.rawValue): notice]]]
            _ = try await scenario.server.tenant.request(RawAdminRequest(method: .put, path: path, body: body), as: mallory)
                .requiring(status: 200..<300, path: path)
            let second = try await bob.sendText("Bring the plans", to: room)
            try await Self.advance(app, "Bob's second message shown without its key", until: { Self.undecryptable(second, in: app) != nil })
            let secondReason = Self.undecryptable(second, in: app)
            let label = try app.rowView(of: second, in: .conversation).accessibilityLabel() ?? ""
            let released = try await bob.nio.peer.send(
                "ext_sync_release_held", ["session_ids": [.string(session)], "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            try await Self.advance(app, "Bob's messages readable", until: {
                let shown = (try? app.shownMessages()) ?? []
                return shown.contains { $0.event == first } && shown.contains { $0.event == second }
            })

            // Assert
            if case .withheld = secondReason {
                Issue.record("the forged notice labelled Bob's message withheld")
            }
            #expect(Self.waitsForItsKey(firstReason) && Self.waitsForItsKey(secondReason), "\(String(describing: firstReason)), \(String(describing: secondReason))")
            #expect(!label.contains(L10n.timelineUndecryptableWithheldUnverified()))
            #expect(try released.decode(Int.self, at: "released") == 1)
            #expect(try app.shownMessages().filter { [first, second].contains($0.event) }.map(\.text) == ["Meet at noon", "Bring the plans"])
        }
    }

    /// Bob's nio client blocks the Mac (nio's own setting, so nio's sharing really leaves the Mac out) and sends Alice's Mac
    /// his own notice in clear, as clients send it. Alice's phone, a nio client the Mac verified with it, got the key. The Mac
    /// shows Bob's reason, and still asks the phone for the key: the request goes out, the phone answers, and the message
    /// becomes readable. (Under the rule this replaces, a notice in clear counted for nothing and the row said the key had
    /// not come yet; under the rule before that, the notice stopped the request and the message stayed unreadable.)
    @Test(arguments: HomeserverKind.allCases) func theSendersOwnNoticeNamesTheReasonWhileTheMacAsksItsOtherDevice(
        on server: HomeserverKind
    ) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob", keyDelivery: true)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice, keyDelivery: true)
            let identity = try await phone.publishIdentity()
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let mac = try app.device
            try await phone.sync()
            try await KeyReRequestCapabilityTests.verifyTheMac(mac, with: phone, identity: identity, alice: alice, app: app, scenario: scenario)
            try await bob.sync()
            _ = try await bob.nio.peer.send(
                "ext_sync_block_device", ["user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])

            // Act
            let event = try await bob.sendText("Meet at noon", to: room)
            _ = try await bob.nio.peer.send(
                "ext_sync_send_withheld_notice",
                [
                    "room": .string(room.rawValue), "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue),
                    "code": "m.unverified",
                ])
            try await app.settle("Bob's message shows his reason") { Self.undecryptable(event, in: app) == .withheld(.unverified) }
            try await app.settle("the Mac asks its other devices", untilAsync: { await app.keyRequests().count == 1 })
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the request sent", untilAsync: { await app.keyRequests().map(\.state) == [.sent] })
            let whileAsked = Self.undecryptable(event, in: app)
            let label = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            let answered = try await phone.nio.peer.send("ext_sync_answer_key_requests", ["expect": 1])
            try await app.settle("Bob's message readable") { ((try? app.shownMessages()) ?? []).contains { $0.event == event } }

            // Assert
            #expect(whileAsked == .withheld(.unverified))
            #expect(label.contains(L10n.timelineUndecryptableWithheldUnverified()))
            #expect(try answered.decode(Int.self, at: "answered") == 1)
            #expect(try app.shownMessages().filter { $0.event == event }.map(\.text) == ["Meet at noon"])
        }
    }

    /// Whether `reason` is one of a message that waits for its key (not withheld, not at fault).
    static func waitsForItsKey(_ reason: UndecryptableReason?) -> Bool {
        switch reason {
        case .keyNotYetReceived, .sentBeforeThisDevice, .askingOtherDevices(.keyNotYetReceived), .askingOtherDevices(.sentBeforeThisDevice): true
        default: false
        }
    }

    /// Why `event` is shown without its key, nil while it is not shown so.
    static func undecryptable(_ event: EventId, in app: CapabilityApp) -> UndecryptableReason? {
        if case .undecryptable(_, let reason) = (try? app.shownItem(event))?.content { reason } else { nil }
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
