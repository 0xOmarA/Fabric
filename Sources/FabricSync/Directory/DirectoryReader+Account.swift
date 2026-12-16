package import FabricAPI
package import FabricCore
internal import FabricE2EE

extension DirectoryReader {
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
