package import FabricAPI
package import FabricCore
package import FabricE2EE
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// What the room-administration kinds read and call outside their payloads: the account's device, the request
/// coordinator, and the store's readers, change feed and clock for the one readiness wait of the settings
/// migration.
///
/// ```swift
/// let context = RoomAdminContext(device: own, sender: coordinator, readers: readers, feed: feed)
/// ```
package struct RoomAdminContext: Sendable {
    /// The device the requests are sent for.
    package let device: OwnDevice
    /// The request coordinator.
    package let sender: any RequestSender
    /// Snapshots for readiness waits.
    package let readers: ReaderPool
    /// The in-process change feed the readiness wait follows.
    package let feed: ChangeFeed
    /// The clock of readiness bounds.
    package let time: TimeSource
    /// The account's identity session, which a third-party invitation takes its identity server and token from.
    package let identity: IdentityReach

    /// A context from its parts.
    package init(
        device: OwnDevice, sender: any RequestSender, readers: ReaderPool, feed: ChangeFeed, time: TimeSource = .system,
        identity: IdentityReach = .notComposed
    ) {
        self.device = device
        self.sender = sender
        self.readers = readers
        self.feed = feed
        self.time = time
        self.identity = identity
    }
}

/// The requests of `sync.roomAdmin` and the reads that confirm their effects.
///
/// Where the server may refuse with the code that also means "already so" (an alias that already points at the
/// room, an alias that is already gone), `send` reads the effect back before it reports the refusal, the way
/// `MembershipKind` settles a membership: the effect existing means the request is done, whatever code said
/// otherwise. Every other refusal is the failure it says.
struct RoomAdminRequests: Sendable {
    /// The device the requests are sent for.
    let device: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender
    /// The account's identity session.
    let identity: IdentityReach

    /// Sends the request of `action`; a third-party invitation first takes the identity server's credentials from the
    /// session, and a refusal of the session ends it with its code before any request.
    func send(_ action: RoomAdminAction, trace: TraceID) async throws(RemoteFailure) -> RoomAdminAnswer {
        let credentials: InviteCredentials
        if case .inviteByThirdParty(_, let invitee) = action {
            credentials = .identity(try await IdentityInviteCredentials.credentials(for: invitee.identityServer, from: identity, trace: trace))
        } else {
            credentials = .notNeeded
        }
        let reply: RoomAdminReply
        do {
            reply = try await issue(action, credentials: credentials, trace: trace)
        } catch {
            return try await settle(rejection: error, of: action, trace: trace)
        }
        switch reply {
        case .accepted:
            return .done
        case .replacement(let text):
            guard let room = try? RoomId(text) else {
                throw .classified(.protocolViolation)
            }
            return .upgraded(room)
        }
    }

    /// The one request of `action`, a third-party invitation's with the identity server's `credentials`.
    private func issue(_ action: RoomAdminAction, credentials: InviteCredentials, trace: TraceID) async throws(NetworkFailure) -> RoomAdminReply {
        let scope = device.scope
        let options = SendOptions(trace: trace)
        switch action {
        case .publishAlias(let alias, let room):
            _ = try await sender.send(SetRoomAlias(roomAlias: alias, request: SetRoomAliasRequest(roomId: room)), scope: scope, options: options)
        case .removeAlias(let alias, _):
            _ = try await sender.send(DeleteRoomAlias(roomAlias: alias), scope: scope, options: options)
        case .setDirectoryVisibility(let room, let visibility):
            let wire: SetRoomVisibilityOnDirectoryRequestVisibility =
                switch visibility {
                case .listed: .public
                case .unlisted: .private
                }
            _ = try await sender.send(
                SetRoomVisibilityOnDirectory(roomId: room, request: SetRoomVisibilityOnDirectoryRequest(visibility: wire)), scope: scope, options: options)
        case .reportEvent(let room, let event, let reason):
            _ = try await sender.send(
                ReportEvent(roomId: room, eventId: event, request: ReportEventRequest(reason: reason.text)), scope: scope, options: options)
        case .reportRoom(let room, let reason):
            _ = try await sender.send(ReportRoom(roomId: room, request: ReportRoomRequest(reason: reason)), scope: scope, options: options)
        case .reportUser(let user, let reason):
            _ = try await sender.send(ReportUser(userId: user, request: ReportUserRequest(reason: reason)), scope: scope, options: options)
        case .upgradeRoom(let room, let version, let creators):
            let request = UpgradeRoomRequest(newVersion: version, additionalCreators: creators.isEmpty ? nil : creators.map(\.rawValue))
            return .replacement(try await sender.send(UpgradeRoom(roomId: room, request: request), scope: scope, options: options).value.replacementRoom)
        case .inviteByThirdParty(let room, let invitee):
            guard case .identity(let identity) = credentials else {
                throw .localFault(.missingIdentityToken)
            }
            _ = try await sender.send(InviteBy3PID(roomId: room, request: invitee.request(with: identity)), scope: scope, options: options)
        }
        return .accepted
    }

    /// Settles a failed request: a definitive rejection of an alias request whose effect already holds is done;
    /// anything else is the failure it was. A refusal of a guest's token (`M_GUEST_ACCESS_FORBIDDEN`, the request coordinator's
    /// own before sending or a server's) means no effect can exist, so nothing is read back (ES 1.3.7, 1.4.7).
    private func settle(rejection failure: NetworkFailure, of action: RoomAdminAction, trace: TraceID) async throws(RemoteFailure) -> RoomAdminAnswer {
        guard case .rejected(let kind, _) = failure, kind != .guestAccessForbidden else {
            throw RemoteFailure(failure)
        }
        switch action {
        case .publishAlias, .removeAlias:
            switch await readBack(action, trace: trace) {
            case .present(let answer): return answer
            case .absent, .indeterminate(.permanent): throw RemoteFailure(failure)
            case .indeterminate(let readBack): throw .classified(readBack)
            }
        case .setDirectoryVisibility, .reportEvent, .reportRoom, .reportUser, .upgradeRoom, .inviteByThirdParty:
            throw RemoteFailure(failure)
        }
    }

    /// Reads the effect of `action` back. A report and an invitation leave nothing a client can read, so their
    /// read-back says "absent" and a lost one is sent again. Removing an alias is done once the alias no longer points
    /// at the room, including when it was given to another room meanwhile, whose alias must stay.
    func readBack(_ action: RoomAdminAction, trace: TraceID) async -> VerificationOutcome<RoomAdminAnswer> {
        let options = ReadOptions(base: SendOptions(trace: trace))
        switch action {
        case .publishAlias(let alias, let room):
            return await aliasTarget(alias, options: options, judging: { $0 == room ? .present(.done) : .absent }, ifMissing: { .absent })
        case .removeAlias(let alias, let room):
            return await aliasTarget(alias, options: options, judging: { $0 == room ? .absent : .present(.done) }, ifMissing: { .present(.done) })
        case .setDirectoryVisibility(let room, let visibility):
            return await listing(of: room, visibility, options: options)
        case .upgradeRoom(let room, _, _):
            return await tombstone(of: room, options: options)
        case .reportEvent, .reportRoom, .reportUser, .inviteByThirdParty:
            return .absent
        }
    }

    /// Reads where `alias` points and judges it.
    private func aliasTarget(
        _ alias: RoomAlias, options: ReadOptions, judging judge: (RoomId?) -> VerificationOutcome<RoomAdminAnswer>,
        ifMissing missing: () -> VerificationOutcome<RoomAdminAnswer>
    ) async -> VerificationOutcome<RoomAdminAnswer> {
        do {
            return judge(try await sender.read(GetRoomIdByAlias(roomAlias: alias), scope: device.scope, options: options).value.roomId)
        } catch .rejected(_, status: 404) {
            return missing()
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
    }

    /// Reads the room's directory visibility.
    private func listing(of room: RoomId, _ wanted: DirectoryVisibility, options: ReadOptions) async -> VerificationOutcome<RoomAdminAnswer> {
        let served: DirectoryVisibility?
        do {
            let response = try await sender.read(GetRoomVisibilityOnDirectory(roomId: room), scope: device.scope, options: options).value
            switch response.visibility {
            case .public?: served = .listed
            case .private?: served = .unlisted
            case .unknown?, nil: served = nil
            }
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        return served == wanted ? .present(.done) : .absent
    }

    /// Reads the room's tombstone event: the room that replaced it, when it has been replaced, and whether the
    /// user sent it. Only the user's own tombstone leads to the user's join of the replacement; one that another
    /// user sent (or whose sender is not stated) is answered as `replacedByOther`. No tombstone (404), or none this
    /// account may read (403, as tuwunel answers a guest's read of the missing state), means the upgrade did not happen
    /// as far as the account can tell, so the request goes out and its own answer decides; a 403 used to leave the
    /// intent failed with no code and without ever sending the request (CR-W12-61).
    private func tombstone(of room: RoomId, options: ReadOptions) async -> VerificationOutcome<RoomAdminAnswer> {
        guard let type = try? EventType("m.room.tombstone") else {
            return .indeterminate(.localFault)
        }
        let received: Received<JSONValue>
        do {
            received = try await sender.read(
                GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(""), format: .event), scope: device.scope, options: options)
        } catch .rejected(_, status: 404), .rejected(_, status: 403) {
            return .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard case .object(let event) = received.value, case .object(let content)? = event["content"],
            case .string(let text)? = content["replacement_room"], let replacement = try? RoomId(text)
        else {
            return .absent
        }
        guard case .string(let sender)? = event["sender"], sender == device.user.rawValue else {
            return .present(.replacedByOther(replacement))
        }
        return .present(.upgraded(replacement))
    }
}

/// What the request of an action answered, before it is checked.
private enum RoomAdminReply {
    /// The server accepted the request.
    case accepted
    /// The server named the room that replaced the upgraded one, as text.
    case replacement(String)
}
