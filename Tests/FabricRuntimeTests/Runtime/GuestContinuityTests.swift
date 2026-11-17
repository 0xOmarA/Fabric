import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// A guest's continuity loss (DC 6.8, 9.10): `/joined_rooms` is not on a guest's list, so each room the new skeleton
/// leaves out is settled from the guest's own member state. A guest owned by the production app runtime (`GuestWorld`)
/// joined three of Bob's rooms; the server is then made to forget the guest's position (three continuations answered
/// 400 `M_UNKNOWN_POS`, the engine's limit for a continuity loss) and to leave the three rooms out of every later
/// `/sync`. The clock moves only to the engine's next backoff deadline between the refusals.
@Suite(.scratchDirectory)
struct GuestContinuityTests {
    /// Bob removed the guest from one room without any `/sync` telling it (its `leave` section is left out too): its
    /// member read answers `leave` and the room becomes left. The guest is still joined to another room the skeleton
    /// left out (its member read answers `join`): it stays joined. The member read of the third answers 500 twice: the
    /// room stays joined, and the check of its membership the failure queued (`sync.verifyOwnMembership`) asks again at
    /// once and then after its 2 s pause, when the server answers `join`; nothing asks it before the pause ends. So the
    /// guest's device sent one `GET /rooms/{roomId}/state/m.room.member/{userId}` per absent room, the failing room's
    /// two more at the check's pace, and no `/joined_rooms`, and every request is on the spec's guest list for v1.19.
    @Test func aGuestsContinuityLossSettlesEveryAbsentRoomFromItsOwnMemberState() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [.plain, .plain, .plain])
        let world = chat.world
        let (removed, cut, failing) = (chat.rooms[0], chat.rooms[1], chat.rooms[2])
        _ = try await chat.bob.send(text: "before the removal", in: cut)
        await world.settle()
        GuestContinuitySteps.hide([removed], from: ["leave", "invite"], on: world.server)
        await world.act(
            as: chat.bobAccount, .post, "/_matrix/client/v3/rooms/\(GuestWorld.segment(removed))/kick",
            body: ["user_id": .string(world.guest.userId.rawValue)])
        GuestContinuitySteps.hide([removed, cut, failing], from: ["join", "invite", "leave", "knock"], on: world.server)
        for _ in 0..<GuestContinuitySteps.positionRefusals {
            world.server.enqueue(.response(.matrixError(status: 400, errcode: "M_UNKNOWN_POS", message: "Unknown position")), for: RequestPattern.sync)
        }
        for _ in 0..<2 {
            world.server.enqueue(
                .response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "injected")), for: GuestContinuitySteps.memberRead(of: world, in: failing))
        }
        let start = world.server.exchanges.count

        // Act
        _ = try await chat.bob.send(text: "wake", in: cut)
        try await GuestContinuitySteps.untilSkeleton(of: world, from: start)
        await world.settle()
        let failingReads = GuestContinuitySteps.memberReadPath(of: world, in: failing)
        let readsBeforeThePause = world.guestRequests(from: start).filter { $0.method == .get && $0.path == failingReads }.count
        await world.advance(by: RetryPolicy.backoff(profile: .mustSucceed, attempt: .first, jitter: .none) - .nanoseconds(1))
        let readsJustBeforeItEnds = world.guestRequests(from: start).filter { $0.method == .get && $0.path == failingReads }.count
        await world.advance(by: .nanoseconds(1))
        await world.settle()
        let held = try await GuestContinuitySteps.joinedOrInvited([removed, cut, failing], in: chat.launch)
        let requests = world.guestRequests(from: start)
        await chat.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(held == [cut, failing])
        #expect(readsBeforeThePause == 2)
        #expect(readsJustBeforeItEnds == 2)
        #expect(requests.filter { $0.method == .get && $0.path.contains("/state/m.room.member/") }.map(\.path).sorted()
            == [removed, cut, failing, failing, failing].map { GuestContinuitySteps.memberReadPath(of: world, in: $0) }.sorted())
        #expect(requests.filter { $0.path.hasSuffix("/joined_rooms") } == [])
        #expect(unlisted == [])
    }
}

/// The steps of the continuity test.
enum GuestContinuitySteps {
    /// The refusals of the stored position that make a continuity loss (`FailurePolicy`'s limit).
    static let positionRefusals = 3

    /// Leaves `rooms` out of the named sections of every later `/sync` answer.
    static func hide(_ rooms: [RoomId], from sections: [String], on server: MemoryHomeserver) {
        for room in rooms {
            for section in sections {
                server.shape(RequestPattern.sync, .removing(JSONPath(.key("rooms"), .key(section), .key(room.rawValue))))
            }
        }
    }

    /// The guest's read of its own member event in `room`.
    static func memberRead(of world: GuestWorld, in room: RoomId) -> RequestPattern {
        RequestPattern(.get, memberReadPath(of: world, in: room))
    }

    /// The path of the guest's read of its own member event in `room`, as on the wire.
    static func memberReadPath(of world: GuestWorld, in room: RoomId) -> String {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let user = world.guest.userId.rawValue.addingPercentEncoding(withAllowedCharacters: unreserved) ?? world.guest.userId.rawValue
        return "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/state/m.room.member/\(user)"
    }

    /// Settles, then moves the clock by the sync engine's backoff after each refused position but the last, exactly as
    /// `FailurePolicy` sets it under the world's jitter-free backoff (`RetryProfile.userVisible`, attempts 1 and 2): the
    /// third refusal is the continuity loss, after which the guest's device sends the new skeleton `/sync` at once.
    static func untilSkeleton(of world: GuestWorld, from start: Int) async throws {
        await world.settle()
        var attempt = RetryAttempt.first
        for _ in 1..<positionRefusals {
            await world.advance(by: RetryPolicy.backoff(profile: .userVisible, attempt: attempt, jitter: .none))
            attempt = attempt.next
        }
    }

    /// Those of `rooms` the guest's store holds as joined or invited, in the given order.
    static func joinedOrInvited(_ rooms: [RoomId], in launch: GuestLaunch) async throws -> [RoomId] {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            var held: [RoomId] = []
            for room in rooms {
                let own = try snapshot.query(GuestOwnMembershipQuery.own, room.rawValue).first
                if own == OwnMembership.joined.rawValue || own == OwnMembership.invited.rawValue {
                    held.append(room)
                }
            }
            return held
        }.value
    }
}

/// A room's own membership in a store.
private enum GuestOwnMembershipQuery: StoreQuery {
    /// `room_meta.own_membership`, by room ID.
    case own

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
