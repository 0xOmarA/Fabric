import FabricAccount
import FabricCore
import FabricJSON
import FabricTestHarness

/// One witness per gate case (agent access 17.6), written once: what makes a gate's fact hold or fail for alice in a
/// room, acting as a counterpart (nio's bob raising and lowering the power a room asks for, inviting and kicking alice,
/// alice joining and leaving at the server), never through a Fabric host. A room witness acts in a room bob created,
/// where he holds every power and alice holds `SeparatedPowers.alice`; `.action`'s sides are classified per
/// `AccountAction` (`AccountActionWitness`), its false side needing the account or server its falsifier names. The kit
/// names only the catalog's descriptors (lint L34), so a gate case read from a `RoomGateDescriptor` is mapped to its
/// witness by the test that reads the catalog.
enum GateWitness: Sendable, Hashable, CustomStringConvertible {
    /// `AccountGate.action`.
    case action(AccountAction)
    /// `RoomGate.membership(allowed)`: alice moved to a membership in the set holds, to one outside it fails, each
    /// chosen by the set (`membership(holds:)`).
    case membership(Set<WitnessMembership>)
    /// `RoomGate.pendingInvite`: alice invited holds; alice joined fails.
    case pendingInvite
    /// `RoomGate.sendEvent(type)`: the type's level at or above alice's holds; above it fails.
    case sendEvent(String)
    /// `RoomGate.sendState(type)`, as `sendEvent`.
    case sendState(String)
    /// `RoomGate.power(action)` by the power-levels key the action reads (`invite`, `kick`, `ban`, `redact`): the
    /// key at alice's level holds; above it fails.
    case power(String)

    /// The level above alice's that makes a power fact fail.
    static let above: Int64 = SeparatedPowers.ban

    /// The membership alice is moved to so the witness's membership fact holds or fails: for `.membership(allowed)`,
    /// to hold, joined when the set allows it, else invited, else left; to fail, joined when the set lacks it, else
    /// left, else invited. `.pendingInvite` holds invited and fails joined. `nil` when no membership a witness reaches
    /// (joined, invited, left) is on that side, as for an empty set holding, and for every other case.
    func membership(holds: Bool) -> WitnessMembership? {
        switch self {
        case .membership(let allowed):
            holds ? [WitnessMembership.joined, .invited, .left].first { allowed.contains($0) } : [WitnessMembership.joined, .left, .invited].first { !allowed.contains($0) }
        case .pendingInvite:
            holds ? .invited : .joined
        case .action, .sendEvent, .sendState, .power:
            nil
        }
    }

    /// The witness's name in a test's report.
    var description: String {
        switch self {
        case .action(let action): "action(\(action))"
        case .membership(let allowed): "membership(\(allowed.map(\.rawValue).sorted().joined(separator: ",")))"
        case .pendingInvite: "pendingInvite"
        case .sendEvent(let type): "sendEvent(\(type))"
        case .sendState(let type): "sendState(\(type))"
        case .power(let key): "power(\(key))"
        }
    }

}

/// A membership a `RoomGate.membership` set may hold, named as the gate's own membership names it (its raw value), so
/// the test reading the catalog maps a declared set by name without naming the gate's type (lint L34).
enum WitnessMembership: String, Sendable, Hashable, CaseIterable {
    /// Joined.
    case joined
    /// Invited.
    case invited
    /// Knocked.
    case knocked
    /// Left or kicked.
    case left
    /// Banned.
    case banned
}

extension MCPScenario {
    /// A room bob creates at the server, at the separated room's levels, inviting alice, who joins; a witness then
    /// flips one of its facts without touching another case's room.
    func witnessRoom() async throws -> RoomId {
        let room = try await SeparatedPowers.room(on: rig, createdBy: world.bob, alice: world.alice.user, carol: world.carol)
        try await settle()
        return room
    }

    /// Makes `witness`'s fact hold (`holds`) or fail for alice in `room` at the server, then settles, so the owner has
    /// read the change before the next call. `.action` holds for alice's member account as it is; its false side
    /// throws `GateWitnessFailure.needsFalsifier`, naming what makes it false. A membership witness moves alice to the
    /// membership `GateWitness.membership(holds:)` chooses from wherever she stands.
    func make(_ witness: GateWitness, holds: Bool, in room: RoomId) async throws {
        switch witness {
        case .action(let action):
            guard !holds else {
                return
            }
            guard case .variesByAccount(let falsifier) = AccountActionWitness.of(action) else {
                throw GateWitnessFailure.noFalseState(action)
            }
            throw GateWitnessFailure.needsFalsifier(falsifier)
        case .membership, .pendingInvite:
            guard let target = witness.membership(holds: holds) else {
                throw GateWitnessFailure.noMembershipState(witness, holds: holds)
            }
            try await moveAlice(to: target, in: room)
        case .sendEvent(let type), .sendState(let type):
            try await setLevels(in: room) { levels in
                var events: JSONObject = [:]
                if case .object(let current) = levels["events"] {
                    events = current
                }
                events[JSONKey(type)] = .number(JSONNumber(holds ? SeparatedPowers.alice : GateWitness.above))
                levels["events"] = .object(events)
            }
        case .power(let key):
            try await setLevels(in: room) { levels in
                levels[JSONKey(key)] = .number(JSONNumber(holds ? SeparatedPowers.alice : GateWitness.above))
            }
        }
        try await settle()
    }

    /// Alice's membership of `room` at the server, as bob reads her member event.
    func aliceMembership(in room: RoomId) async throws -> WitnessMembership {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(world.alice.user.userID.rawValue)"
        let read = try await rig.tenant.request(RawAdminRequest(method: .get, path: path), as: world.bob).requiring(status: 200..<300, path: "m.room.member")
        let membership = try read.document().root.decode(String.self, at: "membership")
        switch membership {
        case "join": return .joined
        case "invite": return .invited
        case "leave": return .left
        case "ban": return .banned
        case "knock": return .knocked
        default: throw GateWitnessFailure.unreadableMembership(membership)
        }
    }

    /// Moves alice to `target` in `room` from wherever she stands: from joined, she leaves and bob invites her
    /// (invited) or bob kicks her (left); from invited, she joins or declines (left); from left, bob invites her and she
    /// joins when `target` is joined. bob acts through nio, alice at the server.
    private func moveAlice(to target: WitnessMembership, in room: RoomId) async throws {
        let current = try await aliceMembership(in: room)
        let rooms = "/_matrix/client/v3/rooms/\(room.rawValue)"
        let alice = world.alice.user
        let user: JSONObject = ["user_id": .string(alice.userID.rawValue)]
        switch (current, target) {
        case (.joined, .joined), (.invited, .invited), (.left, .left):
            return
        case (.joined, .invited):
            try await atServer(as: alice, .post, "\(rooms)/leave", [:])
            try await asBob("POST", "\(rooms)/invite", user)
        case (.joined, .left):
            try await asBob("POST", "\(rooms)/kick", user)
        case (.invited, .joined):
            try await atServer(as: alice, .post, "/_matrix/client/v3/join/\(room.rawValue)", [:])
        case (.invited, .left):
            try await atServer(as: alice, .post, "\(rooms)/leave", [:])
        case (.left, .invited):
            try await asBob("POST", "\(rooms)/invite", user)
        case (.left, .joined):
            try await asBob("POST", "\(rooms)/invite", user)
            try await atServer(as: alice, .post, "/_matrix/client/v3/join/\(room.rawValue)", [:])
        default:
            throw GateWitnessFailure.unreachableMembership(from: current, to: target)
        }
    }

    /// bob rewrites `room`'s power levels through nio at the server with `change`.
    private func setLevels(in room: RoomId, _ change: (inout JSONObject) -> Void) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.power_levels/"
        let read = try await rig.tenant.request(RawAdminRequest(method: .get, path: path), as: world.bob).requiring(status: 200..<300, path: "power_levels")
        guard case .object(var levels) = try read.document().root.value() else {
            throw GateWitnessFailure.unreadableLevels(room.rawValue)
        }
        change(&levels)
        try await asBob("PUT", path, levels)
    }

    /// One request bob sends through nio at the server, required to succeed.
    func asBob(_ method: String, _ path: String, _ body: JSONObject) async throws {
        let bob = try await nio(.bob)
        let answer = try await bob.peer.send("raw_request", ["method": .string(method), "path": .string(path), "body": .object(body)])
        let status = try answer.decode(Int.self, at: "status")
        guard (200..<300).contains(status) else {
            throw GateWitnessFailure.refused(path: path, status: status)
        }
    }

    /// One request at tuwunel as `account`, required to succeed.
    private func atServer(as account: TestAccount, _ method: HTTPMethod, _ path: String, _ body: JSONObject) async throws {
        _ = try await rig.tenant.request(RawAdminRequest(method: method, path: path, body: .object(body)), as: account).requiring(status: 200..<300, path: path)
    }
}

/// Why a witness could not flip its fact.
enum GateWitnessFailure: Error, Equatable {
    /// The action is universal: no false state exists.
    case noFalseState(AccountAction)
    /// The action's false side needs the account or the server rewrite named, which the scenario's world lacks.
    case needsFalsifier(ActionFalsifier)
    /// No membership a witness reaches is on that side of the membership fact (an empty set never holds).
    case noMembershipState(GateWitness, holds: Bool)
    /// Alice's membership is one no witness moves her from (banned, knocking) to the one asked for.
    case unreachableMembership(from: WitnessMembership, to: WitnessMembership)
    /// A gate's membership set names a membership no witness knows.
    case unknownMembership(String)
    /// Alice's member event names a membership the spec does not.
    case unreadableMembership(String)
    /// The room's power levels were not an object.
    case unreadableLevels(String)
    /// The server refused bob's change.
    case refused(path: String, status: Int)
}
