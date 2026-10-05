import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Law 11 for a repair's `applyState` (DC 6.9, 17; attack R1-P6): the projection pass of one snapshot chunk
/// costs what the chunk changed, never what the room holds. The work is counted in SQLite virtual-machine
/// steps (`WriteTransaction.projectionSteps`), not timed, so the check is exact in every build: a projection
/// that reads the whole room (a full recompute of member names, a scan for the commit's member rows, a count
/// of every member) visits more rows in the larger room and fails it.
@Suite(.serialized, .scratchDirectory)
struct SnapshotChunkWorkTests {
    /// The same chunk (new members, renames, a name collision and a departure) applied to rooms of 1,000 and
    /// 20,000 members runs exactly as many projection steps in both, and both rooms' summaries and member
    /// names equal a rebuild afterwards.
    @Test func snapshotChunkProjectionWorkIsEqualInRoomsOfOneThousandAndTwentyThousandMembers() async throws {
        // Arrange
        let small = try await SnapshotChunkRoom.make(members: 1_000)
        let large = try await SnapshotChunkRoom.make(members: 20_000)

        // Act
        let smallSteps = try await small.projectionSteps(applying: SnapshotChunkRoom.chunk(small.room))
        let largeSteps = try await large.projectionSteps(applying: SnapshotChunkRoom.chunk(large.room))
        let smallAudit = try await small.summaryAudit()
        let largeAudit = try await large.summaryAudit()

        // Assert
        #expect(smallSteps > 0)
        #expect(largeSteps == smallSteps, "1,000 members: \(smallSteps) steps; 20,000 members: \(largeSteps) steps")
        #expect(smallAudit.isEmpty, "\(smallAudit)")
        #expect(largeAudit.isEmpty, "\(largeAudit)")
    }
}

/// A store whose room holds a complete snapshot of `members` joined members, with DC's projections registered.
struct SnapshotChunkRoom {
    /// The room's script.
    let room: ServerRoom
    /// The store.
    let fixture: PaginationFixture
    /// The projections, registered as in the app.
    let projections: [any Projection]

    /// Events per transaction while the room is filled.
    static let fillChunk = 2_000

    /// A room filled with `members` members, one snapshot chunk of `fillChunk` events per transaction.
    static func make(members: Int) async throws -> SnapshotChunkRoom {
        let room = try ServerRoom(tag: "big", head: 11)
        let me = PaginationFixture.me
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: NoDecryptedPayloads()),
            RoomSummary(ownUser: me, plaintext: NoDecryptedPayloads(), previewWords: words),
            UnreadCounts(account: me, plaintext: NoDecryptedPayloads()), RoomListOrder(), SpaceGraph(),
        ]
        let fixture = try await PaginationFixture.make(room, projections: projections)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        let filled = SnapshotChunkRoom(room: room, fixture: fixture, projections: projections)
        let events = try decoded(ScriptedState.room(room, members: members, name: "Large"), room: room)
        for start in stride(from: 0, to: events.count, by: fillChunk) {
            let chunk = Array(events[start..<min(start + fillChunk, events.count)])
            _ = try await filled.apply(chunk, position: start == 0 ? .first : .subsequent)
        }
        return filled
    }

    /// The member events of the measured chunk: 50 new members, 10 renames, a new member taking an existing
    /// member's name, and a departure; every user named exists in both room sizes.
    static func chunk(_ room: ServerRoom) throws -> [Decoded<TimelineEvent>] {
        let joins = (0..<50).map { member(room, user: "@chunk\($0):server.example", membership: "join", name: "Chunk \($0)") }
        let renames = (0..<10).map { member(room, user: "@u\($0):server.example", membership: "join", name: "Renamed \($0)") }
        let collision = member(room, user: "@twin:server.example", membership: "join", name: "User 500")
        let departure = member(room, user: "@u20:server.example", membership: "leave", name: "User 20")
        return try decoded(joins + renames + [collision, departure], room: room)
    }

    /// Applies `events` as a later snapshot chunk and returns the steps its projection pass ran.
    func projectionSteps(applying events: [Decoded<TimelineEvent>]) async throws -> Int64 {
        try await apply(events, position: .subsequent)
    }

    /// The mismatches the projection audit finds in the room's summary and member names.
    func summaryAudit() async throws -> [ProjectionMismatch] {
        let audit = ProjectionAudit(registry: try ProjectionRegistry(projections), readers: fixture.readers)
        return try await audit.audit([.room(room.room)]).mismatches.filter { $0.projection == RoomSummary.name }
    }

    /// Applies `events` as one snapshot chunk, runs the projections in the same transaction and returns the
    /// steps they ran.
    private func apply(_ events: [Decoded<TimelineEvent>], position: SnapshotChunkPosition) async throws -> Int64 {
        let roomId = room.room
        let issuedAt = try await fixture.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
        let ingest = RoomStateIngest(account: PaginationFixture.me)
        return try await fixture.write { txn throws(StoreFailure) in
            _ = try ingest.applySnapshotChunk(events, room: roomId, issuedAt: issuedAt, position: position, in: &txn)
            try txn.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            return txn.projectionSteps
        }
    }

    /// One member event of `user`.
    private static func member(_ room: ServerRoom, user: String, membership: String, name: String) -> JSONValue {
        [
            "event_id": .string("$\(room.tag)c\(user)\(membership)"), "room_id": .string(room.room.rawValue), "sender": .string(user),
            "type": "m.room.member", "state_key": .string(user), "origin_server_ts": 1_700_000_000_003,
            "content": ["membership": .string(membership), "displayname": .string(name)],
        ]
    }

    /// Events as the spill reader decodes them.
    private static func decoded(_ values: [JSONValue], room: ServerRoom) throws -> [Decoded<TimelineEvent>] {
        try values.map { value in TimelineEvent.decode(try JSONDocument.parse(value.encoded()).root, room: .container(room.room)) }
    }
}
