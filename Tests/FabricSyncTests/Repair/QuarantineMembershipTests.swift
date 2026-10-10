import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The own membership the quarantine write records (DC 6.9 "First membership", 9.1): a room the store never saw takes
/// the membership its section states, with its encryption still unknown; a room the store knows keeps its own.
@Suite(.serialized, .scratchDirectory)
struct QuarantineMembershipTests {
    /// C20: the first delta of a joined DM is quarantined; the room reads joined (so a send fetches its encryption
    /// state instead of failing as `notJoined`), its encryption reads `unknown`, never unencrypted, and the live end
    /// is sealed behind one quarantine gap. Before the fix the row took the unseen default `left`.
    @Test func quarantinedFirstJoinRecordsTheJoinItsSectionStates() async throws {
        // Arrange
        let room = try ServerRoom(tag: "qm", head: 3)
        let fixture = try await PaginationFixture.make(room)
        let roomID = room.room
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try Self.quarantined(try QuarantineFixture.joinedDelta(roomID))

        // Act
        _ = try await fixture.write { txn throws(StoreFailure) in try quarantine.write(delta, trace: .random(), in: &txn) }
        let membership = try await fixture.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: PaginationFixture.me).ownMembership(of: roomID, in: snapshot)
        }
        let encryption = try await fixture.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: PaginationFixture.me).encryption(of: roomID, in: snapshot)
        }
        let quarantined = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(roomID)) }
        let shape = try await fixture.shape()

        // Assert
        #expect(membership == .known(.joined))
        #expect(encryption == .unknown)
        guard case .quarantined(let record) = quarantined else {
            Issue.record("the room is not quarantined: \(quarantined)")
            return
        }
        #expect(record.deltas == 1)
        #expect(shape.gaps.count == 1)
    }

    /// A room the user left whose next `join` delta is quarantined stays `left` until one of its deltas applies: the
    /// failed delta's section alone never moves a known room's membership.
    @Test func quarantineOfAKnownRoomKeepsItsStoredMembership() async throws {
        // Arrange
        let room = try ServerRoom(tag: "qk", head: 3)
        let fixture = try await PaginationFixture.make(room)
        let roomID = room.room
        _ = try await fixture.write { txn throws(StoreFailure) in
            try RoomStateIngest(account: PaginationFixture.me).applyOwnMembership(.left, room: roomID, in: &txn)
        }
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try Self.quarantined(try QuarantineFixture.joinedDelta(roomID))

        // Act
        _ = try await fixture.write { txn throws(StoreFailure) in try quarantine.write(delta, trace: .random(), in: &txn) }
        let membership = try await fixture.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: PaginationFixture.me).ownMembership(of: roomID, in: snapshot)
        }

        // Assert
        #expect(membership == .known(.left))
    }

    /// `delta` quarantined by a test hook, from the stream between `t3` and `t4`.
    private static func quarantined(_ delta: RoomDelta) throws -> QuarantinedDelta {
        QuarantinedDelta(
            delta: delta, failure: .constraint(ConstraintName(kind: .storeInvariant, detail: "test hook")), raw: .plain(Array("{}".utf8)),
            stream: QuarantineStreamEdges(since: try SyncToken("t3"), nextBatch: try SyncToken("t4"), epoch: 1), batch: .incremental(.unobserved))
    }
}
