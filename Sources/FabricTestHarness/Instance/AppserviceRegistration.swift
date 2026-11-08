package import Foundation

/// Whether the instance loads an application service registration (ES 1.13.1), so the third-party lookups
/// (`third_party_lookup.yaml`) reach a bridge the test controls instead of answering empty lists.
package enum AppserviceSupport: Sendable, Hashable {
    /// No application service: every third-party lookup answers what a server without bridges answers.
    case none
    /// One registration, written as a YAML file into the instance's `appservice_dir`, the way an operator
    /// installs a bridge.
    case registered(AppserviceRegistration)
}

/// One application service registration (application service API, "Registration"), with the bridge it names
/// served by a fixture on `127.0.0.1` that the test started before the instance.
///
/// tuwunel reads the registration at startup; its third-party routes then forward each lookup of a declared
/// protocol to `url` under `/_matrix/app/v1/thirdparty/...`, authorised with `hsToken`.
package struct AppserviceRegistration: Sendable, Hashable {
    /// The registration's ID, also the file name.
    package let id: String
    /// Where tuwunel sends the bridge's requests.
    package let url: URL
    /// The token the bridge would use towards the homeserver.
    package let asToken: String
    /// The token the homeserver authorises its requests to the bridge with.
    package let hsToken: String
    /// The localpart of the bridge's own user.
    package let senderLocalpart: String
    /// The third-party protocols the bridge declares; only these are forwarded to it.
    package let protocols: [String]
    /// The users the application service may act as.
    package let users: AppserviceUsers

    /// A registration from its parts; the tokens default to fixed test values, which nothing outside the test reads,
    /// and the service claims no user unless `users` names some.
    package init(
        id: String, url: URL, protocols: [String], senderLocalpart: String = "fixturebridge", asToken: String = "fabric-test-as-token",
        hsToken: String = "fabric-test-hs-token", users: AppserviceUsers = .none
    ) {
        self.id = id
        self.url = url
        self.asToken = asToken
        self.hsToken = hsToken
        self.senderLocalpart = senderLocalpart
        self.protocols = protocols
        self.users = users
    }

    /// The registration YAML: flow style, every string quoted, so no value is read as another YAML type. The alias
    /// and room namespaces are empty; the user namespace is empty unless `users` shares one, so by default the bridge
    /// claims nothing and receives no transactions.
    var yaml: String {
        let protocolList = protocols.map(Self.quoted).joined(separator: ", ")
        let userList: String =
            switch users {
            case .none: ""
            case .shared(let regex): "{\(Self.quoted("exclusive")): false, \(Self.quoted("regex")): \(Self.quoted(regex))}"
            }
        return [
            "id: \(Self.quoted(id))",
            "url: \(Self.quoted(url.absoluteString))",
            "as_token: \(Self.quoted(asToken))",
            "hs_token: \(Self.quoted(hsToken))",
            "sender_localpart: \(Self.quoted(senderLocalpart))",
            "rate_limited: false",
            "protocols: [\(protocolList)]",
            "namespaces:",
            "  users: [\(userList)]",
            "  aliases: []",
            "  rooms: []",
        ].joined(separator: "\n") + "\n"
    }

    /// A YAML double-quoted scalar.
    private static func quoted(_ text: String) -> String {
        let escaped = text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

/// The users an application service registration claims (application service API, "Registration": `namespaces.users`).
package enum AppserviceUsers: Sendable, Hashable {
    /// None: the service acts only as its own sender.
    case none
    /// The users whose IDs match `regex`, non-exclusively: they still register and act on their own, and the service
    /// may also act as any of them with `user_id` (and, for an event, set its `origin_server_ts` with `ts`).
    case shared(regex: String)
}

/// A file the instance needs beside its configuration, written before tuwunel starts.
struct ConfigurationFile: Sendable, Equatable {
    /// Where it goes.
    let location: URL
    /// Its text.
    let text: String
}
