package import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricJSON

/// The third-party networks a homeserver bridges (`third_party_lookup.yaml`, `third_party_networks.md`): the
/// protocols its application services serve and the rooms and users they can look up, for the directory's network
/// browser. Every request is an idempotent read held in memory. A lookup the server answers 404 found nothing
/// (`third_party_lookup.yaml`: "No portal rooms were found", "The Matrix User ID was not found"), so it reads as an
/// empty answer, never as a failure.
extension DirectoryReader {
    /// The protocols the homeserver bridges, by protocol ID.
    package func thirdPartyNetworks(trace: TraceID = .random()) async throws(NetworkFailure) -> [ThirdPartyNetwork] {
        let protocols = try await sender.read(GetProtocols(), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
        return protocols.entries.map { ThirdPartyNetwork(id: $0.key.rawValue, metadata: $0.value) }.sorted { $0.id < $1.id }
    }

    /// One protocol's description.
    package func thirdPartyNetwork(_ id: String, trace: TraceID = .random()) async throws(NetworkFailure) -> ThirdPartyNetwork {
        ThirdPartyNetwork(
            id: id,
            metadata: try await sender.read(
                GetProtocolMetadata(protocol: id), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
            ).value)
    }

    /// The rooms of protocol `id` that match `fields`, such as `{"channel": "#swift"}`.
    package func thirdPartyLocations(in id: String, matching fields: [String: String], trace: TraceID = .random()) async throws(NetworkFailure)
        -> [ThirdPartyLocation]
    {
        try await Self.emptyWhenNotFound { () async throws(NetworkFailure) in
            try await sender.read(
                QueryLocationByProtocol(protocol: id, fields: Self.map(fields)), scope: device.scope,
                options: Self.options(trace: trace, remote: nil, caching: .off)
            ).value
        }
    }

    /// The rooms the bridges know under the third-party `alias`.
    package func thirdPartyLocations(forAlias alias: String, trace: TraceID = .random()) async throws(NetworkFailure) -> [ThirdPartyLocation] {
        try await Self.emptyWhenNotFound { () async throws(NetworkFailure) in
            try await sender.read(QueryLocationByAlias(alias: alias), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
        }
    }

    /// The users of protocol `id` that match `fields`.
    package func thirdPartyUsers(in id: String, matching fields: [String: String], trace: TraceID = .random()) async throws(NetworkFailure)
        -> [ThirdPartyUser]
    {
        try await Self.emptyWhenNotFound { () async throws(NetworkFailure) in
            try await sender.read(
                QueryUserByProtocol(protocol: id, fields: Self.map(fields)), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
            ).value
        }
    }

    /// The users the bridges know under the third-party user ID `userId`.
    package func thirdPartyUsers(forUserId userId: String, trace: TraceID = .random()) async throws(NetworkFailure) -> [ThirdPartyUser] {
        try await Self.emptyWhenNotFound { () async throws(NetworkFailure) in
            try await sender.read(QueryUserByID(userid: userId), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
        }
    }

    /// What `lookup` answers, an empty list when the server answered 404: the lookups' "not found" is no results.
    private static func emptyWhenNotFound<Element: Sendable>(_ lookup: () async throws(NetworkFailure) -> [Element]) async throws(NetworkFailure)
        -> [Element]
    {
        do {
            return try await lookup()
        } catch {
            guard case .rejected(_, status: 404) = error else {
                throw error
            }
            return []
        }
    }

    /// The search fields as the request's JSON map; nothing to search by sends none.
    private static func map(_ fields: [String: String]) -> JSONMap<String>? {
        fields.isEmpty ? nil : JSONMap(Dictionary(uniqueKeysWithValues: fields.map { (JSONKey($0.key), $0.value) }))
    }
}

/// One bridged protocol with its description.
package struct ThirdPartyNetwork: Sendable, Equatable {
    /// The protocol ID, such as `irc`.
    package let id: String
    /// What the server says about it.
    package let metadata: ThirdPartyProtocol

    /// A network from its parts.
    package init(id: String, metadata: ThirdPartyProtocol) {
        self.id = id
        self.metadata = metadata
    }
}
