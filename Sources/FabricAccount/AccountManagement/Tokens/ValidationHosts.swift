package import FabricAPI
internal import Foundation

/// The hosts a validation code may be sent to: the user's homeserver, the identity server its `.well-known`
/// declares and its OAuth authorisation server, the only servers Fabric ever contacts (ES 1.4.3). A `submit_url`
/// is admitted only over `https` to one of those hosts, or over plain `http` to the homeserver's own address when
/// the homeserver itself is a local insecure server (N11), so a code typed for the user's server is never handed
/// to a host the server's answer merely named.
///
/// ```swift
/// let hosts = ValidationHosts(profile)
/// hosts.admits(try EndpointURL("https://matrix.example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token"))  // true
/// ```
package struct ValidationHosts: Sendable, Hashable {
    /// The homeserver; the submission goes out under its anonymous scope.
    package let homeserver: HomeserverURL
    /// The lower-cased host names an `https` submit URL may use.
    private let secureHosts: Set<String>

    /// The hosts of `homeserver`, of the identity server `identityServer` (when one is declared) and of the
    /// authorisation server `issuer` (when the server delegates to one).
    package init(homeserver: HomeserverURL, identityServer: IdentityServerURL?, issuer: String?) {
        self.homeserver = homeserver
        let hosts = [homeserver.url.host(), identityServer?.url.host(), issuer.flatMap { URL(string: $0)?.host() }]
        secureHosts = Set(hosts.compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
    }

    /// The hosts of a discovered server: its base URL, the identity server of its `.well-known` and the issuer of
    /// its authorisation-server metadata.
    package init(_ profile: HomeserverProfile) {
        let identityServer: IdentityServerURL? =
            switch profile.identityServer {
            case .none: nil
            case .declared(let url): url
            }
        let issuer: String? =
            switch profile.auth {
            case .oauth(let metadata, _): metadata.issuer
            case .legacy: nil
            }
        self.init(homeserver: profile.baseURL, identityServer: identityServer, issuer: issuer)
    }

    /// Whether a code may be submitted to `url`.
    package func admits(_ url: EndpointURL) -> Bool {
        guard let components = URLComponents(string: url.text), let scheme = components.scheme?.lowercased(),
            let host = components.host?.lowercased(), !host.isEmpty, components.user == nil, components.password == nil
        else {
            return false
        }
        switch scheme {
        case "https":
            return secureHosts.contains(host)
        case "http":
            switch homeserver {
            case .secure:
                return false
            case .insecureLocal(let base):
                return host == base.host()?.lowercased() && components.port == base.port
            }
        default:
            return false
        }
    }
}
