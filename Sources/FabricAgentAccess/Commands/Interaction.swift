package import FabricMCP

/// How a request can be asked a question by re-entry (agent access 4.7, 7.4), chosen from the `RequestPeer` of the
/// request being answered, never from an earlier request or `server/discover`: one connection may get MRTR on one
/// call and the token fallback on the next when the second declares no elicitation (AA-I11). A body sees only
/// `Interaction`; the dispatcher answers a confirmation by the route, with its tokens and `requestState` (4.7).
package enum InteractionRoute: Sendable, Hashable {
    /// Modern, form elicitation declared on this request: MRTR `InputRequiredResult`, answered by re-entry.
    case inputRequired
    /// Legacy, form elicitation declared at `initialize`: `elicitation/create` through the legacy adapter, which calls
    /// the tool again with the answers.
    case legacyElicitation
    /// No form elicitation, or a client that declares it without rendering it: `confirmation_required` with a token
    /// the model passes back on a second call.
    case tokenFallback

    /// The route of a request that declared `peer` from a client that renders as `rendering` says.
    package init(peer: RequestPeer, rendering: ElicitationRendering) {
        guard rendering == .rendersWhatItDeclares, peer.capabilities.elicitation.contains(.form) else {
            self = .tokenFallback
            return
        }
        switch peer.era {
        case .modern: self = .inputRequired
        case .legacy: self = .legacyElicitation
        }
    }
}

/// Client-side interaction for a command body (agent access 4.7, 5.4): the route the request being answered allows,
/// and the prompts this call already confirmed. A confirmation is an honest client's "are you sure", never a security
/// control: a payload whose class needs a step still gets one after it.
package struct Interaction: Sendable {
    /// The route.
    package let route: InteractionRoute
    /// The prompt keys confirmed in this call's earlier rounds.
    let confirmed: Set<String>

    /// The interaction of a request; only the framework builds one.
    init(route: InteractionRoute, confirmed: Set<String>) {
        self.route = route
        self.confirmed = confirmed
    }

    /// Returns once the user confirmed `prompt` in this call; otherwise throws the request the dispatcher answers by
    /// the route (MRTR, `elicitation/create`, or `confirmation_required` with a token) and re-runs the body with the
    /// answer. A declined confirmation never reaches the body again: the call answers `confirmation_declined`.
    package func confirm(_ prompt: ConfirmationPrompt) throws(ToolError) {
        guard confirmed.contains(prompt.key) else {
            throw .confirmationRequired(.asked(prompt))
        }
    }
}
