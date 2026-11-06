import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestServer
import Foundation

/// A plain direct room between a `HostRig` account owned by an agent member and bob, the caller, for the ring tests of
/// PN 1.9 (PN-S17 to PN-S20) on the in-process rig: bob and the account's other device are `InProcessPeer`s of the
/// rig's server, so every call event is a request the rig sees as a stimulus, and every read of the shared
/// notification center follows a `settle`, when the agent has done everything the event sets off.
struct RigCallRoom: Sendable {
    /// How long a test lets the agent's long poll wait before an invite whose window must be over PN 1.9's 10 s age
    /// bound: the window of the response carrying the invite runs from the previous response's receipt.
    static let window = Duration.seconds(15)

    /// The rig.
    let rig: HostRig
    /// The account's owner.
    let agent: RigHost
    /// The account.
    let account: RigAccount
    /// The caller.
    let bob: InProcessPeer
    /// The account's other device, which answers elsewhere.
    let otherDevice: InProcessPeer
    /// The direct room.
    let room: RoomId

    /// Launches an agent member with `arguments` that owns a fresh account, and a plain room bob created inviting the
    /// account, which the account's other device joined; returns once the rig settled with the agent holding the room.
    static func make(in rig: HostRig, agentArguments: [String] = []) async throws -> RigCallRoom {
        IdleServer.answer(rig.server)
        let agent = try await rig.launch(.agent, agentArguments)
        let account = try await rig.signIn("alice", through: agent)
        _ = try await agent.waitForOwning(account.key)
        let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
        let otherDevice = try InProcessPeer(connection: rig.server, account: try rig.model.addDevice(for: account.user))
        let room = try await bob.createRoom(inviting: [account.user.userId], encrypted: false)
        try await otherDevice.join(room)
        try await rig.time.settle()
        return RigCallRoom(rig: rig, agent: agent, account: account, bob: bob, otherDevice: otherDevice, room: room)
    }

    /// The root's notification center as it stands now (read after a settle).
    func center() throws -> CenterState {
        try agent.member.environment.center.state()
    }

    /// Bob sends `type` with `content` to the room, and the rig settles.
    @discardableResult
    func bobSends(_ type: String, _ content: JSONValue) async throws -> EventId {
        let event = try await bob.send(content, type: type, in: room)
        try await rig.time.settle()
        try await rig.time.advance(by: PresentationReconciler.coalescing)
        return event
    }
}

extension StoreRows {
    /// The store of `account` in `rig`'s root.
    init(_ account: RigAccount, in rig: HostRig) {
        file = rig.root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory)
    }
}

extension RigHost {
    /// Delivers the response `action` to the notification of `add`, as the platform hands it to this member's delegate:
    /// the identifier, the category and the activation URL from the notification's `userInfo`; returns the outcome.
    @discardableResult
    func respond(to add: CenterAdd, action: String) async throws -> String {
        let arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "identifier", value: .string(add.request.identifier.rawValue)),
            JSONObject.Member(key: "category", value: .string(add.request.category.rawValue)), JSONObject.Member(key: "action", value: .string(action)),
            JSONObject.Member(key: "activation", value: .string(add.request.activation.text)),
        ]
        return try await command("respond", .object(JSONObject(members: arguments))).decode(String.self, at: "outcome")
    }
}

extension ModelEvent {
    /// The `call_id` of a call event's content; absent for any other event.
    var callID: String? {
        guard case .object(let content) = content, case .string(let call)? = content[JSONKey("call_id")] else {
            return nil
        }
        return call
    }
}
