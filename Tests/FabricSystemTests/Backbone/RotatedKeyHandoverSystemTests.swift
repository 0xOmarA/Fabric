import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// A rotated room key across a yield (BB 3.4; EI 1.2; BB-A7, C3, C27), on a `HostPair`: the room key arrives over the
/// Olm session Bob's first key opened, at each moment around the agent's yield to an app in turn, and the app, the next
/// owner, reads the inbound session from the store with no cache to go stale and no restart. The timed variant launched
/// and quit an app a hundred times while a random pause raced nio's sends; each of its interleavings is one case here.
@Suite(.scratchDirectory)
struct RotatedKeyHandoverSystemTests {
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
