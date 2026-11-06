import FabricAPI
import FabricCore
import FabricJSON
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// An owner change in the middle of a join too large for one transaction (BB 2.1, 2.2, 3.4, 3.5; DC 6.4, 20.3), on a
/// `HostPair`: the join's room carries more state than a room segment holds, so its batch is applied in state parts, and
/// the owner is cut after the first of them commits (`sync.afterStatePart`, the one sync-batch point an ordinary
/// delivery never reaches) and hands the account over there by a yield, a quit or a death. The old budget test launched
/// an app at some instant of a 40,000-member join and hoped it landed between two parts.
@Suite(.scratchDirectory)
struct SegmentedJoinHandoverSystemTests {
    /// How many other users Bob's crowded room holds besides him: enough that the join's state (their members, Bob's and
    /// the room's own state events) is more than the 100 events a room segment holds, so the join is applied in state
    /// parts (`SegmentBudget.standard`).
    static let crowd = 150

    /// The handover clause of the deleted `LargeCatchUpBudgetTests`: wherever a segmented join is cut after its first
    /// state part, and however the account changes hands there, the successor owns at exactly the next generation and
    /// holds every joined member of the room (the crowd, Bob and Alice) from the join's batch alone: Alice's device
    /// never read the room outside `/sync` (a part lost at the cut would leave a gap that a repair fills from the
    /// room's `/state`), and never had two `/sync`s in flight. The join is applied before its batch arrives
    /// (`join(_:through:of:)`), so no read of the room is one the scheduler chose.
    @Test(arguments: HandoverKind.allCases)
    func handoverAfterAStatePartOfAJoinLeavesTheSuccessorHoldingEveryMember(kind: HandoverKind) async throws {
        try await HostPair.with(named: "state-part-\(kind.rawValue)") { pair in
            // Arrange
            let owner = try await pair.owner(for: kind)
            let room = try await Self.crowdedRoom(inviting: pair)
            try await pair.settle()
            let joinOwner = owner.host

            // Act
            let cut = try await pair.cut(owner, at: Self.statePart, by: kind) {
                try await Self.join(room, through: joinOwner, of: pair)
            }
            let reading = try await cut.successor.host.probe("room", account: pair.alice.key, room: room)
            let joined = try reading.decode(Int64.self, at: "joined")
            let roomReads = pair.rig.server.exchanges(
                matching: RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/", caller: pair.aliceCaller)
            ).map(\.request.path)

            // Assert
            #expect(cut.boundary.point.name == Self.statePart)
            #expect(cut.successor.generation == owner.generation + 1)
            #expect(joined == Int64(Self.crowd + 2))
            #expect(roomReads.isEmpty)
            #expect(pair.peakSyncsInFlight == 1)
        }
    }

    /// Submits Alice's join of `room` to `owner` and has it applied locally before her `/sync` carries it: her
    /// `/sync`s are held while the command's `/join` is answered and its local apply commits (the rig settled, the
    /// parked long poll being a wait only the server ends), then let go, so the join's batch, cut at its first state
    /// part, arrives at a room already stored as joined. Unordered, a batch that won the race would find the room still
    /// stored as `invite` with no own member event in its room unit and read Alice's membership back first (DC 9.1,
    /// `SyncEngine.readBackMemberships`), a read of the room that only the scheduler decided.
    static func join(_ room: RoomId, through owner: RigHost, of pair: HostPair) async throws {
        pair.rig.model.holdSyncs(of: pair.alice.user)
        try await owner.command(
            "submit", ["account": .string(pair.alice.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await pair.rig.time.settle()
        pair.rig.model.releaseSyncs(of: pair.alice.user)
    }

    /// The crash point after a state part of a batch commits.
    static let statePart = "sync.afterStatePart"

    /// A plain room Bob makes, which `crowd` other users join, and to which he invites Alice.
    static func crowdedRoom(inviting pair: HostPair) async throws -> RoomId {
        let room = try await pair.bob.createRoom(encrypted: false)
        for index in 0..<crowd {
            let member = try InProcessPeer(connection: pair.rig.server, account: try pair.rig.model.registerUser("crowd\(index)"))
            try await pair.bob.invite(member.userId, to: room)
            try await member.join(room)
        }
        try await pair.bob.invite(pair.alice.user.userId, to: room)
        return room
    }
}
