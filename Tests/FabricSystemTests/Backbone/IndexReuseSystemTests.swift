import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Outbound crypto while ownership moves between an agent and an app `FabricHost` (backbone 3.4; EI 1.2 E1, 1.19,
/// 1.20; C8, C41): only the owner encrypts, so no Megolm index and no Olm chain step is ever used twice, however the
/// commands of both processes interleave with the handovers. nio is the receiver and the oracle: it decrypts every
/// message, the Megolm indices are read from the events the server holds and the Olm chain positions from the
/// messages nio decrypts (`CipherCapture`).
@Suite(.serialized, .scratchDirectory)
struct IndexReuseSystemTests {
    /// C41: 500 sends, one every 100 ms, the even ones submitted to the app's inbox while an app runs and the rest to the
    /// agent's, while an app launches or quits every 3 s: nio decrypts each of the 500 bodies exactly once, the server holds 500 encrypted
    /// events from the account, and no (session, index) pair and no Olm (ratchet key, chain index) repeats.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func concurrentSendsDuringHandoversNeverReuseIndex() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await IndexReuseFixture.start(scenario, prefix: "index")

            // Act
            let bodies = try await fixture.storm.run(count: 500, prefix: "c41", interval: .seconds(3), pace: .milliseconds(100))
            let outcome = try await fixture.collect(bodies)

            // Assert
            #expect(outcome.decryptedBodies == bodies.sorted())
            #expect(outcome.megolm.count == bodies.count)
            #expect(Set(outcome.megolm.map { MegolmKey(session: $0.session, index: $0.index) }).count == outcome.megolm.count)
            #expect(Set(outcome.olm).count == outcome.olm.count)
            #expect(outcome.handovers >= 10)
        }
    }

    /// C8: for ten minutes a message is submitted every 200 ms, alternately to the app's inbox (while an app runs) and
    /// the agent's, while an app launches or quits every 3 s: every message decrypts at nio exactly once, and no Megolm
    /// (session, index) pair and no Olm (ratchet key, chain index) repeats across the Megolm sessions Fabric rotated and
    /// shared over Olm meanwhile.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(25)))
    func twoProcessesSendingNeverReuseMegolmIndexOrOlmChain() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await IndexReuseFixture.start(scenario, prefix: "chain")

            // Act
            let bodies = try await fixture.storm.run(for: .seconds(600), prefix: "c8", interval: .seconds(3), pace: .milliseconds(200))
            let outcome = try await fixture.collect(bodies)

            // Assert
            #expect(outcome.decryptedBodies == bodies.sorted())
            #expect(outcome.megolm.count == bodies.count)
            #expect(Set(outcome.megolm.map { MegolmKey(session: $0.session, index: $0.index) }).count == outcome.megolm.count)
            #expect(Set(outcome.megolm.map(\.session)).count >= 2)
            #expect(!outcome.olm.isEmpty)
            #expect(Set(outcome.olm).count == outcome.olm.count)
        }
    }
}

/// An account in an encrypted room with nio, an agent and an app host, and the storm over them.
private struct IndexReuseFixture {
    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// nio.
    let bob: NioPeer
    /// The room.
    let room: RoomId
    /// The hosts.
    let pair: HostPair
    /// The storm over them.
    let storm: SendStorm

    /// An agent owning a new account that shares an encrypted room with nio, which records Olm and syncs.
    static func start(_ scenario: SystemScenario, prefix: String) async throws -> IndexReuseFixture {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signIn(prefix, through: agent)
        try await agent.waitForOwning(account.key)
        let bob = try await scenario.peer("bob")
        try await bob.startCapture()
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
        let pair = HostPair(scenario: scenario, agent: agent)
        return IndexReuseFixture(
            scenario: scenario, account: account, bob: bob, room: room, pair: pair, storm: SendStorm(pair: pair, account: account, room: room))
    }

    /// Waits until nio decrypted every body of `bodies`, then reads what the counterparts saw.
    func collect(_ bodies: [String]) async throws -> IndexReuseOutcome {
        let user = account.user.userID.rawValue
        let expected = Set(bodies)
        try await eventually("nio decrypts every message", timeout: .seconds(300), interval: .milliseconds(500)) {
            Set(fromAccount(user)).isSuperset(of: expected)
        }
        let events = try await scenario.serverMessages(in: room, as: bob.account)
        let megolm = events.filter { (try? $0.decode(String.self, at: "sender")) == user }.compactMap(CipherCapture.megolmIndex(of:))
        return IndexReuseOutcome(
            decryptedBodies: fromAccount(user).filter(expected.contains).sorted(), megolm: megolm, olm: try await bob.capturedOlm(),
            handovers: await pair.handovers)
    }

    /// The bodies of the decrypted messages nio received from `user`, duplicates included.
    private func fromAccount(_ user: String) -> [String] {
        bob.peer.events(named: "room_message").compactMap { event in
            guard (try? event.data.decode(String.self, at: "sender")) == user, (try? event.data.decode(Bool.self, at: "decrypted")) == true else {
                return nil
            }
            return try? event.data.decode(String.self, at: "body")
        }
    }
}

/// What the counterparts saw of a storm.
private struct IndexReuseOutcome {
    /// The storm's bodies nio decrypted, duplicates included, sorted.
    let decryptedBodies: [String]
    /// The Megolm indices of the account's events at the server.
    let megolm: [MegolmUse]
    /// The Olm chain positions of the messages nio decrypted.
    let olm: [OlmUse]
    /// The handovers during the storm.
    let handovers: Int
}

/// A Megolm session and index, the pair that must never repeat.
private struct MegolmKey: Hashable {
    /// The session.
    let session: String
    /// The index.
    let index: UInt64
}
