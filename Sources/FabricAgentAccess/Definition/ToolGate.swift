package import FabricAccount
package import FabricCore
package import FabricMCP
package import FabricProtocol
package import FabricSync

/// The facts a tool needs to be offered and to run (agent access 5.6, owner decision 15). A pure value the catalog
/// reads without running anything and the generic tests flip; the dispatcher evaluates it for the resolved account and
/// room before the body runs.
package indirect enum ToolGate<Input: ToolInput>: Sendable {
    /// Offered everywhere.
    case always
    /// An account-level fact: checked when listing, per granted account, and at call time.
    case account(AccountGate)
    /// A room-level fact about the conversation an argument names: checked at call time.
    case room(RoomGate, at: any KeyPath<Input, ConversationRef> & Sendable)
    /// Applies only when a Boolean argument is true (`reply_to` given, `mark_as_read`).
    case when(any KeyPath<Input, Bool> & Sendable, ToolGate)
    /// One gate per case of an enum argument; listed when any case's gate holds.
    case choice(ChoiceGate<Input>)
    /// All must hold.
    case all([ToolGate])

    /// The account gates that decide listing: every account gate outside `.when` and `.room` (which count as holding
    /// when listing, 5.6), including those in a choice's cases, where some case's gates must hold.
    package func holdsForListing(_ account: (AccountGate) -> GateVerdict) -> Bool {
        switch self {
        case .always, .room, .when: true
        case .account(let gate): account(gate) == .holds
        case .choice(let choice): choice.cases.contains { $0.holdsForListing(account) }
        case .all(let gates): gates.allSatisfy { $0.holdsForListing(account) }
        }
    }

    /// Whether listing reads an account fact for this gate (5.6): only the account gates `holdsForListing` consults,
    /// those outside `.when` and `.room`, with a choice's cases. A tool whose only account gates sit under `.when` is
    /// offered without reading facts, like an ungated tool, so it stays listed on an account whose facts cannot be
    /// read, as a call with the condition false runs there; with the condition true the call reads the fact at step 9.
    package var listingReadsAccountFacts: Bool {
        switch self {
        case .always, .room, .when: false
        case .account: true
        case .choice(let choice): choice.cases.contains { $0.listingReadsAccountFacts }
        case .all(let gates): gates.contains { $0.listingReadsAccountFacts }
        }
    }

    /// The gates that apply to `input`: `.when` parts whose argument is false and the cases of a choice the input did
    /// not choose drop out, so the call is checked against exactly what it asks for.
    package func applying(to input: Input) -> [AppliedGate<Input>] {
        switch self {
        case .always: []
        case .account(let gate): [.account(gate)]
        case .room(let gate, let argument): [.room(gate, at: argument)]
        case .when(let argument, let gate): input[keyPath: argument] ? gate.applying(to: input) : []
        case .choice(let choice): choice.gate(for: input).applying(to: input)
        case .all(let gates): gates.flatMap { $0.applying(to: input) }
        }
    }

    /// Every room gate in the tree with the argument it names, for the catalog's checks and `available_actions`.
    package var roomGates: [RoomGateUse<Input>] {
        switch self {
        case .always, .account: []
        case .room(let gate, let argument): [RoomGateUse(gate: gate, argument: argument)]
        case .when(_, let gate): gate.roomGates
        case .choice(let choice): choice.cases.flatMap(\.roomGates)
        case .all(let gates): gates.flatMap(\.roomGates)
        }
    }

    /// Every account gate in the tree.
    package var accountGates: [AccountGate] {
        switch self {
        case .always, .room: []
        case .account(let gate): [gate]
        case .when(_, let gate): gate.accountGates
        case .choice(let choice): choice.cases.flatMap(\.accountGates)
        case .all(let gates): gates.flatMap(\.accountGates)
        }
    }

    /// Every choice gate in the tree, for the catalog's totality check.
    package var choices: [ChoiceGate<Input>] {
        switch self {
        case .always, .account, .room: []
        case .when(_, let gate): gate.choices
        case .choice(let choice): [choice] + choice.cases.flatMap(\.choices)
        case .all(let gates): gates.flatMap(\.choices)
        }
    }

    /// Every argument a `.when` reads.
    package var conditions: [any KeyPath<Input, Bool> & Sendable] {
        switch self {
        case .always, .account, .room: []
        case .when(let argument, let gate): [argument] + gate.conditions
        case .choice(let choice): choice.cases.flatMap(\.conditions)
        case .all(let gates): gates.flatMap(\.conditions)
        }
    }
}

/// One gate that applies to a call, after `.when` and `.choice` are decided.
package enum AppliedGate<Input: ToolInput>: Sendable {
    /// An account fact.
    case account(AccountGate)
    /// A room fact about the conversation `at` names.
    case room(RoomGate, at: any KeyPath<Input, ConversationRef> & Sendable)
}

/// A room gate and the argument it names.
package struct RoomGateUse<Input: ToolInput>: Sendable {
    /// The gate.
    package let gate: RoomGate
    /// The argument.
    package let argument: any KeyPath<Input, ConversationRef> & Sendable
}

/// A gate per case of an enum argument (`respond_to_invite`'s `response`). Built from a dictionary over the enum's
/// cases; the catalog refuses one that does not cover every case.
package struct ChoiceGate<Input: ToolInput>: Sendable {
    /// The argument's name, for descriptors.
    package let argument: any AnyKeyPath & Sendable
    /// The gate of each case that has one, in the enum's declaration order.
    package let cases: [ToolGate<Input>]
    /// Whether every case of the enum has a gate.
    package let coversEveryCase: Bool
    /// The gate of the case `input` chose; `.always` stands in for a missing case, which the catalog refuses anyway.
    private let select: @Sendable (Input) -> ToolGate<Input>

    /// A choice over `argument`'s cases.
    package init<Choice: SchemaEnum & Hashable>(
        _ argument: any KeyPath<Input, Choice> & Sendable, _ gates: [Choice: ToolGate<Input>]
    ) {
        self.argument = argument
        cases = Choice.allCases.compactMap { gates[$0] }
        coversEveryCase = Choice.allCases.allSatisfy { gates[$0] != nil }
        select = { input in gates[input[keyPath: argument]] ?? .always }
    }

    /// The gate of the chosen case.
    package func gate(for input: Input) -> ToolGate<Input> {
        select(input)
    }
}

/// Account-level facts (agent access 5.6), read from `AccountCapabilities` (ES 1.4.7, FabricAccount), which folds
/// guest access, `GET /versions` and the account-management policy into one availability per action.
package enum AccountGate: Sendable, Hashable {
    /// The action the interface offers under the same name.
    case action(AccountAction)

    /// The verdict for an account with `capabilities`: offered holds; a guest refusal is `needsFullAccount`; a server
    /// refusal is `notSupported` naming the refusing fact.
    package func verdict(_ capabilities: AccountCapabilities) -> GateVerdict {
        switch self {
        case .action(let action):
            switch capabilities.availability(of: action) {
            case .offered: .holds
            case .needsFullAccount: .fails(.needsFullAccount(.guestAccount))
            case .notOfferedByServer(let refusal): .fails(.notSupported(GateFact(refusal)))
            }
        }
    }
}

/// The account's own membership a room gate may require, and the membership the grant's resolver names a room in
/// (agent access 4.10): the store's own membership, one case each, so a tool that reads left rooms never reads a room the
/// account was banned from or only knocked on. The resolver names every one of them, so a gate can say how the account
/// stands in a room it is not in (`not_in_conversation`, `no_pending_invite`) and an operation's answer can still name
/// the room it acted in; a read asks only for the memberships its tool reads.
package enum OwnMembership: String, Sendable, Hashable, CaseIterable {
    /// Joined.
    case joined
    /// Invited.
    case invited
    /// Asking to join (a knock) with no answer yet: a room the user is not in, which no read tool reads (15.3).
    case knocked
    /// Left, removed, or an invitation declined or withdrawn: the one membership out of the room whose last known state
    /// `read_messages` and `get_conversation` read (15.3, 15.4).
    case left
    /// Banned: a room the user is not in, which no read tool reads (15.3, 15.4).
    case banned
}

/// The actions on other people no event type expresses, governed by `m.room.power_levels`' own keys (5.6).
package enum PowerAction: String, Sendable, Hashable, CaseIterable {
    /// `invite`.
    case invite
    /// `kick`.
    case kick
    /// `ban`.
    case ban
    /// `redact` (other people's events).
    case redact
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
    /// Power for an action on other people.
    case power(PowerAction)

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
        case .power(let action):
            return Self.powerVerdict(action, capabilities)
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

    /// A power key of `m.room.power_levels` against the account's own power.
    private static func powerVerdict(_ action: PowerAction, _ capabilities: RoomCapabilities) -> GateVerdict {
        guard case .known(let facts) = capabilities.powerReading else {
            return .fails(.factsUnknown(GateFact(text: "power:\(action.rawValue):unknown")))
        }
        let required: Int64 =
            switch action {
            case .invite: facts.levels.invite
            case .kick: facts.levels.kick
            case .ban: facts.levels.ban
            case .redact: facts.levels.redact
            }
        let own = facts.power(of: capabilities.user)
        guard !own.satisfies(required) else {
            return .holds
        }
        return .fails(.notPermittedInConversation(GateFact(power: action.rawValue, required: required, own: own)))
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

/// Whether a gate holds.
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
