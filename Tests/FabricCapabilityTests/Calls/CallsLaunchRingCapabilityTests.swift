import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// A call that arrives while the app is quit (spec `voip_events.md` lines 68-69, "Call Event Liveness": an invite found
/// still valid on startup is signalled once a sync completed). The app and the agent are each composed from their own
/// shipping roots on one Mac, the clock the capability server's manual one; Bob is a nio client of the same tuwunel who
/// places the call. The agent rings through the system's notification (the ledger's `ring`), and the relaunched app
/// mirrors the ring that is still open in its ring mirror, once, or shows nothing for a call the ledger already ended.
///
/// The listener takes events' ages and its `Date` header from the virtual clock (`ServerTimeSource.fromVirtualClock`),
/// so the ring's end the agent stored on the homeserver's clock means the same to the app that takes over.
///
/// The independent sides: Bob's events are nio's, the answer from Alice's other device is written straight at tuwunel
/// with the token of the device her registration created (the app signs in with one of its own), Alice's answer from the
/// relaunched app is read back from tuwunel, and the rings are counted in the Mac's notification centre, which both
/// processes' presenters post to.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsLaunchRingCapabilityTests {
    /// Bob's call.
    static let bobCall = "nio-launch-call"
    /// Bob's party.
    static let bobParty = "NIOLAUNCH"
    /// Bob's offer: one audio section.
    static let bobOffer = "v=0\r\no=- 7 7 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"

    /// Bob calls while the app is quit and the agent rings; the app launches while the invite is still valid: after its
    /// first sync the ring mirror shows the call, Join answers it (tuwunel holds Alice's `m.call.answer`), and the Mac's
    /// notification centre holds one ring for it, the agent's.
    ///
    /// The order forced here is the one that left the answer unsent in whole runs of the suite: the answer prepares its
    /// media with the homeserver's TURN credentials, and the relaunched app can fetch them only once it has taken the
    /// account over from the agent, which may not have happened when Join is pressed. The listener holds
    /// `/voip/turnServer` from before the launch, so the fetch never ends while the call is set up whatever the hand-over
    /// does: Join waits for it `TurnCredentialCache.setupPatience` on the clock and no longer, the answer goes out without
    /// TURN, and the answer reaches tuwunel once the store's owner sends it (the agent, or the app after the hand-over,
    /// which escalates after the agent's idle threshold).
    @Test func inviteStillValidAtLaunchRingsOnceAndIsAnswerable() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let quit = try await Self.agentRinging(in: scenario)
            _ = try await quit.app.listener.addRule(ProxyMatch(method: .get, path: "/voip/turnServer$"), .hold(name: Self.heldTurn, until: .release))
            let media = AnsweringCallMedia()
            let app = try await Self.relaunchWithFreshSync(quit, in: scenario, media: media)
            try await app.pressInRing(.answer, of: quit.room)
            _ = try await app.settleCall(in: quit.room, "Alice's answer waiting for the TURN credentials") { phase in
                if case .answering = phase { true } else { false }
            }

            // Act
            try await scenario.server.timeline.advance(by: TurnCredentialCache.setupPatience)
            _ = try await app.settleCall(in: quit.room, "Alice's answer sent") { phase in
                if case .connecting = phase { true } else { false }
            }
            var answers = try await Self.answers(in: quit, from: scenario)
            for _ in 0..<Self.handOverSeconds where answers.isEmpty {
                try await scenario.server.timeline.advance(by: .seconds(1))
                try await app.settle("the answer's send carried on") { true }
                answers = try await Self.answers(in: quit, from: scenario)
            }
            try await app.listener.release(name: Self.heldTurn)

            // Assert
            #expect(answers.map(\.sender) == [quit.alice.userID])
            #expect(answers.map(\.content["call_id"]) == [Self.bobCall])
            #expect(media.engine.preparedServers == [[]], "the answer's media was prepared with TURN servers the listener never gave")
            let rings = try Self.rings(on: quit.mac)
            #expect(rings.count == 1, "\(rings)")
        }
    }

    /// Bob's invite waits 40 s with the app quit, then the app launches and mirrors the ring: when the ledger ends the
    /// system's ring at the invite's lifetime (a missed call), the ring mirror closes with it and the call ends as expired
    /// by 112 s after the invite, although the app, which learned of the invite only at launch (40 s), would have timed
    /// it out on its own at about 130 s.
    @Test func launchRingEndsWithTheSystemRing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let quit = try await Self.agentRinging(in: scenario)
            try await scenario.server.timeline.advance(by: .seconds(40))
            let app = try await Self.relaunchWithFreshSync(quit, in: scenario, media: AnsweringCallMedia())
            let calls = try app.calls
            try await app.settle("Bob's call in the ring mirror") { calls.coordinator.ringPanel(for: quit.room) != nil }
            let ringing = try #require(calls.live[quit.room]?.call)

            // Act
            try await scenario.server.timeline.advance(by: .seconds(52))
            try await scenario.server.timeline.advance(by: .seconds(20))
            try await app.settle("the missed call of the ended ring") {
                (try? quit.mac.notifications.state().adds.contains { $0.request.category == .missedCall }) == true
            }
            let outcome = await calls.registry.outcome(of: ringing)

            // Assert
            #expect(calls.coordinator.ringPanel(for: quit.room) == nil)
            #expect(calls.live[quit.room] == nil)
            #expect(outcome == .inviteExpired)
        }
    }

    /// Bob's invite runs out while the app is quit: the agent's ring ends with a missed call, and the app launched after
    /// it shows no ring mirror and holds no call at rest.
    @Test func inviteExpiredBeforeLaunchDoesNotRing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let quit = try await Self.agentRinging(in: scenario)
            try await scenario.server.timeline.advance(by: .seconds(95))
            try await quit.alone.settle("the agent's missed call") { (try? quit.alone.posted().contains { $0.category == .missedCall }) == true }

            // Act
            let app = try await scenario.relaunchApp(after: quit.app, leaving: quit.alone, calls: AnsweringCallMedia())
            try await app.settle("Alice's account shown again") { (try? app.session) != nil }
            try await app.settle("the relaunched app at rest") { true }

            // Assert
            #expect(try app.calls.coordinator.ringPanel(for: quit.room) == nil)
            #expect(try app.call(in: quit.room) == nil)
            let rings = try Self.rings(on: quit.mac)
            #expect(rings.count == 1, "\(rings)")
        }
    }

    /// Alice answers Bob's call on another device while the app is quit: the agent's ring is withdrawn, and the app
    /// launched afterwards shows no ring mirror and holds no call at rest.
    @Test func inviteAnsweredOnAnotherDeviceBeforeLaunchDoesNotRing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let quit = try await Self.agentRinging(in: scenario)
            let answer: JSONValue = [
                "call_id": .string(Self.bobCall), "party_id": "ALICEPHONE", "version": "1", "answer": ["type": "answer", "sdp": .string(Self.bobOffer)],
            ]
            _ = try await scenario.server.sendEvent(type: "m.call.answer", content: answer, to: quit.room, as: quit.alice)
            let ring = try #require(try quit.alone.posted().first { $0.category == .ring })
            try await quit.alone.settle("the agent's ring withdrawn") { (try? quit.mac.notifications.state().removals.contains(ring.identifier)) == true }

            // Act
            let app = try await scenario.relaunchApp(after: quit.app, leaving: quit.alone, calls: AnsweringCallMedia())
            try await app.settle("Alice's account shown again") { (try? app.session) != nil }
            try await app.settle("the relaunched app at rest") { true }

            // Assert
            #expect(try app.calls.coordinator.ringPanel(for: quit.room) == nil)
            #expect(try app.call(in: quit.room) == nil)
            let rings = try Self.rings(on: quit.mac)
            #expect(rings.count == 1, "\(rings)")
        }
    }

    /// With the app and the agent both running, Bob's call rings once in the Mac's notification centre and shows once
    /// in the app's ring mirror.
    @Test func appAndAgentTogetherRingOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let (app, _) = try await scenario.launchAppWithAgent(calls: AnsweringCallMedia())
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }

            // Act
            _ = try await bob.sendCallInvite(Self.invite(to: alice), to: room)
            let calls = try app.calls
            try await app.settle("Bob's call in the ring mirror") { calls.coordinator.ringPanel(for: room) != nil }
            try await app.settle("the system's ring posted") { (try? Self.rings(on: app.mac).isEmpty) == false }

            // Assert
            let rings = try Self.rings(on: app.mac)
            let everything = try app.mac.notifications.state().adds.map { "\($0.presenter) \($0.request.category) \($0.request.identifier.rawValue)" }
            #expect(rings.count == 1, "\(everything)")
            #expect(calls.coordinator.ringRooms == [room])
        }
    }

    /// With the app alone (no agent), Bob's call rings once in the Mac's notification centre and shows in the ring mirror.
    @Test func appAloneRingsOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let app = try await scenario.launchApp(calls: AnsweringCallMedia())
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }

            // Act
            _ = try await bob.sendCallInvite(Self.invite(to: alice), to: room)
            let calls = try app.calls
            try await app.settle("Bob's call in the ring mirror") { calls.coordinator.ringPanel(for: room) != nil }
            try await app.settle("the system's ring posted") { (try? Self.rings(on: app.mac).isEmpty) == false }

            // Assert
            let rings = try Self.rings(on: app.mac)
            let everything = try app.mac.notifications.state().adds.map { "\($0.presenter) \($0.request.category) \($0.request.identifier.rawValue)" }
            #expect(rings.count == 1, "\(everything)")
        }
    }

    /// The name of the listener's hold on `/voip/turnServer`.
    private static let heldTurn = "turn"
    /// The most clock seconds the test lets pass, one at a time, for the answer's send to reach tuwunel after it left the
    /// call: the agent sends it while it owns the store, and a yield it never finishes is escalated after its idle
    /// threshold (10 s), when the app takes the store over and sends it.
    private static let handOverSeconds = 15

    /// Gives the account's sync owner a new event once the reopened session exists. A launch ring waits for a sync
    /// received after launch, and an otherwise idle fixture leaves that response to the long poll or the lease handoff.
    private static func relaunchWithFreshSync(_ quit: QuitWithRing, in scenario: CapabilityScenario, media: AnsweringCallMedia) async throws -> CapabilityApp {
        let app = try await scenario.relaunchApp(after: quit.app, leaving: quit.alone, calls: media)
        try await app.settle("the reopened account is shown") { (try? app.session) != nil }
        let readers = try app.session.surface.readers
        let marker = try await quit.bob.sendText("Sync after launch", to: quit.room)
        try await app.settle("the post-launch sync committed", untilAsync: {
            try await readers.read { snapshot throws(StoreFailure) in
                if case .interned = try snapshot.lookup(marker) { true } else { false }
            }.value
        })
        return app
    }

    /// The `m.call.answer` events tuwunel holds in the room, as Bob reads them.
    private static func answers(in quit: QuitWithRing, from scenario: CapabilityScenario) async throws -> [CapabilityRoomEvent] {
        try await scenario.server.contentHistory(of: quit.room, as: quit.bob.account).filter { $0.type == "m.call.answer" }
    }

    /// Bob's invite to Alice, valid for 90 s.
    private static func invite(to alice: TestAccount) -> CapabilityCallInvite {
        CapabilityCallInvite(call: bobCall, party: bobParty, invitee: alice.userID, sdp: bobOffer, lifetimeMilliseconds: 90_000)
    }

    /// The rings the Mac's notification centre was asked to post, by either process: their notifications. A ring re-alerts
    /// every 25 s by adding its one notification again (PN 1.9 "Present"), so a call that rings once has one.
    private static func rings(on mac: CapabilityMac) throws -> Set<String> {
        Set(try mac.notifications.state().adds.filter { $0.request.category == .ring }.map(\.request.identifier.rawValue))
    }

    /// Alice signed in with the agent, the app quit, Bob's call placed and rung by the agent alone.
    private static func agentRinging(in scenario: CapabilityScenario) async throws -> QuitWithRing {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
        let (app, agent) = try await scenario.launchAppWithAgent(calls: AnsweringCallMedia())
        try await app.listener.setServerTime(age: .fromVirtualClock, date: .fromVirtualClock)
        _ = try await app.signIn(alice)
        try await app.settle("the app at rest") { true }
        try await app.quit()
        let alone = try await agent.alone(after: app)
        try await alone.settle("the agent at rest with the app quit") { true }
        _ = try await bob.sendCallInvite(invite(to: alice), to: room)
        try await alone.settle("the agent's ring") { (try? alone.posted().contains { $0.category == .ring }) == true }
        return QuitWithRing(app: app, mac: app.mac, alone: alone, bob: bob, alice: alice, room: room)
    }
}

/// A Mac whose app quit while the agent rings for Bob's call.
@MainActor
private struct QuitWithRing {
    /// The app that quit.
    let app: CapabilityApp
    /// The Mac.
    let mac: CapabilityMac
    /// The agent, alone.
    let alone: AgentAlone
    /// Bob.
    let bob: CapabilityCounterpart
    /// Alice.
    let alice: TestAccount
    /// Their room.
    let room: RoomId
}

