import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Crypto state across handovers between an agent and an app `FabricHost` on one root (backbone 3.4, 3.5; EI 1.2;
/// C3, C14, C27): the new owner reads the Olm sessions the old one committed, with no cache to go stale and no restart.
@Suite(.serialized, .scratchDirectory)
struct HandoverCryptoSystemTests {
    /// BB-A7: Bob starts a new Megolm session, whose room key goes to Alice's device over the Olm session his first
    /// key opened, at one of the four moments around the agent's yield to a launched app (`KeyArrival`). The app, the
    /// next owner with no restart (exactly the next generation), decrypts the message sent under it once, and a second
    /// message of the same session too, from the inbound session whichever owner stored; Bob's device made one Olm
    /// session to Alice's and claimed one one-time key, and Alice's device claimed none.
    @Test(arguments: KeyArrival.allCases)
    func newOwnerDecryptsARotatedRoomKeyWhereverItArrivesAroundAYield(arrival: KeyArrival) async throws {
        try await HostPair.with(named: "rotated-key-\(arrival.rawValue)") { pair in
            // Arrange
            let rig = pair.rig
            let alice = pair.alice

            // Act
            let app: RigHost
            let rotated: Delivery
            switch arrival {
            case .beforeTheYield:
                rotated = try await pair.deliver("rotated")
                try await pair.settle()
                app = try await rig.launch(.app)
            case .inTheBatchBeingAppliedAtTheYield:
                let cut = try await pair.cut(Ownership(host: pair.agent, generation: pair.first), at: DeliveryPoint.afterParse.rawValue, by: .yield) {
                    try await pair.deliver("rotated")
                }
                app = cut.successor.host
                rotated = cut.made
            case .inARequestCancelledByTheYield:
                rig.model.holdSyncs(of: alice.user)
                await pair.bob.rotate(pair.direct)
                let encrypted = try await pair.bob.send(text: Delivery.directText("rotated"), in: pair.direct)
                let plain = try await pair.bob.send(text: Delivery.plainText("rotated"), in: pair.plain)
                rotated = Delivery(text: "rotated", encrypted: encrypted, plain: plain)
                app = try await rig.launch(.app)
                _ = try await app.waitForOwning(alice.key, after: pair.first)
                rig.model.releaseSyncs(of: alice.user)
            case .inTheNextOwnersFirstBatch:
                rig.model.holdSyncs(of: alice.user)
                app = try await rig.launch(.app)
                _ = try await app.waitForOwning(alice.key, after: pair.first)
                rig.model.releaseSyncs(of: alice.user)
                rotated = try await pair.deliver("rotated")
            }
            let generation = try await app.waitForOwning(alice.key, after: pair.first)
            try await pair.settle()
            let followUp = try await pair.bob.send(text: "same session", in: pair.direct)
            try await pair.settle()
            let states = try await app.eventStates([rotated.encrypted, followUp], account: alice.key)
            let counts = await pair.bob.counts

            // Assert
            #expect(generation == pair.first + 1)
            #expect(states.map(\.placements) == [1, 1])
            #expect(states.map(\.body) == [Delivery.directText("rotated"), "same session"])
            #expect(counts.olmSessionsCreated == 1)
            #expect(counts.oneTimeKeysClaimed == 1)
            #expect(pair.claims == 0)
        }
    }

    /// C14: the agent decrypts nio's first room key, which opens an inbound Olm session from nio's device; the app then
    /// takes over and sends an encrypted message, whose room key it shares with nio's device over that session (EI S10:
    /// the session that most recently decrypted), read from the store the agent wrote: the app claims no one-time key
    /// of nio's device, and nio decrypts the message.
    @Test(.timeLimit(.minutes(4)))
    func agentReceivedOlmSessionUsedByAppAfterHandover() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("inbound", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let opening = try await bob.sendText("from bob", to: room)
            try await scenario.waitForDecrypted(opening, in: room, account: account, through: agent)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            let mark = try await scenario.logMark()

            // Act
            try await app.submitText("from the app", to: room, account: account.key)
            let received = try await bob.waitForMessage(body: "from the app")
            let claims = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/keys/claim" }

            // Assert
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(try received.data.decode(String.self, at: "sender") == account.user.userID.rawValue)
            #expect(claims.isEmpty)
        }
    }
}

/// When Bob's rotated room key reaches Alice's device, relative to the agent's yield to an app.
enum KeyArrival: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent applied the batch and stored the key before the app was launched.
    case beforeTheYield
    /// The agent was parked in the batch carrying the key (just parsed) when the yield was asked for; it finishes the
    /// batch and then yields.
    case inTheBatchBeingAppliedAtTheYield
    /// The key and the message were waiting behind the agent's held long poll, which the yield cancels before any byte
    /// of it came; the app's first `/sync` from the same position brings them.
    case inARequestCancelledByTheYield
    /// The key arrived after the app owned, in the first batch its held `/sync` was let go with.
    case inTheNextOwnersFirstBatch

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

extension SystemScenario {
    /// Waits until `account`'s store, read through `host`, holds `event` placed in a main sequence with EI's decryption.
    func waitForDecrypted(_ event: EventId, in room: RoomId, account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(60)) async throws {
        try await eventually("\(event.rawValue) is decrypted", timeout: timeout, interval: .milliseconds(50)) {
            ((try? await host.eventStates([event], account: account.key)) ?? []).contains { $0.placements >= 1 && $0.body != nil }
        }
    }
}
