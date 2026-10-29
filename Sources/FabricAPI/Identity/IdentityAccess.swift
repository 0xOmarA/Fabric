package import FabricCore

/// What the account's identity session offers the code that talks to an identity server, or names one to the
/// homeserver (EI 1.37): the token custody, registration, re-registration and terms flow live behind it, so a 3PID
/// bind, a lookup and a third-party invite never hold an identity token of their own.
///
/// Declared here, below every consumer (FabricAccount's 3PID operations, FabricSync's lookup and invites), and
/// implemented by FabricRuntime's `IdentitySession` in the account's owner. Every call reads the account's identity
/// server selection first and makes no request at all while it is not known, unanswered, disabled or misconfigured.
///
/// ```swift
/// let credentials = try await identity.credentials(interaction: .none, trace: trace)
/// let body = Invite3pid(idServer: credentials.idServer, idAccessToken: credentials.token, medium: "email", address: address)
/// ```
package protocol IdentityAccess: Sendable {
    /// The selected identity server and a token it accepts, registering first when Fabric holds none (an OpenID token
    /// of the user exchanged at `POST /_matrix/identity/v2/account/register`), for a homeserver request that names the
    /// identity server (`id_server`, `id_access_token`).
    func credentials(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerCredentials

    /// Sends `endpoint` to the selected identity server with the session's token: a rejected token is replaced by a
    /// new registration and the request sent once more; `M_TERMS_NOT_SIGNED` runs the terms flow as `interaction`
    /// allows and sends the request once more after the user accepted.
    func send<E: IdentityServiceEndpoint>(_ endpoint: E, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
}

/// An identity server and a token it issued, as a homeserver request names them.
package struct IdentityServerCredentials: Sendable, Equatable {
    /// The identity server.
    package let server: IdentityServerURL
    /// Its token for this account.
    package let token: IdentityAccessToken

    /// `token` at `server`.
    package init(server: IdentityServerURL, token: IdentityAccessToken) {
        self.server = server
        self.token = token
    }

    /// The `id_server` member: the server's host and port.
    package var idServer: String {
        server.serverName
    }
}

/// Whether the user is at hand for a terms request (identity-service-api.md "Terms of service": the client "presents
/// the user with option to accept the still-missing terms").
package enum IdentityInteraction: Sendable {
    /// A sheet is open for the user: missing terms are put to `presenter`, and the request goes on once they accept.
    case user(any IdentityTermsPresenter)
    /// Nobody is at hand (an intent step, a background refresh): missing terms end the call with `.termsRequired`, which
    /// the work parks on until the user accepted from a surface.
    case none
    /// A read for display that may change nothing (Settings' find-me boxes, DESIGN 3.24.2: "Opening the pane never
    /// registers with the identity server, never requests an OpenID token and never shows a sheet"): only a token
    /// Fabric already holds is used. No registration, no new registration after a rejected token, no terms request and
    /// no terms post: a missing or rejected token ends the call `.notRegistered`, missing terms `.termsRequired`.
    case passive
}

/// Puts an identity server's missing terms to the user (W14.9's and W14.10's terms sheet).
package protocol IdentityTermsPresenter: Sendable {
    /// The user's answer to `request`.
    func decide(_ request: IdentityTermsRequest) async -> IdentityTermsDecision
}

/// The user's answer to a terms request.
package enum IdentityTermsDecision: Sendable, Equatable {
    /// The user accepted every policy of the request.
    case accept
    /// The user declined; nothing is accepted and the request that needed the terms fails.
    case decline
}

/// The policies of an identity server the user has not accepted yet, each in the language Fabric shows it in.
package struct IdentityTermsRequest: Sendable, Equatable {
    /// The identity server asking.
    package let server: IdentityServerURL
    /// The policies to accept, in the server's order.
    package let policies: [IdentityTermsPolicy]

    /// A request of `server` for `policies`.
    package init(server: IdentityServerURL, policies: [IdentityTermsPolicy]) {
        self.server = server
        self.policies = policies
    }
}

/// One policy of an identity server's `GET /terms`, in one language.
package struct IdentityTermsPolicy: Sendable, Equatable {
    /// The policy's ID in the server's map ("unused in this version of the specification", kept for display order).
    package let id: String
    /// The policy's version.
    package let version: String
    /// The policy's name in `language`, server text.
    package let name: UserText
    /// The URL of the policy in `language`, the value appended to `m.accepted_terms`.
    package let url: String
    /// The language of `name` and `url`.
    package let language: String

    /// A policy from its parts.
    package init(id: String, version: String, name: UserText, url: String, language: String) {
        self.id = id
        self.version = version
        self.name = name
        self.url = url
        self.language = language
    }
}

/// Why an identity call made no request, or why its request failed.
package enum IdentityAccessFailure: Error, Sendable, Equatable {
    /// The account's account data is not known to be complete yet (the skeleton sync has not finished), so whether
    /// `m.identity_server` exists is not known and nothing may be sent (client-server-api "Identity server account
    /// data").
    case notYetKnown
    /// The user has not chosen an identity server: the identity question (owner decision 8) is asked first.
    case unanswered
    /// The user chose no identity server (`"base_url": null`): identity features are off.
    case disabled
    /// `m.identity_server` names no usable `https` identity server.
    case misconfigured
    /// The identity server needs the user to accept these terms, and nobody is at hand to ask.
    case termsRequired(IdentityTermsRequest)
    /// The user declined the identity server's terms.
    case termsDeclined
    /// A passive call found no token Fabric holds for the server, or the server rejected the one it holds; the next
    /// call that may register gets a new one.
    case notRegistered
    /// The account's store could not be read or written now (the token is kept there, sealed).
    case storeUnavailable
    /// The request (or the registration it needed) failed with this classified failure.
    case network(NetworkFailure)
}

/// The error codes a durable operation that needed the identity server ends with when the session refused before any
/// request (EI 1.37): recorded with the intent like a server's code, so the sheet that shows the outcome names the
/// reason. A terms requirement is the spec's own `M_TERMS_NOT_SIGNED`; the others are Fabric's namespaced codes.
package enum IdentityRefusal {
    /// The user chose no identity server (`"base_url": null`).
    package static let identityServerOff = "app.fabric.identity_server_off"
    /// No identity server is chosen yet, `m.identity_server` names none Fabric can use, or the account data is not
    /// known yet.
    package static let identityServerNotChosen = "app.fabric.identity_server_not_chosen"
    /// The operation was prepared for another identity server than the one the account now uses.
    package static let identityServerChanged = "app.fabric.identity_server_changed"
    /// The identity server needs the user to accept its terms.
    package static let termsNotSigned = "M_TERMS_NOT_SIGNED"
}

/// The code an operation records for a refusal of the identity session.
extension IdentityAccessFailure {
    /// The recorded code of a refusal made before any request; `nil` for a request's own failure, which keeps its
    /// classification, and for an unavailable store.
    package var refusalCode: String? {
        switch self {
        case .notYetKnown, .unanswered, .misconfigured, .notRegistered: IdentityRefusal.identityServerNotChosen
        case .disabled: IdentityRefusal.identityServerOff
        case .termsRequired, .termsDeclined: IdentityRefusal.termsNotSigned
        case .storeUnavailable, .network: nil
        }
    }
}

/// Whether a context of work that may need the identity server holds the account's identity session (3PID binding,
/// third-party invites, room creation with addresses).
package enum IdentityReach: Sendable {
    /// The owner's identity session (EI 1.37).
    case session(any IdentityAccess)
    /// None is composed here (account creation's guest name edit, a context built for work that never needs one): work
    /// that needs one refuses with `IdentityRefusal.identityServerNotChosen` and sends nothing.
    case notComposed
}
