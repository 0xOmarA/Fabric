package import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricJSON

/// The account-level reads the settings and help surfaces show (`pusher.yaml`, `support.yaml`, `openid.yaml`,
/// `filter.yaml`).
///
/// Fabric registers no pusher (the agent is the delivery path, ES 3.1), so `pushers` only lists what other
/// clients registered. The two requests that mint something (an OpenID token, a stored filter) have no lasting
/// effect that a repeat could duplicate harmfully: a token expires and a filter is an inert document, so they are
/// issued on demand and never queued.
extension DirectoryReader {
    /// The pushers registered on the account, by any client.
    package func pushers(trace: TraceID = .random()) async throws(NetworkFailure) -> [PusherSummary] {
        let response = try await sender.read(GetPushers(), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
        return (response.pushers ?? []).map(PusherSummary.init)
    }

    /// Who to ask for help on the user's homeserver (`/.well-known/matrix/support`).
    ///
    /// The spec reaches the document "with the hostname of the homeserver's server name" (`support.yaml`), so it is
    /// asked of `https://<hostname of the user's server name>`, port dropped, not of the client API base URL, which a
    /// delegated server (server name `matrix.org`, base URL `https://matrix-client.matrix.org`) puts on another host
    /// and may give a path prefix. The document is public and that host may not be the homeserver, so the read is
    /// anonymous: the account's token never goes with it. A server without one answers 404, thrown as
    /// `.rejected(_, status: 404)` (`.notFound` when the server names `M_NOT_FOUND`), which means "no support
    /// information".
    package func supportContacts(trace: TraceID = .random()) async throws(NetworkFailure) -> ServerSupport {
        let host: HomeserverURL
        do {
            host = try HomeserverURL(validating: "https://\(device.user.server.hostname)")
        } catch {
            throw .localFault(.unbuildableRequest(.invalidURL))
        }
        let response = try await sender.read(
            GetWellknownSupport(), scope: .anonymous(host), options: Self.options(trace: trace, remote: nil, caching: .off)
        ).value
        return ServerSupport(response)
    }

    /// A short-lived OpenID token that proves the user's identity to a third party, which verifies it with the
    /// homeserver's federation API. The token is for the one party that asked for it and goes nowhere else.
    package func requestOpenIdToken(trace: TraceID = .random()) async throws(NetworkFailure) -> OpenIdTokenResponse {
        try await sender.send(
            RequestOpenIdToken(userId: device.user, content: JSONObject()), scope: device.scope, options: SendOptions(trace: trace)
        ).value
    }

    /// Stores `filter` on the server and returns the ID that names it, for sync requests that cannot carry the
    /// filter inline.
    package func defineFilter(_ filter: DefineFilterRequest, trace: TraceID = .random()) async throws(NetworkFailure) -> FilterID {
        let response = try await sender.send(DefineFilter(userId: device.user, request: filter), scope: device.scope, options: SendOptions(trace: trace)).value
        guard let identifier = try? FilterID(response.filterId) else {
            throw Self.missing("filter.filter_id")
        }
        return identifier
    }

    /// The filter the server holds under `identifier`.
    package func filter(_ identifier: FilterID, trace: TraceID = .random()) async throws(NetworkFailure) -> GetFilter.Response {
        try await sender.read(
            GetFilter(userId: device.user, filterId: identifier), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
        ).value
    }
}

/// A pusher another client registered, as the settings list shows it.
package struct PusherSummary: Sendable, Equatable {
    /// The kind: `http`, `email`, or whatever the server reports.
    package let kind: String
    /// The application's identifier.
    package let appId: String
    /// The application's name, for people.
    package let appName: UserText
    /// The device's name, for people.
    package let deviceName: UserText
    /// The language notifications are sent in.
    package let language: String

    /// A summary from its parts.
    package init(kind: String, appId: String, appName: UserText, deviceName: UserText, language: String) {
        self.kind = kind
        self.appId = appId
        self.appName = appName
        self.deviceName = deviceName
        self.language = language
    }

    /// The pusher an answer lists. The push key stays behind: a list never needs it, and it identifies a device.
    init(_ pusher: GetPushersResponsePushers) {
        self.init(
            kind: pusher.kind, appId: pusher.appId, appName: UserText(pusher.appDisplayName), deviceName: UserText(pusher.deviceDisplayName),
            language: pusher.lang)
    }
}

/// How to reach the people who run the user's homeserver.
package struct ServerSupport: Sendable, Equatable {
    /// The contacts the server lists.
    package let contacts: [SupportContact]
    /// A web page with support information, when the server has one.
    package let page: String?

    /// Support information from its parts.
    package init(contacts: [SupportContact], page: String?) {
        self.contacts = contacts
        self.page = page
    }

    /// The information an answer states.
    init(_ response: GetWellknownSupportResponse) {
        self.init(contacts: (response.contacts ?? []).map(SupportContact.init), page: response.supportPage)
    }
}

/// One way to contact a server's administrators.
package struct SupportContact: Sendable, Equatable {
    /// The contact's role.
    package let role: SupportRole
    /// The Matrix user to write to, when the contact has one.
    package let user: UserId?
    /// The email address to write to, when the contact has one.
    package let email: String?

    /// A contact from its parts.
    package init(role: SupportRole, user: UserId?, email: String?) {
        self.role = role
        self.user = user
        self.email = email
    }

    /// The contact an answer lists.
    init(_ contact: GetWellknownSupportResponseContacts) {
        let role: SupportRole =
            switch contact.role {
            case .mRoleAdmin: .administrator
            case .mRoleSecurity: .security
            case .unknown(let text): .other(text)
            }
        self.init(role: role, user: contact.matrixId, email: contact.emailAddress)
    }
}

/// What a support contact is for.
package enum SupportRole: Sendable, Hashable {
    /// General administration (`m.role.admin`).
    case administrator
    /// Security reports (`m.role.security`).
    case security
    /// A role this build does not know, as the server wrote it.
    case other(String)
}
