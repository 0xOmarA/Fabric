package import FabricCore

/// The resident servers a join or a knock by room ID is routed through (`POST /join/{roomIdOrAlias}`,
/// `POST /knock/{roomIdOrAlias}`), under the one query parameter name the account's server understands (CR-W14-24, N05).
///
/// `joining.yaml` and `knocking.yaml` add `via` in v1.12; the v1.12 changelog deprecates the older `server_name`
/// (MSC4156) and the v1.14 changelog removes it (MSC4213). A server that advertises nothing from v1.12 knows only
/// `server_name`, and a server that advertises v1.12 or later reads `via`, so the servers travel under exactly one of the
/// two names, never both: the two cases are the only shapes a request can take.
///
/// ```swift
/// let routing = JoinRouting(servers: [tombstoneSender.server], advertised: facts.versions)
/// let join = JoinRoom(roomIdOrAlias: .room(room), servers: routing)
/// ```
package enum JoinRouting: Sendable, Hashable {
    /// `?via=a&via=b`: a server that advertises v1.12 or later.
    case via([ServerName])
    /// `?server_name=a&server_name=b`: a server that advertises no version from v1.12, or whose versions are not known.
    case serverName([ServerName])

    /// The first specification version whose servers read `via` (`joining.yaml` `x-addedInMatrixVersion: "1.12"`).
    package static let viaVersion = MatrixVersion(major: 1, minor: 12)

    /// The routing of `servers` for a server whose advertised versions are `advertised`; `nil` when there are no
    /// servers, so the request carries neither parameter. Unknown versions take the spec-minimum name, `server_name`,
    /// which every server before v1.14 reads: the versions are recorded at sign-in and on every facts refresh, so the
    /// case is a store that never recorded them, and one choice for it keeps every join of that account alike.
    package init?(servers: [ServerName], advertised: Knowledge<SupportedVersions>) {
        guard !servers.isEmpty else {
            return nil
        }
        switch advertised {
        case .known(let versions) where versions.advertises(atLeast: Self.viaVersion): self = .via(servers)
        case .known, .confirmedAbsent, .unknown, .unavailable: self = .serverName(servers)
        }
    }

    /// The servers, in order.
    package var servers: [ServerName] {
        switch self {
        case .via(let servers), .serverName(let servers): servers
        }
    }

    /// The query parameter name the servers travel under.
    package var parameterName: String {
        switch self {
        case .via: "via"
        case .serverName: "server_name"
        }
    }

    /// One query item per server, in order, under `parameterName`.
    package var queryItems: [QueryItem] {
        servers.map { QueryItem(name: parameterName, value: $0.rawValue) }
    }
}
