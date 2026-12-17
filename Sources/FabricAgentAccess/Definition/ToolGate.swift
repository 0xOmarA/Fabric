package import FabricAccount
package import FabricCore
internal import FabricMCP
package import FabricProtocol
package import FabricSync

/// Every tool acts on at most one conversation. The same requirements drive the
/// listing, the conversation’s available actions and the check before dispatch.
package struct ToolGate<Input: ToolInput>: Sendable {
    let account: AccountGate
    let conversation: (any KeyPath<Input, ConversationRef> & Sendable)?
    let checks: [RoomGate]
    let select: (@Sendable (Input) -> AccountAction)?

    package init(_ actions: AccountAction...) {
        account = AccountGate(actions: actions, alternatives: false)
        conversation = nil
        checks = []
        select = nil
    }

    package init(
        _ actions: [AccountAction] = [], in conversation: any KeyPath<Input, ConversationRef> & Sendable,
        requiring checks: [RoomGate], select: (@Sendable (Input) -> AccountAction)? = nil
    ) {
        account = AccountGate(actions: actions, alternatives: select != nil)
        self.conversation = conversation
        self.checks = checks
        self.select = select
    }
}

package struct AccountGate: Sendable, Hashable {
    package let actions: [AccountAction]
    /// An invitation can be listed if either answer is available. Calls check the selected answer.
    let alternatives: Bool

    func failure(_ capabilities: AccountCapabilities, selected: AccountAction? = nil) -> GateFailure? {
        if let selected {
            return selected.failure(in: capabilities)
        }
        var first: GateFailure?
        for action in actions {
            if let reason = action.failure(in: capabilities) {
                if !alternatives { return reason }
                if first == nil { first = reason }
            } else if alternatives {
                return nil
            }
        }
        return first
    }

    /// A tool with no account checks can be offered before the account store is readable.
    func offering(_ grants: [AccessGrant], facts: any AccountFactsSource) async -> [AccessGrant] {
        guard !actions.isEmpty else { return grants }
        var offered: [AccessGrant] = []
        for grant in grants {
            if let capabilities = try? await facts.capabilities(of: grant), failure(capabilities) == nil {
                offered.append(grant)
            }
        }
        return offered
    }
}

extension AccountAction {
    func failure(in capabilities: AccountCapabilities) -> GateFailure? {
        switch capabilities.availability(of: self) {
        case .offered: nil
        case .needsFullAccount: .needsFullAccount(.guestAccount)
        case .notOfferedByServer(let refusal): .notSupported(GateFact(refusal))
        }
    }
}

/// The account's own membership a room gate may require, and the membership the grant's resolver names a room in
/// (agent access 4.10): the store's own membership, one case each, so a tool that reads left rooms never reads a room the
/// account was banned from or only knocked on. The resolver names every one of them, so a gate can say how the account
/// stands in a room it is not in (`not_in_conversation`, `no_pending_invite`) and an operation's answer can still name
/// the room it acted in; a read asks only for the memberships its tool reads.
package enum OwnMembership: String, Sendable, Hashable, CaseIterable {
    case joined
    case invited
    /// Asking to join (a knock) with no answer yet: a room the user is not in, which no read tool reads (15.3).
    case knocked
    /// Left, removed, or an invitation declined or withdrawn: the one membership out of the room whose last known state
    /// `read_messages` and `get_conversation` read (15.3, 15.4).
    case left
    /// Banned: a room the user is not in, which no read tool reads (15.3, 15.4).
    case banned
}

/// Room-level facts (agent access 5.6), read from `RoomCapabilities` (DC 9.7).
package enum RoomGate: Sendable, Hashable {
    /// The account's membership is one of these.
    case membership(Set<OwnMembership>)
    /// The account holds a pending invitation to the room (`respond_to_invite`, 15.11): any other known membership is
    /// `no_pending_invite`, so a client tells "no invitation" from "no such conversation".
    case pendingInvite
    /// Power to send this message event type (the encrypted type's level in an encrypted room).
    case sendEvent(EventType)
    /// Power to send this state event type under the empty state key.
    case sendState(EventType)

    /// The verdict for a room whose capabilities are `capabilities`.
    package func verdict(_ capabilities: RoomCapabilities) -> GateVerdict {
        switch self {
        case .membership(let allowed):
            return Self.membershipVerdict(capabilities.membership, allowed: allowed)
        case .pendingInvite:
            return Self.inviteVerdict(capabilities.membership)
        case .sendEvent(let type):
            return Self.sendVerdict(capabilities.send(type), key: type.rawValue, capabilities)
        case .sendState(let type):
            return Self.sendVerdict(capabilities.sendState(type, stateKey: ""), key: type.rawValue, capabilities)
        }
    }

    /// Membership: joined, invited or left as allowed; another known membership is `notInConversation`; unknown is
    /// unknown.
    private static func membershipVerdict(_ membership: CapabilityMembership, allowed: Set<OwnMembership>) -> GateVerdict {
        switch membership {
        case .joined:
            return allowed.contains(.joined) ? .holds : .fails(.notInConversation(.joined))
        case .notJoined(let fact):
            if case .invited = fact, allowed.contains(.invited) {
                return .holds
            }
            if case .left = fact, allowed.contains(.left) {
                return .holds
            }
            return .fails(.notInConversation(allowed.contains(.joined) ? .joined : .invited))
        case .unknown:
            return .fails(.factsUnknown(GateFact(text: "membership:unknown")))
        }
    }

    /// A pending invitation: invited holds; another known membership is `noPendingInvite`; unknown is unknown.
    private static func inviteVerdict(_ membership: CapabilityMembership) -> GateVerdict {
        switch membership {
        case .notJoined(.invited): .holds
        case .joined, .notJoined: .fails(.noPendingInvite)
        case .unknown: .fails(.factsUnknown(GateFact(text: "membership:unknown")))
        }
    }

    /// A send verdict: allowed holds, a level shortfall names the type's level and the account's power, anything else
    /// is refused or unknown with the room's fact.
    private static func sendVerdict(_ verdict: CapabilityVerdict, key: String, _ capabilities: RoomCapabilities) -> GateVerdict {
        switch verdict {
        case .allowed:
            return .holds
        case .denied(.belowLevel(let required)):
            guard case .known(let own) = capabilities.power(of: capabilities.user) else {
                return .fails(.notPermittedInConversation(GateFact(text: "power:\(key):\(required.level)")))
            }
            return .fails(.notPermittedInConversation(GateFact(power: key, required: required.level, own: own)))
        case .denied(.notJoined):
            return .fails(.notInConversation(.joined))
        case .denied:
            return .fails(.notPermittedInConversation(GateFact(text: "power:\(key)")))
        case .unknown:
            return .fails(.factsUnknown(GateFact(text: "power:\(key):unknown")))
        }
    }
}

package enum GateVerdict: Sendable, Hashable {
    /// It holds.
    case holds
    /// It does not, for this reason.
    case fails(GateFailure)
}

/// Why a gate does not hold, each a `ToolError` of 10.2.
package enum GateFailure: Sendable, Hashable {
    /// The server or account lacks the fact.
    case notSupported(GateFact)
    /// A guest account cannot do it.
    case needsFullAccount(GateFact)
    /// The fact has never been read: unknown is never allowed (decision 15, BB 5.5).
    case factsUnknown(GateFact)
    /// The room's power levels, join rule or version refuse it.
    case notPermittedInConversation(GateFact)
    /// The account's membership is not the one needed.
    case notInConversation(OwnMembership)
    /// The account holds no pending invitation to the room.
    case noPendingInvite

    /// The tool error this failure answers.
    package var toolError: ToolError {
        switch self {
        case .notSupported(let fact): .notSupported(fact)
        case .needsFullAccount(let fact): .needsFullAccount(fact)
        case .factsUnknown(let fact): .factsUnknown(fact)
        case .notPermittedInConversation(let fact): .notPermittedInConversation(fact)
        case .notInConversation(let membership): .notInConversation(membership)
        case .noPendingInvite: .noPendingInvite
        }
    }
}

/// A gate's fact in the fixed vocabulary errors, `list_accounts` and `get_conversation` share (5.6):
/// `capability:m.set_displayname`, `spec:v1.16`, `account:guest`, `auth:oauth`, `power:m.room.name:50/0`.
package struct GateFact: Sendable, Hashable, CustomStringConvertible {
    /// The fact.
    package let text: String

    /// A fact of the vocabulary.
    package init(text: String) {
        self.text = text
    }

    /// `account:guest`.
    package static let guestAccount = GateFact(text: "account:guest")

    /// The fact of a server refusal.
    package init(_ refusal: ServerRefusal) {
        switch refusal {
        case .capability(let capability): text = "capability:\(capability.wireName)"
        case .specVersion(let version): text = "spec:\(version)"
        case .accountManagementPage, .noAccountManagementPage: text = "auth:oauth"
        }
    }

    /// `power:<key>:<required>/<own>`, a version 12 creator's own power written `creator`.
    package init(power key: String, required: Int64, own: EffectivePower) {
        let ownText =
            switch own {
            case .level(let level): String(level)
            case .creator: "creator"
            }
        text = "power:\(key):\(required)/\(ownText)"
    }

    /// The fact.
    package var description: String { text }
}
