import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

@MainActor
@Suite(.serialized, .scratchDirectory)
struct DirectoryJoinRuleIntegrationTests {
    /// Alice publishes a public room, and the proxy swallows every join, so the server never answers Bob's. The backend
    /// follows the join for its 10 s bound on the clock it was given, a clock that moves only by what its sleepers ask:
    /// the answer is queued, and the bound slept is exactly 10 s of that clock, none of the machine's.
    @Test func directoryJoinTheServerNeverAnswersIsQueuedAfterTheOutcomeWait() async throws {
        try await AppSurfaceScenario.with(user: "bob") { scenario in
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await PublishedRooms.publish(name: "Quiet Hall", rule: ["join_rule": "public"], by: alice, in: scenario)
            let clock = SteppedClock()
            let directory = scenario.surface.forms.timingJoins(on: clock).rooms(access: .member)
            let row = try await PublishedRooms.row(of: room, in: directory)
            _ = try await scenario.proxy.addRule(ProxyMatch(method: .post, path: "/join"), .blackHole)

            let answer = await directory.join(row)
            let slept = clock.slept

            #expect(row.joinAction == .join)
            #expect(answer == .queued)
            #expect(slept == .seconds(10))
        }
    }
}

/// The rooms, rows and reads of the directory join-rule tests.
enum PublishedRooms {
    /// Creates a room published in the directory with the `m.room.join_rules` content `rule`, version 10, as `creator`,
    /// named `name` made the scenario's own on its server (`ScenarioServer.name(_:)`): the directory of a shared server
    /// lists every tenant's public rooms, so only a name no other tenant uses finds this one.
    static func publish(name: String, rule: JSONValue, by creator: TestAccount, in scenario: AppSurfaceScenario) async throws -> PublishedRoom {
        let listed = scenario.server.name(name)
        let id = try await create(
            [
                "preset": "private_chat", "visibility": "public", "name": .string(listed), "room_version": "10",
                "initial_state": [["type": "m.room.join_rules", "state_key": "", "content": rule]],
            ], by: creator, in: scenario)
        return PublishedRoom(id: id, name: listed)
    }

    /// Creates a room from the `createRoom` body `body` as `creator`.
    static func create(_ body: JSONValue, by creator: TestAccount, in scenario: AppSurfaceScenario) async throws -> RoomId {
        let text = try await scenario.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// The row of `room` in the account's own directory, as the backend lists it for a search by the room's name, read
    /// once: tuwunel publishes a room created with `visibility: public` while it handles `createRoom`, before it answers,
    /// so a room the directory leaves out is a failure, not something to wait for. The search names the room because
    /// the first page of an unfiltered directory on a shared server is other tenants' rooms as often as not.
    static func row(of room: PublishedRoom, in directory: any RoomDirectorySearching) async throws -> RoomPreviewSummary {
        let answer = await directory.search(room.name, since: nil)
        guard case .page(let page) = answer else {
            throw PublishedRoomsError.directory("\(answer)")
        }
        guard let row = page.rooms.first(where: { $0.id == room.id }) else {
            throw PublishedRoomsError.notListed(room.id)
        }
        return row
    }

    /// The membership requests (`join` or `knock`) the server was sent since log position `mark`, in order.
    static func membershipRequests(since mark: Int, in scenario: AppSurfaceScenario) async throws -> [String] {
        try await scenario.proxy.log(since: mark).compactMap { entry in
            guard entry.method == "POST" else {
                return nil
            }
            if entry.path.contains("/knock/") {
                return "knock"
            }
            return entry.path.contains("/join/") || entry.path.hasSuffix("/join") ? "join" : nil
        }
    }

    /// The account's own membership of `room` in its store, read once: the join's answer came from the commit that
    /// showed the membership (`JoinWatch`), so the store already holds whatever the answer said.
    static func ownMembership(in room: RoomId, of scenario: AppSurfaceScenario) async throws -> Knowledge<OwnMembershipFact> {
        let facts = RoomFacts(account: scenario.user.userID)
        return try await scenario.surface.readers.read { snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }.value
    }

    /// The membership and reason of `user`'s member event in `room`, read from the server by `reader`; `none` when there
    /// is no such event.
    static func memberEvent(of user: UserId, in room: RoomId, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws -> MemberRead {
        let path = "/_matrix/client/v3/rooms/\(encoded(room.rawValue))/state/m.room.member/\(encoded(user.rawValue))"
        let response = try await scenario.server.request(RawAdminRequest(method: .get, path: path), as: reader)
        guard response.status == 200 else {
            return MemberRead(membership: "none", reason: nil)
        }
        let root = try response.document().root
        return MemberRead(membership: try root.decode(String.self, at: "membership"), reason: try root.decodeIfPresent(String.self, at: "reason"))
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// A room published in the directory, with the name it is listed under.
struct PublishedRoom: Sendable, Equatable {
    let id: RoomId
    /// Its name, which carries the scenario's tag on a shared server.
    let name: String
}

/// Why a directory row could not be had.
enum PublishedRoomsError: Error {
    /// The directory search did not answer a page.
    case directory(String)
    /// The first page does not list the room.
    case notListed(RoomId)
}

/// A member event as the server answers it.
struct MemberRead: Sendable, Equatable {
    let membership: String
    /// Its `reason`, when it has one.
    let reason: String?
}
