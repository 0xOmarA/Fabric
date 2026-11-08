import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_tally` (agent access 7, 7.9, 4.10) through the production composition serving the fixture catalog: the
/// account-wide read model `FixtureRoomTally`, reached only through `AccountReads.read`, lists each room of alice's room
/// list the grant shows with the unread messages the list counts, and leaves out a room the grant hides (encrypted while
/// the client's "Include encrypted conversations" is off), as the grant's one resolver would answer it. The model's
/// leak probe and AA-G22's seeded fault come with AA-G22 (PLAN W12.7i).
@Suite(.scratchDirectory, .serialized)
struct FixtureTallyToolTests {
    /// After bob sends two messages to the plain room, the tally names exactly the world's rooms alice belongs to, and
    /// the plain room's two unread messages.
    @Test func tallyCountsTheUnreadOfEachRoomTheAccountSees() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            for number in 1...2 {
                try await kit.atServer {
                    try await kit.rig.post("Tally \(number)", to: kit.world.plainRoom, as: kit.world.bob, transaction: "tally-\(number)")
                }
            }

            // Act
            let tally = try await TalliedRooms.read(through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            let world = kit.world
            #expect(Set(tally.keys) == Set([world.plainRoom, world.separatedRoom] + world.scratchRooms))
            #expect(tally[world.plainRoom].flatMap { $0 } == 2)
        }
    }

    /// Once alice turns encryption on in a scratch room, a client allowed encrypted conversations still tallies it and
    /// a client without them does not; every other room is in both tallies.
    @Test func roomTheGrantHidesIsNotTallied() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let included = try await kit.client(.read)
            let excluded = try await kit.client(.read, encrypted: .excluded)
            let room = try kit.scratchRoom()
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/",
                        body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                    as: kit.world.alice.user
                ).requiring(status: 200..<300, path: "state")
            }

            // Act
            let all = try await TalliedRooms.read(through: included)
            let unencrypted = try await TalliedRooms.read(through: excluded)
            for client in [included, excluded] {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            let world = kit.world
            #expect(Set(all.keys) == Set([world.plainRoom, world.separatedRoom] + world.scratchRooms))
            #expect(Set(unencrypted.keys) == Set(all.keys).subtracting([room]))
        }
    }
}

/// What the generic tests need to call `fixture_tally` (agent access 17.4): it takes no arguments, and the default
/// oracle (no state-changing request) is what a read of conversations must show.
extension FixtureTallyToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("fixture_tally")
}

/// One `fixture_tally` answer: each room it named with its unread messages, `nil` while Fabric has not counted them.
enum TalliedRooms {
    /// Calls `fixture_tally` through `client`; a refused call fails the test with its leading code.
    static func read(through client: MCPClientPeer) async throws -> [RoomId: Int64?] {
        let answer = try await client.callTool("fixture_tally", arguments: [:])
        guard !ToolCallAnswer(answer).isError else {
            throw TalliedRoomsFailure.refused(ToolCallAnswer(answer).leadingCode)
        }
        var rooms: [RoomId: Int64?] = [:]
        for room in try answer.member("structured").member("conversations").elements() {
            rooms[try room.decode(RoomId.self, at: "conversation")] = try? room.decode(Int64.self, at: "unread")
        }
        return rooms
    }
}

/// Why a tally could not be read.
enum TalliedRoomsFailure: Error, Equatable {
    /// The call was refused with this code.
    case refused(String)
}
