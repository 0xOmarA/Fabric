import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The sync engine against every face of the server (DC 6.10, BB 8.2, docs/TESTING.md rule 7): Alice's engine reaches
/// tuwunel through her tenant's proxy listener, which shows Fabric's requests the server as the case's `ServerFace`
/// makes it, while the test's own requests see tuwunel as it is. The listener runs on the virtual clock, so a parked
/// long poll ends only when the engine stops, and every wait is a commit of Alice's writer (`syncUntilCommitted`).
@Suite(.scratchDirectory)
struct StreamServerQuirkTests {
    /// The messages a batch carries beyond the live filter's timeline limit (`SyncFilterLimits.liveCount`, 20), so the
    /// stream's next batch is limited and the state before its timeline arrives as state, not as timeline events.
    private static let beyondTheLiveLimit = 25

    /// Three messages sent after the stream started are placed once each, in the order Alice sent them, after the
    /// opening message the first sync placed: whatever the face (a minimal answer and legacy `state` under
    /// `specMinimum`, lazily loaded members, every event twice with a timestamp ten years ahead, the room listed as an
    /// invite too and malformed items spliced in under `hostile`, shifted ages and timestamps under `skewedAge`), and
    /// the room stays joined (DC 6.4 section precedence, "events delivered twice" of DC 6.10).
    @Test(.tags(.serverQuirks), .engineGate(.shared), arguments: ServerFace.allCases)
    func streamedMessagesArePlacedOnceInTheOrderTheyWereSent(face: ServerFace) async throws {
        try await EngineFixture.with(proxyClock: .virtual, face: face) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Faces")
            let opening = try await fixture.send("opening", to: room)
            let owner = try await fixture.acquire()
            try await owner.syncUntilCommitted("the stream starts with the opening message placed") { snapshot throws(StoreFailure) in
                guard try EngineProbes.streaming(snapshot) else {
                    return false
                }
                return try EngineProbes.placed(opening, in: room, snapshot)
            }
            var sent: [EventId] = []
            for index in 0..<3 {
                sent.append(try await fixture.send("message \(index)", to: room))
            }
            let last = sent[2]

            // Act
            try await owner.syncUntilCommitted("the last of the three messages is placed") { snapshot throws(StoreFailure) in
                try EngineProbes.placed(last, in: room, snapshot)
            }
            let rows = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }
            let membership = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) }
            await owner.release()

            // Assert
            let main = StoredOrder(rows: rows, face: face).mainEvents
            let expected = [opening] + sent
            #expect(main.filter { id in expected.contains { $0.rawValue == id } } == expected.map(\.rawValue))
            #expect(Array(main.suffix(3)) == sent.map(\.rawValue))
            #expect(membership == OwnMembership.joined.rawValue)
        }
    }

    /// A room Alice creates while her stream runs has a complete member list (its creation reaches her in one delta
    /// that carries `m.room.create`, D24). Bob then joins while her engine is stopped and Alice sends more messages than
    /// the live timeline limit, so the next batch is limited and Bob's join reaches Alice only as state. As tuwunel
    /// sends it, and under every face that keeps member events, the list holds both and stays complete. Under
    /// `lazyEverywhere` Bob's member event is withheld while the batch's `m.joined_member_count` says 2, so the list
    /// holds Alice alone and is marked partial, which makes an encrypted send fetch the members first (DC 6.10's first
    /// row, DC 6.7).
    @Test(.tags(.serverQuirks), .engineGate(.shared), arguments: ServerFace.allCases)
    func silentJoinerBehindALimitedBatchIsListedOrTheListIsMarkedPartial(face: ServerFace) async throws {
        try await EngineFixture.with(proxyClock: .virtual, face: face) { fixture in
            // Arrange
            let owner = try await fixture.acquire()
            try await owner.syncUntilCommitted("the stream starts") { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let room = try await fixture.createRoom(name: "Joiners")
            let opening = try await fixture.send("opening", to: room)
            try await owner.syncUntilCommitted("the new room's opening message is placed") { snapshot throws(StoreFailure) in
                try EngineProbes.placed(opening, in: room, snapshot)
            }
            let before = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) }
            let bob = try await fixture.net.server.registerUser(prefix: "bob")
            try await fixture.invite(bob.userID, to: room)
            _ = try await fixture.net.server.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: bob
            ).requiring(status: 200..<300, path: "join")
            var last = opening
            for index in 0..<Self.beyondTheLiveLimit {
                last = try await fixture.send("after the join \(index)", to: room)
            }
            let newest = last

            // Act
            try await owner.syncUntilCommitted("the newest message after the join is placed") { snapshot throws(StoreFailure) in
                try EngineProbes.placed(newest, in: room, snapshot)
            }
            let joined = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.joinedMembers(of: room, snapshot) }
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) }
            await owner.release()

            // Assert
            let complete = String(MemberCoverage.complete.rawValue)
            #expect(Self.memberCoverage(before) == complete)
            switch face {
            case .lazyEverywhere:
                #expect(joined == 1)
                #expect(Self.memberCoverage(after) == String(MemberCoverage.partial.rawValue))
            case .asIs, .specMinimum, .hostile, .skewedAge:
                #expect(joined == 2)
                #expect(Self.memberCoverage(after) == complete)
            }
        }
    }

    /// The member half of `EngineProbes.coverage`'s `member|state`.
    private static func memberCoverage(_ coverage: String?) -> String? {
        coverage?.split(separator: "|").first.map(String.init)
    }
}
