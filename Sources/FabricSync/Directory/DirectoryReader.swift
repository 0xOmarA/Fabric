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

    /// A reader sending for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// One page of a server's public room directory. A search text uses the filtered `POST`, a plain listing the
    /// `GET`; a page of another server's directory is asked of that server through the user's homeserver.
    package func publicRooms(_ query: PublicRoomsQuery, trace: TraceID = .random()) async throws(NetworkFailure) -> PublicRoomsPage {
        let options = Self.options(trace: trace, remote: query.server, caching: query.server.map { .key(.publicRooms($0)) } ?? .off)
        let response: PublicRoomsResponse
        if let search = query.search, !search.isEmpty {
            let request = QueryPublicRoomsRequest(limit: query.limit, since: query.since, filter: QueryPublicRoomsRequestFilter(genericSearchTerm: search))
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
    package func summary(of target: RoomOrAlias, via: [ServerName], trace: TraceID = .random()) async throws(NetworkFailure) -> RoomPreviewSummary {
        let remote: ServerName? =
            switch target {
            case .alias(let alias): alias.server
            case .room: via.first
            }
        let options = Self.options(trace: trace, remote: remote, caching: .key(.roomSummary(target)))
        return RoomPreviewSummary(
            try await sender.read(GetRoomSummary(roomIdOrAlias: target, via: via.isEmpty ? nil : via), scope: device.scope, options: options).value)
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
