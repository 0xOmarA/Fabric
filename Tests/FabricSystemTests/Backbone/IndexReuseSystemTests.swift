import FabricCore
import FabricJSON
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// Megolm indices and Olm chains across owner changes at every point of the send pipeline (EI 1.19, 1.20; C8, C41;
/// BB 3.4, 3.5), on a `HostPair`: Alice's owner is parked at one crash point of a send's key share or its room event
/// while it sends into the encrypted chat, and the account is handed over there by a yield, a quit or a death. The
/// successor then sends twice more. What reached the server is read off the wire, independently of Fabric's code.
@Suite(.scratchDirectory)
struct IndexReuseSystemTests {
    /// C8 and C41: wherever in a send the owner is cut, and however the account changes hands there, no Megolm index
    /// and no Olm chain step ever carries two different ciphertexts; Bob's device opens each of Alice's three messages
    /// once, in order, with no replay and no failure (the cut message is sent once, by whichever owner finished it); the
    /// successor's sends continue the session the cut one used or start a new one shared over the stored Olm session,
    /// so Alice's device claimed no one-time key and never had two `/sync`s in flight.
    @Test(arguments: SendPoint.allCases, HandoverKind.allCases)
    func handoverAtEverySendPointNeverReusesAnIndexOrChain(point: SendPoint, kind: HandoverKind) async throws {
        try await HostPair.with(named: "send-\(point.rawValue)-\(kind.rawValue)") { pair in
            // Arrange
            let owner = try await pair.owner(for: kind)
            let texts = ["cut send", "first after", "second after"]

            // Act
            let cut = try await pair.cut(owner, at: point.rawValue, by: kind) {
                try await owner.host.submitText(texts[0], to: pair.direct, account: pair.alice.key)
            }
            for text in texts.dropFirst() {
                try await cut.successor.host.submitText(text, to: pair.direct, account: pair.alice.key)
                try await pair.settle()
            }
            _ = try await pair.bob.sync()
            let received = await pair.bob.messages(in: pair.direct).filter { $0.sender == pair.alice.user.userId.rawValue && $0.isEncrypted }
            let positions = CipherPositions(of: .bearer(pair.alice.user.accessToken), in: pair.rig.server.exchanges)
            let counts = await pair.bob.counts

            // Assert
            #expect(cut.boundary.point.name == point.rawValue)
            #expect(received.map(\.body) == texts)
            #expect(received.map(\.isDecrypted) == [true, true, true])
            #expect(counts.replays == 0)
            #expect(counts.decryptionFailures == 0)
            #expect(positions.megolm.count >= 3)
            #expect(positions.olm.count >= 2)
            #expect(positions.unreadable == 0)
            #expect(positions.reusedMegolm.isEmpty)
            #expect(positions.reusedOlm.isEmpty)
            #expect(pair.claims == 0)
            #expect(pair.peakSyncsInFlight == 1)
        }
    }

    /// The cases above name every crash point of a send: the owner's crash world, recorded while it sends its first
    /// message into the encrypted chat (sharing the room key over Olm), reaches the points of `SendPoint` and otherwise
    /// only the delivery points of the echo's batch and the store and shared-file commits every write passes, so a
    /// point added to the send pipeline fails here until it has its cases.
    @Test func everyPointASendReachesHasHandoverCases() async throws {
        try await HostPair.with(named: "send-points") { pair in
            // Arrange
            let reachedBefore = pair.agent.scope.boundaries.count

            // Act
            try await pair.agent.submitText("recorded", to: pair.direct, account: pair.alice.key)
            try await pair.settle()
            let reached = pair.agent.scope.boundaries.dropFirst(reachedBefore).map(\.point.name)
            let own = Set(reached.filter(PipelinePoints.isPipelinePoint)).subtracting(DeliveryPoint.allCases.map(\.rawValue))

            // Assert
            #expect(own == Set(SendPoint.allCases.map(\.rawValue)))
        }
    }
}

/// The crash points of an encrypted send, in the order the owner reaches them (EI 1.4, 1.19; DC 12.4).
enum SendPoint: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The room key's Olm message to Bob's device is encrypted and the Olm session's successor not yet committed.
    case afterOlmSuccessorBeforeCommit = "e2ee.afterOlmSuccessorBeforeCommit"
    /// The share is committed and its to-device `PUT` not yet sent.
    case afterShareCommitBeforePut = "e2ee.afterShareCommitBeforePut"
    /// The to-device `PUT` was answered and is not yet recorded.
    case afterToDevicePutBeforeRecord = "e2ee.afterToDevicePutBeforeRecord"
    /// The room event is encrypted and frozen, its `PUT` not yet sent.
    case afterFreezeBeforePut = "send.afterFreezeBeforePut"
    /// The room event's `PUT` was answered and is not yet recorded.
    case afterPutBeforeRecord = "send.afterPutBeforeRecord"

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

extension PeerMessage {
    /// Whether the event was encrypted, whether or not the peer opened it.
    var isEncrypted: Bool {
        if case .plaintext = outcome {
            return false
        }
        return true
    }

    /// Whether the peer opened the message.
    var isDecrypted: Bool {
        if case .decrypted = outcome {
            return true
        }
        return false
    }
}
