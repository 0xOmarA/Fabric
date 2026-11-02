import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricUI
import FabricWork
import Foundation

/// The server steps, store waits and server read-backs of the room administration capability tests (the AG:room-admin
/// group: join rules, room creation, spaces, addresses, permissions, the server ACL and the policy server).
///
/// The oracle of every test is tuwunel's own state, read with `GET /rooms/{roomId}/state/{eventType}/{stateKey}` (or
/// the directory endpoints) as a user, never through Fabric. Setting a room up goes straight to the server too, so the
/// code under test never prepares its own preconditions; what a backend decides from the room's stored state is put in
/// the room's creation (its initial state), which the room's first sync carries whole. Every wait is for a commit after
/// which the account's store holds what the step needs (`CommitWait`), or for a backend's own answer; none is on a
/// clock.
@MainActor
enum RoomAdminSteps {
    /// Creates a room from the `createRoom` body `body` as the scenario's user on the server, and returns once the
    /// account's store reads the room's permissions (its version, creators, power levels and the user's membership), so
    /// a backend that decides from the store sees the room as the server made it.
    static func roomHeld(_ body: JSONValue, in scenario: AppSurfaceScenario) async throws -> RoomId {
        let room = try await PublishedRooms.create(body, by: scenario.user, in: scenario)
        try await untilPermissionsRead(of: room, in: scenario)
        return room
    }

    /// Returns once Room Settings' backend reads `room`'s permissions from the store, read now and after each commit.
    static func untilPermissionsRead(of room: RoomId, in scenario: AppSurfaceScenario) async throws {
        let settings = scenario.surface.admin.roomSettings
        let read = await CommitWait.until(feed: scenario.surface.feed) { () async -> Bool? in
            guard case .read(.known) = await settings.permissions(of: room) else {
                return nil
            }
            return true
        }
        guard read != nil else {
            throw RoomAdminStepsError.stoppedWaiting("the permissions of \(room)")
        }
    }

    /// The newest event of `type` and `stateKey` in `room` the account's store holds (its event NID, which grows with
    /// each arrival), nil when it holds none: what a timeline brought, whether or not the room's state took it.
    static func newestEvent(_ type: String, stateKey: String = "", of room: RoomId, in scenario: AppSurfaceScenario) async throws -> Int64? {
        try await scenario.surface.readers.read { snapshot throws(StoreFailure) in
            try Self.newest(type, stateKey: stateKey, of: room, in: snapshot)
        }.value
    }

    /// Returns once the account's store holds an event of `type` and `stateKey` in `room` newer than `previous` (nil:
    /// any): sync's echo of a write the server took, whatever content it carries, so a write of the wrong content ends
    /// the wait as surely as the right one does. The wait is on the event's arrival, not on the room's state: a server
    /// that computes `state_after` from a state older than the timeline it sends (seen from tuwunel 1.9.3 under load)
    /// still sends the event, but the state may never take it.
    static func untilArrived(_ type: String, stateKey: String = "", of room: RoomId, after previous: Int64?, in scenario: AppSurfaceScenario)
        async throws
    {
        try await UpgradeSteps.untilStored(scenario, "a new \(type) event of \(room)") { snapshot throws(StoreFailure) in
            guard let newest = try Self.newest(type, stateKey: stateKey, of: room, in: snapshot), newest > (previous ?? 0) else {
                return nil
            }
            return true
        }
    }

    /// The newest event NID of `type` and `stateKey` in `room` in a snapshot.
    nonisolated private static func newest(_ type: String, stateKey: String, of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Int64?
    {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        return try snapshot.query(NewestEventProbe.byKey, Parameters(nid, type, stateKey)).first
    }

    /// The server's state content of `room` at `type` and `stateKey`, as `reader` reads it; nil when the server answers
    /// 404 (it holds no such event).
    static func serverState(
        _ type: String, stateKey: String = "", of room: RoomId, readBy reader: TestAccount, in scenario: AppSurfaceScenario
    ) async throws -> JSONObject? {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/state/\(type)/\(PublishedRooms.encoded(stateKey))"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader)
        guard response.status != 404 else {
            return nil
        }
        let root = try response.requiring(status: 200..<300, path: type).document().root
        guard case .object(let content) = try root.value() else {
            throw RoomAdminStepsError.notAnObject(type)
        }
        return content
    }

    /// The response of a `GET` of `path` (`/_matrix/client/v3/...`) as `reader`: its status and, for a 2xx answer, its
    /// object.
    static func serverRead(_ path: String, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws -> ServerRead {
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader)
        guard (200..<300).contains(response.status) else {
            return ServerRead(status: response.status, content: nil)
        }
        guard case .object(let content) = try response.document().root.value() else {
            throw RoomAdminStepsError.notAnObject(path)
        }
        return ServerRead(status: response.status, content: content)
    }

    /// Puts `content` at `type` and `stateKey` of `room` on the server as `writer`, not through the app.
    static func putState(
        _ type: String, stateKey: String = "", of room: RoomId, content: JSONValue, as writer: TestAccount, in scenario: AppSurfaceScenario
    ) async throws {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/state/\(type)/\(PublishedRooms.encoded(stateKey))"
        _ = try await scenario.instance.request(RawAdminRequest(method: .put, path: path, body: content), as: writer)
            .requiring(status: 200..<300, path: type)
    }

    /// The account's server facts once the store holds facts `accept` takes, read now and after each commit: the
    /// owner records them when it starts (`ServerFactsLoop`), after the sign-in.
    static func untilServerFacts(in scenario: AppSurfaceScenario, _ accept: @escaping @Sendable (ServerFactValues) -> Bool) async throws
        -> ServerFactValues
    {
        let readers = scenario.surface.readers
        let found = await CommitWait.until(feed: scenario.surface.feed) { () async -> ServerFactValues? in
            guard let stored = try? await readers.read({ snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }).value,
                accept(stored.values)
            else {
                return nil
            }
            return stored.values
        }
        guard let found else {
            throw RoomAdminStepsError.stoppedWaiting("the server facts")
        }
        return found
    }

    /// Whether `values` hold the server's capabilities, which New Room's version choice reads.
    nonisolated static func capabilitiesRead(_ values: ServerFactValues) -> Bool {
        if case .known = values.capabilities {
            return true
        }
        return false
    }

    /// How the change `outcome` queued ended at the server, through Room Settings' own follower; `nil` when nothing
    /// was queued, so a refused or failed step ends the test's wait at once.
    static func end(of outcome: AdminEditOutcome, in scenario: AppSurfaceScenario) async -> CommandEnd? {
        guard case .queued(let change) = outcome else {
            return nil
        }
        return await scenario.surface.admin.roomSettings.follow(change)
    }

    /// `value` with every object's members in key order, so two objects that hold the same members compare equal
    /// whichever order the server wrote them in.
    nonisolated static func sorted(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object): .object(sortedMembers(object))
        case .array(let elements): .array(elements.map(sorted))
        case .null, .bool, .number, .string: value
        }
    }

    /// `object` with its members, and theirs, in key order.
    nonisolated static func sortedMembers(_ object: JSONObject) -> JSONObject {
        JSONObject(members: object.members.sorted { $0.key.rawValue < $1.key.rawValue }.map { JSONObject.Member(key: $0.key, value: sorted($0.value)) })
    }

    /// The object member `key` of `object`; an empty object when it is absent or not an object.
    nonisolated static func object(_ key: JSONKey, of object: JSONObject?) -> JSONObject {
        guard case .object(let member)? = object?[key] else {
            return JSONObject()
        }
        return member
    }
}

/// A server answer to a read: its status and, for a 2xx, its object.
struct ServerRead: Sendable, Equatable {
    /// The HTTP status.
    let status: Int
    /// The object a 2xx answer carried.
    let content: JSONObject?
}

/// The newest stored event of one type and state key in a room.
private enum NewestEventProbe: StoreQuery {
    /// By room, type and state key.
    case byKey

    /// The room, the type and the state key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The event NID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event WHERE room_nid = ? AND type = ? AND state_key = ? ORDER BY event_nid DESC LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Why a room administration step could not be taken.
enum RoomAdminStepsError: Error {
    /// A server read answered something other than an object.
    case notAnObject(String)
    /// The wait ended (its task cancelled or the feed closed) before it found what it waited for.
    case stoppedWaiting(String)
}
