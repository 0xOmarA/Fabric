package import FabricAPI
package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricProtocol

/// The idempotent reads of the room directory, aliases and room previews (DC 9.9, `directory.yaml`,
/// `list_public_rooms.yaml`, `room_summary.yaml`): every answer is held in memory by the caller and nothing is
/// written to the account store, so browsing a directory or previewing a room never creates membership.
///
/// Reads go through the coordinator's `read`, so they share one flight per request and a remote server that keeps
/// failing is not asked again at once: the directory of another server and a room summary carry their negative
/// cache keys (backbone 4.6). The caller owns retries.
///
/// ```swift
/// let reader = DirectoryReader(device: own, sender: coordinator)
/// let page = try await reader.publicRooms(PublicRoomsQuery(search: "swift", server: nil, limit: 30, since: nil))
/// ```
package struct DirectoryReader: Sendable {
    /// The device the requests are sent for.
    let device: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender
    /// Where the server's versions come from, for the reads only some servers serve (the room summary).
    let versions: DirectoryVersions

    /// A reader sending for `device` through `sender`, asking the server's `/versions` when a gated read needs it.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.init(device: device, sender: sender, versions: .askServer)
    }

    /// A reader sending for `device` through `sender` that learns the server's versions from `versions`.
    package init(device: OwnDevice, sender: any RequestSender, versions: DirectoryVersions) {
        self.device = device
        self.sender = sender
        self.versions = versions
    }

    /// One page of a server's public room directory. A search text or a bridged network uses the filtered `POST` (the
    /// `GET` carries neither), a plain listing of Matrix rooms the `GET`; a page of another server's directory is asked
    /// of that server through the user's homeserver.
    package func publicRooms(_ query: PublicRoomsQuery, trace: TraceID = .random()) async throws(NetworkFailure) -> PublicRoomsPage {
        let options = Self.options(trace: trace, remote: query.server, caching: query.server.map { .key(.publicRooms($0)) } ?? .off)
        let response: PublicRoomsResponse
        let search = query.search.flatMap { $0.isEmpty ? nil : $0 }
        if search != nil || query.network != .matrixOnly {
            let (all, instance): (Bool?, String?) =
                switch query.network {
                case .matrixOnly: (nil, nil)
                case .allNetworks: (true, nil)
                case .instance(let id): (nil, id)
                }
            let request = QueryPublicRoomsRequest(
                limit: query.limit, since: query.since, filter: search.map { QueryPublicRoomsRequestFilter(genericSearchTerm: $0) }, includeAllNetworks: all,
                thirdPartyInstanceId: instance)
            response = try await sender.read(QueryPublicRooms(server: query.server, request: request), scope: device.scope, options: options).value
        } else {
            response = try await sender.read(GetPublicRooms(limit: query.limit, since: query.since, server: query.server), scope: device.scope, options: options).value
        }
        return PublicRoomsPage(
            rooms: response.chunk.map(PublicRoom.init), next: response.nextBatch, previous: response.prevBatch, estimatedTotal: response.totalRoomCountEstimate)
    }

    /// The room `alias` points at, with the servers that know it. An alias nobody holds is the server's
    /// `M_NOT_FOUND`; an answer without a room is a protocol violation.
    package func resolve(_ alias: RoomAlias, trace: TraceID = .random()) async throws(NetworkFailure) -> ResolvedAlias {
        let options = Self.options(trace: trace, remote: alias.server, caching: .off)
        let response = try await sender.read(GetRoomIdByAlias(roomAlias: alias), scope: device.scope, options: options).value
        guard let room = response.roomId else {
            throw Self.missing("directory.alias.room_id")
        }
        return ResolvedAlias(room: room, servers: response.servers ?? [])
    }

    /// The aliases the user's homeserver holds for `room`.
    package func localAliases(of room: RoomId, trace: TraceID = .random()) async throws(NetworkFailure) -> [RoomAlias] {
        try await sender.read(GetLocalAliases(roomId: room), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value.aliases
    }

    /// Whether the user's homeserver lists `room` in its public directory.
    package func visibility(of room: RoomId, trace: TraceID = .random()) async throws(NetworkFailure) -> DirectoryVisibility {
        let response = try await sender.read(
            GetRoomVisibilityOnDirectory(roomId: room), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
        ).value
        switch response.visibility {
        case .public?: return .listed
        case .private?: return .unlisted
        case .unknown?, nil: throw Self.missing("directory.visibility")
        }
    }

    /// What `target` looks like to someone who has not joined it. `via` names servers to ask when the user's
    /// homeserver knows nothing of the room; a failed lookup is remembered under the target's negative cache key.
    ///
    /// The request follows the server (DESIGN 3.15's summary gate): `GET /v1/room_summary` on a server advertising
    /// v1.15 or later, MSC3266's unstable path on one that lists only `im.nheko.summary`, and nothing on any other,
    /// which reads as the `M_UNRECOGNIZED` 404 a server gives for an endpoint it does not serve, so the preview takes its
    /// no-summary path without a request the server would refuse.
    package func summary(
        of target: RoomOrAlias, via: [ServerName], trace: TraceID = .random(), cacheFailures: Bool = true
    ) async throws(NetworkFailure) -> RoomPreviewSummary {
        let remote: ServerName? =
            switch target {
            case .alias(let alias): alias.server
            case .room: via.first
            }
        let options = Self.options(trace: trace, remote: remote, caching: cacheFailures ? .key(.roomSummary(target)) : .off)
        let servers = via.isEmpty ? nil : via
        switch RoomSummaryRoute(try await supportedVersions(trace: trace)) {
        case .stable:
            return RoomPreviewSummary(try await sender.read(GetRoomSummary(roomIdOrAlias: target, via: servers), scope: device.scope, options: options).value)
        case .unstable:
            return RoomPreviewSummary(
                unstable: try await sender.read(GetRoomSummaryUnstable(roomIdOrAlias: target, via: servers), scope: device.scope, options: options).value)
        case .notServed:
            throw .rejected(.unrecognized, status: 404)
        }
    }

    /// The server's versions: the recorded ones when the source knows them, else the server's `/versions`.
    func supportedVersions(trace: TraceID) async throws(NetworkFailure) -> SupportedVersions {
        if case .recorded(let source) = versions, case .known(let known) = await source.supportedVersions() {
            return known
        }
        return try await sender.read(GetVersions(), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
    }

    /// The options of a read the user waits for.
    static func options(trace: TraceID, remote: ServerName?, caching: NegativeCaching) -> ReadOptions {
        let dependency: RemoteDependency = remote.map { .remoteServer($0) } ?? .homeserverOnly
        return ReadOptions(base: SendOptions(dependency: dependency, trace: trace), negativeCaching: caching)
    }

    /// A 2xx answer that lacks what the specification requires of it.
    static func missing(_ rule: String) -> NetworkFailure {
        .protocolViolation(.malformed(JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))))
    }
}

/// Where a directory reader learns which versions the server advertises.
package enum DirectoryVersions: Sendable {
    /// From the server's `/versions`, asked when a gated read needs it.
    case askServer
    /// From the facts a store recorded (`/versions` of the account's last refresh); the server is asked only while the
    /// source knows nothing.
    case recorded(any SupportedVersionsReading)
}

/// The versions a server advertises as an account's stored facts know them.
package protocol SupportedVersionsReading: Sendable {
    /// The versions last recorded, or why they are not known.
    func supportedVersions() async -> Knowledge<SupportedVersions>
}
