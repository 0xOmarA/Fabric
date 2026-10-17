import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// `DirectRooms.existing` over a lazily loaded direct chat (DC 9.5; spec "Lazy-loading room members"; the fault-matrix
/// sweep's `lazy-everywhere`, PLAN W13.1): the server sent no member event of the other user, only its summary.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct LazyDirectRoomLookupTests {
    /// The direct chat's summary names Bob as its one hero and counts two joined members, and no member event of Bob
    /// was sent: opening a chat with Bob finds this room instead of creating a second one.
    @Test func lazilyLoadedDirectChatIsFoundFromTheServersSummary() async throws {
        // Arrange
        let local = try await Self.synced(joined: 2)

        // Act
        let found = try await local.read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: Self.bob, account: LocalEngine.me, presence: .joinedOrInvited, in: snapshot)
        }

        // Assert
        #expect(found == .existing(try RoomId(Self.room)))
    }

    /// The same chat whose summary counts three joined members is shared with someone besides Bob: no direct chat
    /// with Bob alone exists.
    @Test func lazilyLoadedRoomWithAThirdMemberIsNoDirectChat() async throws {
        // Arrange
        let local = try await Self.synced(joined: 3)

        // Act
        let found = try await local.read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: Self.bob, account: LocalEngine.me, presence: .joinedOrInvited, in: snapshot)
        }

        // Assert
        #expect(found == .none)
    }

    /// The direct room.
    private static let room = "!lazy-dm:example.org"
    /// The other user.
    private static let bob = try! UserId("@bob:example.org")

    /// An engine that applied one response: the room, marked direct with Bob in `m.direct`, with the user's own join
    /// but no member event of Bob, and a summary naming Bob as its hero with `joined` joined members.
    private static func synced(joined: Int) async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state = SyntheticSync.baseState(room: room, creator: bob.rawValue, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)]
        let summary = #""summary":{"m.heroes":["\#(bob.rawValue)"],"m.joined_member_count":\#(joined),"m.invited_member_count":0},"#
        let joinedRoom = #""\#(room)":{\#(summary)"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(SyntheticSync.message("$hello", sender: me, body: "hello"))],"limited":false,"prev_batch":"p"}}"#
        let direct = #"{"type":"m.direct","content":{"\#(bob.rawValue)":["\#(room)"]}}"#
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joinedRoom], accountData: [direct])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync { snapshot throws(StoreFailure) in
            guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
                return false
            }
            return token.rawValue == "s1"
        }
        return local
    }
}
