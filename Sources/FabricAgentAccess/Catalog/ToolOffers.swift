package import FabricAccount
package import FabricSync

/// The catalog's gates as a body reads them (agent access 5.6, 15.1, 15.3): which tools an account does not offer, with
/// the fact that refuses each, and which tools a conversation offers now. Built once from the catalog the server
/// serves, so `list_accounts` and `get_conversation` answer from the same gates the dispatcher checks, and a tool added
/// later appears in both with no edit here.
package struct ToolOffers: Sendable {
    /// The catalog's tools in listing order.
    private let tools: [AnyAccessTool]

    /// The offers of `catalog`'s tools.
    init(_ catalog: AccessCatalog) {
        tools = catalog.tools
    }

    /// The tools `grant`'s scope and consent admit whose account-level gate fails for `capabilities`, each with the fact
    /// of its first failing gate, in listing order. Gates that apply only for some arguments (`.when`) never make a tool
    /// unavailable, as the listing reads them.
    package func unavailable(on grant: AccessGrant, capabilities: AccountCapabilities) -> [ToolUnavailability] {
        tools.compactMap { tool -> ToolUnavailability? in
            let descriptor = tool.descriptor
            guard Self.admits(grant, descriptor), !tool.listingGate(capabilities) else {
                return nil
            }
            return ToolUnavailability(tool: descriptor.name, fact: Self.firstFailure(ofAccount: descriptor.accountGates, capabilities) ?? GateFact(text: "account:unknown"))
        }
    }

    /// The tools `grant` admits that name a conversation (they have a room gate), split by whether they may be used in
    /// a room with `room` capabilities now: every room gate and the account-level gate hold, or the fact of the first
    /// that fails. An account whose capabilities cannot be read offers none, with `account:unknown`.
    package func inConversation(on grant: AccessGrant, capabilities: AccountCapabilities?, room: RoomCapabilities) -> ConversationOffers {
        var available: [ToolName] = []
        var unavailable: [ToolUnavailability] = []
        for tool in tools where !tool.descriptor.roomGates.isEmpty && Self.admits(grant, tool.descriptor) {
            let descriptor = tool.descriptor
            if let fact = Self.firstFailure(ofRoom: descriptor.roomGates.map(\.gate), room) {
                unavailable.append(ToolUnavailability(tool: descriptor.name, fact: fact))
                continue
            }
            guard let capabilities else {
                unavailable.append(ToolUnavailability(tool: descriptor.name, fact: GateFact(text: "account:unknown")))
                continue
            }
            guard tool.listingGate(capabilities) else {
                unavailable.append(
                    ToolUnavailability(tool: descriptor.name, fact: Self.firstFailure(ofAccount: descriptor.accountGates, capabilities) ?? GateFact(text: "account:unknown")))
                continue
            }
            available.append(descriptor.name)
        }
        return ConversationOffers(available: available, unavailable: unavailable)
    }

    /// Whether `grant` holds `tool`'s base scope and consents to its classes (5.9 step 3, as the listing filters).
    private static func admits(_ grant: AccessGrant, _ tool: AccessToolDescriptor) -> Bool {
        grant.scope >= tool.baseScope && tool.listedClasses.allSatisfy(grant.admits)
    }

    /// The fact of the first account gate that fails for `capabilities`.
    private static func firstFailure(ofAccount gates: [AccountGate], _ capabilities: AccountCapabilities) -> GateFact? {
        for gate in gates {
            if case .fails(let failure) = gate.verdict(capabilities) {
                return failure.fact
            }
        }
        return nil
    }

    /// The fact of the first room gate that fails for `room`.
    private static func firstFailure(ofRoom gates: [RoomGate], _ room: RoomCapabilities) -> GateFact? {
        for gate in gates {
            if case .fails(let failure) = gate.verdict(room) {
                return failure.fact
            }
        }
        return nil
    }
}

/// One tool an account or a conversation does not offer, with the fact of 5.6's vocabulary that refuses it.
package struct ToolUnavailability: Sendable, Hashable {
    /// The tool.
    package let tool: ToolName
    /// Why: `account:guest`, `capability:m.set_displayname`, `power:m.room.name:50/0`, `membership:joined`.
    package let fact: GateFact
}

/// What one conversation offers now (agent access 15.3).
package struct ConversationOffers: Sendable, Hashable {
    /// The tools that may be used in it now, in listing order.
    package let available: [ToolName]
    /// The others, each with its fact.
    package let unavailable: [ToolUnavailability]
}

extension GateFailure {
    /// The fact a result names for this failure: the gate's own, or `membership:<needed>` for a membership refusal.
    package var fact: GateFact {
        switch self {
        case .notSupported(let fact), .needsFullAccount(let fact), .factsUnknown(let fact), .notPermittedInConversation(let fact): fact
        case .notInConversation(let membership): GateFact(text: "membership:\(membership.rawValue)")
        case .noPendingInvite: GateFact(text: "membership:invited")
        }
    }
}
