package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// `setSharingPolicy` (EI 1.18, 1.34): the account's choice of who receives its room keys, or one room's override of
/// it. Local: the handler writes the setting in the import transaction and creates no intent. The policy lives on
/// this Mac, so no server fact gates the command (owner decision 15: nothing to ask the server).
///
/// The change applies from the next send of each room on: its `prepareShares` reads the new policy (`StoredSharingPolicy`)
/// in the transaction that plans the share, rotates an active session a device that may hold its key no longer
/// qualifies for, and gives a device that now qualifies a pending share from the session's next index (EI 1.18).
///
/// JSON form `{"scope": "account", "policy": name}`, `{"scope": "room", "room": id, "policy": name}`, or
/// `{"scope": "room", "room": id}` to clear the room's override, where `name` is a `SharingPolicy.name`.
///
/// ```swift
/// let command = try Command(SharingPolicyCommand(.account(.crossSignedOrIdentityless)), lane: .independent, origin: .ui)
/// _ = try await submitter.submit(command)
/// ```
package struct SharingPolicyCommand: CommandPayload {
    /// `e2ee.sharingPolicy`.
    package static let kind = CommandKindID("e2ee.sharingPolicy")
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What to set.
    package let change: SharingPolicyChange

    /// A command making `change`.
    package init(_ change: SharingPolicyChange) {
        self.change = change
    }

    /// Decodes the JSON form; an unknown scope or policy name is refused.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "scope") {
        case "account":
            change = .account(try SharingPolicy(name: try json.decode(String.self, at: "policy")))
        case "room":
            let room = try json.decode(RoomId.self, at: "room")
            if let name = json[JSONKey("policy")] {
                change = .roomOverride(room, try SharingPolicy(name: try name.decode(String.self)))
            } else {
                change = .clearRoomOverride(room)
            }
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.sharingPolicy.scope")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch change {
        case .account(let policy): ["scope": "account", "policy": .string(policy.name)]
        case .roomOverride(let room, let policy): ["scope": "room", "room": room.jsonValue(), "policy": .string(policy.name)]
        case .clearRoomOverride(let room): ["scope": "room", "room": room.jsonValue()]
        }
    }
}

/// One change of the sharing-policy setting (EI 1.18).
package enum SharingPolicyChange: Sendable, Hashable {
    /// The account's choice, for every room without an override.
    case account(SharingPolicy)
    /// One room's override, whatever the account chose.
    case roomOverride(RoomId, SharingPolicy)
    /// The room follows the account's choice again (DESIGN 3.13's "Use Default").
    case clearRoomOverride(RoomId)
}

/// Applies a `SharingPolicyCommand` in the import transaction (EI 1.18): the setting is written and nothing else, since
/// every send re-reads it.
package struct SharingPolicyCommandHandler: CommandHandler {
    /// The handler.
    package init() {}

    /// Writes the setting.
    package func handle(_ command: ImportedCommand<SharingPolicyCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch command.payload.change {
        case .account(let policy):
            try SharingPolicyStore.setAccount(policy, in: &txn)
        case .roomOverride(let room, let policy):
            try SharingPolicyStore.setOverride(policy, room: room, in: &txn)
        case .clearRoomOverride(let room):
            try SharingPolicyStore.clearOverride(room: room, in: &txn)
        }
        Log.crypto.info("sharing policy setting changed; the next send of each room applies it")
    }
}
