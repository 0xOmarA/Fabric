package import FabricMCP

/// How a request can be asked a question by re-entry (agent access 4.7, 7.4), chosen from the `RequestPeer` of the
/// request being answered, never from an earlier request or `server/discover`: one connection may get MRTR on one
/// call and the token fallback on the next when the second declares no elicitation (AA-I11). A body sees only
/// `Interaction`; the confirmation that uses the route, with its tokens and `requestState`, is W12.7c's.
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

/// Client-side interaction for a command body (agent access 5.4): the route the request being answered allows.
package struct Interaction: Sendable {
    /// The route.
    package let route: InteractionRoute

    /// The interaction of a request; only the framework builds one.
    init(route: InteractionRoute) {
        self.route = route
    }
}
