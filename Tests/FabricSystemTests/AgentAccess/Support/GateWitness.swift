import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricTestHarness

/// One witness per gate case (agent access 17.6), written once: what makes a gate's fact hold or fail for alice in a
/// room, acting as a counterpart (nio's bob raising and lowering the power a room asks for, inviting alice, alice
/// answering at the server), never through a Fabric host. A room witness acts in a room bob created, where he holds
/// every power and alice holds `SeparatedPowers.alice`; `.action`'s sides are classified per `AccountAction`
/// (`AccountActionWitness`), its false side needing the account or server its falsifier names.
enum GateWitness: Sendable, Hashable, CustomStringConvertible {
    /// `AccountGate.action`.
    case action(AccountAction)
    /// `RoomGate.membership([.invited])`: alice invited holds (she leaves first when in the room); alice joined fails.
    case invitedMembership
    /// `RoomGate.pendingInvite`: alice invited holds; alice joined fails.
    case pendingInvite
    /// `RoomGate.sendEvent(type)`: the type's level at or above alice's holds; above it fails.
    case sendEvent(String)
    /// `RoomGate.sendState(type)`, as `sendEvent`.
    case sendState(String)
    /// `RoomGate.power(action)`: the action's key (`invite`, `kick`, `ban`, `redact`) at alice's level holds; above
    /// it fails.
    case power(PowerAction)

    /// The witness of a room gate case.
    static func of(_ gate: RoomGate) -> GateWitness {
        switch gate {
        case .membership: .invitedMembership
        case .pendingInvite: .pendingInvite
        case .sendEvent(let type): .sendEvent(type.rawValue)
        case .sendState(let type): .sendState(type.rawValue)
        case .power(let action): .power(action)
        }
    }

    /// The witness of an account gate case.
    static func of(_ gate: AccountGate) -> GateWitness {
        switch gate {
        case .action(let action): .action(action)
        }
    }

    /// The level above alice's that makes a power fact fail.
    static let above: Int64 = SeparatedPowers.ban

    /// The witness's name in a test's report.
    var description: String {
        switch self {
        case .action(let action): "action(\(action))"
        case .invitedMembership: "membership(invited)"
        case .pendingInvite: "pendingInvite"
        case .sendEvent(let type): "sendEvent(\(type))"
        case .sendState(let type): "sendState(\(type))"
        case .power(let action): "power(\(action))"
        }
    }
}

extension MCPScenario {
    /// A room bob creates at the server, at the separated room's levels, inviting alice, who joins unless `joined` is
    /// false; a witness then flips one of its facts without touching another case's room.
    func witnessRoom(joined: Bool = true) async throws -> RoomId {
        let room = try await SeparatedPowers.room(on: rig, createdBy: world.bob, alice: world.alice.user, carol: world.carol, aliceJoins: joined)
        try await settle()
        return room
    }

    /// Makes `witness`'s fact hold (`holds`) or fail for alice in `room` at the server, then settles, so the owner has
    /// read the change before the next call. `.action` holds for alice's member account as it is; its false side
    /// throws `GateWitnessFailure.needsFalsifier`, naming what makes it false.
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
        case .invitedMembership, .pendingInvite:
            if holds {
                _ = try await rig.tenant.request(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: world.alice.user)
                try await atServer(as: world.bob, .post, "/_matrix/client/v3/rooms/\(room.rawValue)/invite", ["user_id": .string(world.alice.user.userID.rawValue)])
            } else {
                try await atServer(as: world.alice.user, .post, "/_matrix/client/v3/join/\(room.rawValue)", [:])
            }
        case .sendEvent(let type), .sendState(let type):
            try await setLevels(in: room) { levels in
                var events: JSONObject = [:]
                if case .object(let current) = levels["events"] {
                    events = current
                }
                events[JSONKey(type)] = .number(JSONNumber(holds ? SeparatedPowers.alice : GateWitness.above))
                levels["events"] = .object(events)
            }
        case .power(let action):
            try await setLevels(in: room) { levels in
                levels[JSONKey(action.levelKey)] = .number(JSONNumber(holds ? SeparatedPowers.alice : GateWitness.above))
            }
        }
        try await settle()
    }

    /// bob rewrites `room`'s power levels through nio at the server with `change`.
    private func setLevels(in room: RoomId, _ change: (inout JSONObject) -> Void) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.power_levels/"
        let read = try await rig.tenant.request(RawAdminRequest(method: .get, path: path), as: world.bob).requiring(status: 200..<300, path: "power_levels")
        guard case .object(var levels) = try read.document().root.value() else {
            throw GateWitnessFailure.unreadableLevels(room.rawValue)
        }
        change(&levels)
        let bob = try await nio(.bob)
        let answer = try await bob.peer.send("raw_request", ["method": "PUT", "path": .string(path), "body": .object(levels)])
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

extension PowerAction {
    /// The power-levels key the action reads.
    var levelKey: String {
        switch self {
        case .invite: "invite"
        case .kick: "kick"
        case .ban: "ban"
        case .redact: "redact"
        }
    }
}

/// Why a witness could not flip its fact.
enum GateWitnessFailure: Error, Equatable {
    /// The action is universal: no false state exists.
    case noFalseState(AccountAction)
    /// The action's false side needs the account or the server rewrite named, which the scenario's world lacks.
    case needsFalsifier(ActionFalsifier)
    /// The room's power levels were not an object.
    case unreadableLevels(String)
    /// The server refused bob's change.
    case refused(path: String, status: Int)
}
