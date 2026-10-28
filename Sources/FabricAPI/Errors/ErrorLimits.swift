package import FabricCore
package import FabricJSON
package import Foundation

/// What `M_USER_LIMIT_EXCEEDED` says about the limit the account reached (client-server API "Standard error response",
/// v1.18): the page that explains it and whether it can be raised. The send pipeline keeps it with a refused message, so
/// the limit's link survives a restart (DC 12.3 `failed`; CR-W6-16).
///
/// The spec requires `info_uri` and lets `can_upgrade` default to `false`. Neither member ever fails the error: a missing
/// or malformed `can_upgrade` is a hard limit, and an `info_uri` that is missing, malformed or not an absolute `http` or
/// `https` URL is absent, because the URI is shown to the user as a link.
///
/// ```swift
/// if case .rejected(.userLimitExceeded(let limit), _) = failure, case .page(let url) = limit.info { offer(url) }
/// ```
package struct UserLimit: Sendable, Hashable {
    /// The server's page about the limit.
    package let info: LimitInfo
    /// Whether the limit can be raised.
    package let upgrade: LimitUpgrade

    /// A limit from its parts.
    package init(info: LimitInfo, upgrade: LimitUpgrade) {
        self.info = info
        self.upgrade = upgrade
    }

    /// Reads `info_uri` and `can_upgrade` from an error body's members, or from the row a refused send stored them in.
    package init(members: JSONView) {
        let text = try? members.decodeOptional(String.self, at: "info_uri")
        info = text.flatMap { $0 }.map(LimitInfo.init(text:)) ?? .absent
        let raisable = try? members.decodeOptional(Bool.self, at: "can_upgrade")
        upgrade = raisable == .some(.some(true)) ? .raisable : .hard
    }

    /// `info_uri` and `can_upgrade` as members, for a stored row; an absent page writes no `info_uri`.
    package var jsonMembers: [JSONObject.Member] {
        var members: [JSONObject.Member] = []
        if case .page(let url) = info {
            members.append(JSONObject.Member(key: "info_uri", value: .string(url.absoluteString)))
        }
        members.append(JSONObject.Member(key: "can_upgrade", value: .bool(upgrade == .raisable)))
        return members
    }
}

/// The page a user limit links to, kept only when it is safe to open as a link.
package enum LimitInfo: Sendable, Hashable {
    /// An absolute `http` or `https` URL.
    case page(URL)
    /// The server sent none, or one with another scheme or that does not parse.
    case absent

    /// The page of `text`: only an absolute `http` or `https` URL with a host is kept.
    package init(text: String) {
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = components.host, !host.isEmpty, let url = components.url
        else {
            self = .absent
            return
        }
        self = .page(url)
    }
}

/// Whether the limit a user reached can be raised (`can_upgrade`).
package enum LimitUpgrade: Sendable, Hashable {
    /// The server says this limit can be increased, for example by changing the account's plan.
    case raisable
    /// A hard limit: `can_upgrade` was `false` or absent.
    case hard
}

/// What `M_RESOURCE_LIMIT_EXCEEDED` says (client-server API "Standard error response"): the server reached a limit on
/// its resources, whom to contact about it and the server's own sentence. The account's health fact, the sync engine's
/// health and a refused send keep it (DC 6.3, 12.3; PN 1.10.1 `resourceLimited`; CR-W6-16).
///
/// The spec requires `admin_contact`; a missing or malformed one is absent rather than failing the error.
package struct ResourceLimit: Sendable, Hashable {
    /// `admin_contact`, as the server sent it (a URI the presentation opens only for `mailto:` and `https:`).
    package let adminContact: UserText?
    /// The error's `error` text.
    package let message: ServerMessage?

    /// A limit from its parts.
    package init(adminContact: UserText?, message: ServerMessage?) {
        self.adminContact = adminContact
        self.message = message
    }

    /// Reads `admin_contact` and `error` from an error body's members, or from the row a refused send stored them in.
    package init(members: JSONView) {
        adminContact = (try? members.decodeOptional(UserText.self, at: "admin_contact")).flatMap { $0 }
        message = (try? members.decodeOptional(ServerMessage.self, at: "error")).flatMap { $0 }
    }

    /// `admin_contact` and `error` as members, each only when present.
    package var jsonMembers: [JSONObject.Member] {
        [
            adminContact.map { JSONObject.Member(key: "admin_contact", value: $0.jsonValue()) },
            message.map { JSONObject.Member(key: "error", value: $0.jsonValue()) },
        ]
        .compactMap { $0 }
    }
}
