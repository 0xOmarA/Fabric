package import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol

/// Peeking into a world-readable room without joining it (`peeking_events.yaml`, `room_initial_sync.yaml`,
/// `room_previews.md`, DC 9.9).
///
/// The first read asks the room's `initialSync` for its recent events and state in one answer. A server that does
/// not serve that deprecated endpoint answers `M_UNRECOGNIZED` or 404, and the peek then reads the same two things
/// through `/messages` and `/state`, which every server serves to a user who may see a world-readable room, and so
/// does a server that refuses a guest `initialSync` (`M_GUEST_ACCESS_FORBIDDEN`) although the specification lists it
/// among the guest endpoints; tuwunel answers a guest's `initialSync` with 200 (EI T6), so there the first read
/// serves. A room
/// the user may not see is the server's `M_FORBIDDEN`, not a peek of nothing. Later events come from `/events`
/// with the `end` token of the previous read; a peek read through `/messages` has no such token (its tokens are
/// for paging back through history), so it ends there and the preview shows a snapshot.
extension DirectoryReader {
    /// The newest `limit` events and the state of `room`, for a user who is not a member.
    package func peek(_ room: RoomId, limit: Int64 = 30, trace: TraceID = .random()) async throws(NetworkFailure) -> RoomPeek {
        let options = Self.options(trace: trace, remote: nil, caching: .off)
        do {
            let response = try await sender.read(RoomInitialSync(roomId: room), scope: device.scope, options: options).value
            return RoomPeek(events: response.messages?.chunk ?? [], state: response.state ?? [], end: response.messages?.end)
        } catch .rejected(.unrecognized, status: _) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        } catch .rejected(.notFound, status: 404) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        } catch .rejected(.guestAccessForbidden, status: _) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        }
    }

    /// The events that arrived after `token`, as `/events?room_id=` shows them to a user who is not a member.
    /// The server holds the request open for `wait` when nothing new has arrived.
    package func peekNext(_ room: RoomId, after token: String, wait: Duration, trace: TraceID = .random()) async throws(NetworkFailure) -> RoomPeek {
        let options = Self.options(trace: trace, remote: nil, caching: .off)
        let response = try await sender.read(PeekEvents(roomId: room, from: token, serverTimeout: wait), scope: device.scope, options: options).value
        return RoomPeek(events: response.chunk ?? [], state: [], end: response.end)
    }

    /// The same two things as `initialSync`, read through `/messages` backwards from the live end and `/state`.
    private func peekThroughHistory(_ room: RoomId, limit: Int64, options: ReadOptions) async throws(NetworkFailure) -> RoomPeek {
        // Neither read needs the other's result. Keep the preview private until both have succeeded
        // and cancel the sibling on rejection, including when the server keeps one request open.
        let result = await withTrackedTaskGroup(in: Activity.current, of: PeekPart.self) { group -> Result<RoomPeek, NetworkFailure> in
            group.addTask("directory.peek.messages") {
                do throws(NetworkFailure) {
                    let request = GetRoomEvents(roomId: room, dir: .b, limit: limit)
                    return .messages(try await sender.read(request, scope: device.scope, options: options).value.chunk)
                } catch {
                    return .failed(error)
                }
            }
            group.addTask("directory.peek.state") {
                do throws(NetworkFailure) {
                    return .state(try await sender.read(GetRoomState(roomId: room), scope: device.scope, options: options).value)
                } catch {
                    return .failed(error)
                }
            }
            var events: [ReceivedEvent]?
            var state: [ReceivedEvent]?
            while let part = await group.next() {
                switch part {
                case .messages(let chunk): events = chunk
                case .state(let values): state = values
                case .failed(let failure):
                    group.cancelAll()
                    return .failure(failure)
                }
            }
            guard let events, let state else { return .failure(.cancelled) }
            return .success(RoomPeek(events: events.reversed(), state: state, end: nil))
        }
        return try result.get()
    }

    /// The fallback's two independent reads.
    private enum PeekPart: Sendable {
        case messages([ReceivedEvent])
        case state([ReceivedEvent])
        case failed(NetworkFailure)
    }
}

/// A summary a guest's server refused to read without a token (DC 9.10, ES 1.4.7): `room_summary` goes without a token
/// for a guest, and a server may refuse it (`M_MISSING_TOKEN`, 401); the preview then builds the summary from the
/// room's state, which `guest_access.md` lists and a world-readable room answers.
extension DirectoryReader {
    /// What `target` looks like to someone who has not joined it. Preview failures are not cached so Try Again reads
    /// from the server again. Room IDs can use the room’s readable state when the summary route is unavailable.
    package func previewSummary(of target: RoomOrAlias, via: [ServerName], trace: TraceID = .random()) async throws(NetworkFailure)
        -> RoomPreviewSummary
    {
        do {
            return try await summary(of: target, via: via, trace: trace, cacheFailures: false)
        } catch {
            let summaryFailure = error
            guard case .room(let room) = target else { throw summaryFailure }
            let canReadState: Bool
            if case .rejected(.unrecognized, _) = summaryFailure {
                canReadState = true
            } else {
                canReadState = Self.refusesTokenlessRead(summaryFailure)
            }
            guard canReadState else { throw summaryFailure }
            let options = Self.options(trace: trace, remote: nil, caching: .off)
            let state = try await sender.read(GetRoomState(roomId: room), scope: device.scope, options: options).value
            return RoomPreviewSummary(room: room, state: state)
        }
    }

    /// Whether a server refused a read because it went without a token: `M_MISSING_TOKEN`, or a 401 that names no
    /// rejected token (a token the server rejects is an authentication failure, never this).
    static func refusesTokenlessRead(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .rejected(.missingToken, _), .rejected(_, status: 401): true
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
            .protocolViolation, .cancelled, .localFault:
            false
        }
    }
}

extension RoomPreviewSummary {
    /// The summary the state events `state` of `room` give: its name, topic, canonical alias, join rule, guest access,
    /// whether its history is world-readable, its joined members, avatar, type and version. The own membership is not
    /// told (the state read is not about the reader).
    init(room: RoomId, state: [ReceivedEvent]) {
        var contents: [String: JSONView] = [:]
        var joined: Int64 = 0
        for received in state {
            guard let document = try? JSONDocument.parse(received.event.raw.bytes), let type = try? document.root.decode(String.self, at: "type"),
                let key = try? document.root.decode(String.self, at: "state_key"), let content = try? document.root.member("content")
            else {
                continue
            }
            if type == "m.room.member" {
                if (try? content.decode(String.self, at: "membership")) == "join" {
                    joined += 1
                }
            } else if key.isEmpty {
                contents[type] = content
            }
        }
        let text = { (type: String, member: String) in try? contents[type]?.decode(String.self, at: JSONKey(member)) }
        self.init(
            id: room, name: text("m.room.name", "name").map(UserText.init), topic: text("m.room.topic", "topic").map(UserText.init),
            alias: text("m.room.canonical_alias", "alias").flatMap { try? RoomAlias($0) }, joinedMembers: joined,
            worldReadable: text("m.room.history_visibility", "history_visibility") == "world_readable",
            guestsCanJoin: text("m.room.guest_access", "guest_access") == "can_join", avatar: text("m.room.avatar", "url").flatMap { try? MxcUri($0) },
            joinRule: text("m.room.join_rules", "join_rule").map { JoinRule(wireValue: $0) }, allowedRooms: [],
            roomType: text("m.room.create", "type"), roomVersion: text("m.room.create", "room_version"), membership: nil)
    }
}
