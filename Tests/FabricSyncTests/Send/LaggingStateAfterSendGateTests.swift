import FabricCore
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// A send's prerequisites in a room whose `state_after` lagged its own timeline (DC 6.10, 12.4): the room awaits a state
/// refresh, and an encrypted send waits for it instead of reading the members itself. A member read there would complete
/// the list, leave the recipients unknown (the refresh decides them) and plan the next read at once, a request loop until
/// the refresh lands, and the history visibility it cannot correct would decide who gets the key.
@Suite(.scratchDirectory)
struct LaggingStateAfterSendGateTests {
    /// An encrypted room with a complete member list: the send is ready. After a delta whose timeline changes the
    /// history visibility and whose block lacks the change, both forms of the gate (the step's transaction and the
    /// readiness wait's snapshot) wait for the complete membership, with no member read; once a snapshot fetched after
    /// that delta lands, the send is ready again.
    @Test func anEncryptedSendWaitsForTheStateRefreshInsteadOfReadingTheMembers() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!lagging:example.org")
        try await harness.join(room, state: try RoomEvents.baseRoom(in: room, encryption: true))
        let gate = SendGate(context: harness.context)
        let payload = SendRoomEventPayload(
            room: room, lane: .room, transaction: .generate(), eventType: try EventType("m.room.message"), target: .none, media: .none, stage: .fresh)
        let before = try await harness.write { txn throws(StoreFailure) in try gate.evaluate(payload, in: txn) }
        let changed = try RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":"joined"}"#, id: "$visibilityChanged", in: room)
        let lagging = try RoomEvents.join(RoomEvents.after([]), timeline: [changed], in: room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: SendHarness.me).apply(lagging, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }

        // Act
        let written = try await harness.write { txn throws(StoreFailure) in try gate.evaluate(payload, in: txn) }
        let read = try await harness.read { snapshot throws(StoreFailure) in try gate.evaluate(payload, in: snapshot) }
        let refreshed = try RoomEvents.baseRoom(in: room, encryption: true).filter { $0.eventIdText != "$visibility" } + [changed]
        try await harness.write { txn throws(StoreFailure) in
            let ingest = RoomStateIngest(account: SendHarness.me)
            let issuedAt = try PendingCommit.read(in: txn)
            let first = try ingest.applySnapshotChunk(refreshed, room: room, issuedAt: issuedAt, position: .first, in: &txn)
            _ = try ingest.finishSnapshot(room: room, firstChunkCommit: first.commit, issuedAt: issuedAt, in: &txn)
        }
        let after = try await harness.write { txn throws(StoreFailure) in try gate.evaluate(payload, in: txn) }

        // Assert
        #expect(before == .ready(.encrypted))
        #expect(written == .wait(.completeMembership))
        #expect(read == .wait(.completeMembership))
        #expect(after == .ready(.encrypted))
    }
}
