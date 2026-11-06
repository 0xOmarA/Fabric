import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// A room that stops allowing guests ends a guest's membership only through the server (ES 1.4.7, DC 9.10, EI T6):
/// `guest_access.md` says the server sets the guests' membership to `leave`, and tuwunel leaves the guest joined
/// instead (checked against tuwunel by `GuestServerInteropTests`, which the model follows), so Fabric never leaves on the
/// guest's behalf. The production runtime owns the guest against a `ServerModel` (`GuestWorld`); every read follows a
/// settle, and no clock moves.
@Suite(.serialized, .scratchDirectory)
struct GuestRoomAccessTests {
    /// Bob turns the room's guest access to `forbidden`: the guest's store records it and keeps the room joined, the server
    /// still lists the guest as joined, and the guest's device sends no leave and no member event. A leave the server
    /// then writes in the guest's name (as an operator's force-leave does) is stored as the guest's own leave with no
    /// leave of this device waiting in the room's lane: the facts the room's departure line reads as the room stopping
    /// guests (`RoomDepartures`, worded by `GuestWindowCompositionTests`).
    @Test func guestSendsNoMembershipWriteWhenTheRoomStopsAllowingGuests() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"])
        let launch = try await world.launch()
        let bobAccount = try world.model.registerUser("bob")
        let bob = try InProcessPeer(connection: world.server, account: bobAccount)
        let room = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
        await world.time.settle()
        try await launch.join(room)
        let start = world.server.exchanges.count
        let segment = GuestWorld.segment(room)

        // Act
        await world.act(as: bobAccount, .put, "/_matrix/client/v3/rooms/\(segment)/state/m.room.guest_access", body: ["guest_access": "forbidden"])
        let forbidden = try await Self.reading(of: room, own: world.guest.userId, in: launch)
        let serverMembership = world.model.membership(of: world.guest.userId, in: room)
        let membershipWrites = world.guestRequests(from: start).filter(Self.isOwnMembershipWrite).map(\.path)
        await world.act(as: world.guest, .post, "/_matrix/client/v3/rooms/\(segment)/leave")
        let ended = try await Self.reading(of: room, own: world.guest.userId, in: launch)
        await launch.quit()
        world.server.shutDown()

        // Assert
        #expect(forbidden == GuestRoomReading(ownMembership: OwnMembership.joined.rawValue, guestAccess: "forbidden", leaveSender: nil, waitingLeaves: 0))
        #expect(serverMembership == "join")
        #expect(membershipWrites == [])
        #expect(
            ended
                == GuestRoomReading(
                    ownMembership: OwnMembership.left.rawValue, guestAccess: "forbidden", leaveSender: world.guest.userId.rawValue, waitingLeaves: 0))
    }

    /// Whether `request` writes the guest's own membership: a join, leave or forget, or a member event.
    static func isOwnMembershipWrite(_ request: ServerRequest) -> Bool {
        let path = request.path
        return request.method != .get && (path.hasSuffix("/leave") || path.hasSuffix("/forget") || path.contains("/join") || path.contains("/state/m.room.member"))
    }

    /// What the guest's store holds of `room`.
    static func reading(of room: RoomId, own: UserId, in launch: GuestLaunch) async throws -> GuestRoomReading {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            let member = try snapshot.query(GuestStateQuery.event, Parameters(room.rawValue, "m.room.member", own.rawValue)).first
            let access = try snapshot.query(GuestStateQuery.event, Parameters(room.rawValue, "m.room.guest_access", "")).first
            let memberEvent = member.flatMap { try? JSONDocument.parse($0).root.value() }
            let accessEvent = access.flatMap { try? JSONDocument.parse($0).root.value() }
            let leaveSender = memberEvent?.field("content")?.field("membership") == .string("leave") ? memberEvent?.field("sender")?.textValue : nil
            return GuestRoomReading(
                ownMembership: try snapshot.query(GuestMembershipQuery.own, room.rawValue).first,
                guestAccess: accessEvent?.field("content")?.field("guest_access")?.textValue, leaveSender: leaveSender,
                waitingLeaves: try snapshot.query(GuestLaneQuery.waitingMembership, LaneKey.room(room).encoded).first ?? 0)
        }.value
    }
}

/// What the guest's store holds of a room.
struct GuestRoomReading: Sendable, Equatable {
    /// `room_meta.own_membership`.
    let ownMembership: Int64?
    /// The stored `m.room.guest_access`.
    let guestAccess: String?
    /// The sender of the guest's stored `leave`, when its member event is one.
    let leaveSender: String?
    /// The membership intents of this device still waiting in the room's lane.
    let waitingLeaves: Int64
}

/// A current state event's raw bytes in the guest's store.
private enum GuestStateQuery: StoreQuery {
    /// By room ID, type and state key.
    case event

    /// The room ID, the type and the state key.
    typealias Bindings = Parameters<String, String, String>
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.type = ?2 AND s.state_key = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's own membership in the guest's store.
private enum GuestMembershipQuery: StoreQuery {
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

/// The membership intents waiting on a lane of the guest's store.
private enum GuestLaneQuery: StoreQuery {
    /// The `sync.membership` intents pending, in flight or parked, by the lane's key.
    case waitingMembership

    /// The lane's key text.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL; states 1, 2 and 3 are pending, awaiting observation and parked.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE state IN (1, 2, 3) AND lane = ?1 AND kind = 'sync.membership'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
