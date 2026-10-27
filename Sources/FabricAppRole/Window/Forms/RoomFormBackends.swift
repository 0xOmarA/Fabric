package import FabricAPI
internal import FabricPresentation
package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricSync
internal import Foundation
package import FabricUI
package import FabricWork
internal import os

/// The backends of the room forms (ES 1.8.1, 1.8.8; DC 12.1): File › New Room, File › Join Room and Room › Room Info
/// carry out what the user submits as commands of the shown account, recorded in its inbox through whichever process
/// owns it (backbone 3.4), and follow them through the account's change feed. Nothing here reaches the network except
/// the directory search, an idempotent read through the request coordinator.
///
/// ```swift
/// let model = CreateRoomModel(creator: RoomFormBackends(surface: surface, sender: sender).creator)
/// ```
nonisolated package struct RoomFormBackends: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed, which the relay keeps moving whoever owns the store.
    private let feed: ChangeFeed
    /// The directory reader of the account's device.
    private let directory: DirectoryReader

    /// The backends of an account whose user is `user`, submitting through `commands`, following through `readers` and
    /// `feed`, searching the directory through `directory`.
    package init(user: UserId, commands: any CommandSubmitter, readers: ReaderPool, feed: ChangeFeed, directory: DirectoryReader) {
        self.user = user
        self.commands = commands
        self.readers = readers
        self.feed = feed
        self.directory = directory
    }

    /// File › New Room.
    package var creator: any RoomCreating {
        CommandRoomCreator(commands: commands, follower: IntentFollower(readers: readers, feed: feed))
    }

    /// File › Join Room for an account whose token is of `access`: a guest's refusals are worded for a guest, and a
    /// server that will not show a guest its directory says so (ES 1.4.7).
    package func rooms(access: TokenAccess) -> any RoomDirectorySearching {
        DirectoryRooms(
            directory: directory, commands: commands, access: access, server: user.server,
            joins: JoinWatch(readers: readers, feed: feed, own: user, access: access))
    }

    /// Room › Room Info.
    package var settings: any RoomSettingsEditing {
        CommandRoomSettings(commands: commands)
    }

    /// The settings of `room` as the store holds them, or that they cannot be read.
    package func currentSettings(of room: RoomId) async -> RoomSettingsReading {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> RoomSettingsReading in
                guard case .content = try facts.state("m.room.create", of: room, in: snapshot) else {
                    return .unavailable
                }
                let name = try Self.text("m.room.name", member: "name", of: room, facts: facts, in: snapshot)
                let topic = try Self.text("m.room.topic", member: "topic", of: room, facts: facts, in: snapshot)
                let rule = try Self.text("m.room.join_rules", member: "join_rule", of: room, facts: facts, in: snapshot)
                let history: RoomHistory =
                    switch try facts.historyVisibility(of: room, in: snapshot) {
                    case .known(.invited): .invited
                    case .known(.joined): .joined
                    case .known(.worldReadable): .worldReadable
                    case .known(.shared), .known(.unknown), .confirmedAbsent, .unknown, .unavailable: .shared
                    }
                let encrypted: Bool =
                    switch try facts.encryption(of: room, in: snapshot) {
                    case .encrypted: true
                    case .unencrypted, .unknown: false
                    }
                let guests: RoomGuests =
                    switch try RoomGuestAccess.read(of: room, in: snapshot) {
                    case .known(.canJoin): .allowed
                    case .known(.forbidden), .known(.unrecognised), .confirmedAbsent, .unknown, .unavailable: .notAllowed
                    }
                return .settings(
                    RoomSettings(name: name, topic: topic, joinRule: Self.joinRule(rule), history: history, encrypted: encrypted, guests: guests))
            }.value
        } catch {
            Log.ui.error("a room's settings could not be read: \(String(describing: error), privacy: .public)")
            return .unavailable
        }
    }

    /// The string `member` of the room's state `type`, empty when absent.
    private static func text(
        _ type: String, member: String, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> String {
        guard case .content(let view) = try facts.state(type, of: room, in: snapshot) else {
            return ""
        }
        return (try? view.decode(String.self, at: JSONKey(member))) ?? ""
    }

    /// The form's join rule of the stated rule (knock and restricted rooms are shown as the closest the form offers).
    private static func joinRule(_ rule: String) -> RoomJoinRule {
        switch rule {
        case "public": .publicRoom
        case "knock", "knock_restricted": .knock
        default: .invite
        }
    }
}

/// What reading a room's settings found.
nonisolated package enum RoomSettingsReading: Sendable, Equatable {
    /// The settings.
    case settings(RoomSettings)
    /// The room's state is not in the store, or the store cannot be read now.
    case unavailable
}

/// File › New Room: `sync.createRoom`, followed until the intent names the room it created.
nonisolated private struct CommandRoomCreator: RoomCreating {
    /// The account's commands.
    let commands: any CommandSubmitter
    /// Follows the creation's intent.
    let follower: IntentFollower

    /// Submits the creation and waits until the room exists or the creation failed; the form bounds the wait.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome {
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(try RoomCommands.command(CreateRoomCommand(request: Self.request(for: spec)), lane: .independent))
        } catch {
            Log.ui.error("a room creation could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
        switch await follower.createdRoom(of: IntentID(receipt.id)) {
        case .created(let room): return .created(room)
        case .ended(let failure): return .failed(failure)
        }
    }

    /// The request of `spec`: private rooms as private chats (encrypted unless switched off), public ones as public
    /// chats published under their address, spaces with the space room type.
    static func request(for spec: CreateRoomSpec) -> CreateRoomRequest {
        var state: [CreateRoomRequestInitialState] = []
        if spec.encrypted {
            state.append(CreateRoomRequestInitialState(type: "m.room.encryption", stateKey: "", content: JSONContent.object(["algorithm": "m.megolm.v1.aes-sha2"])))
        }
        let creation: JSONObject? = spec.isSpace ? JSONContent.object(["type": "m.space"]) : nil
        switch spec.visibility {
        case .publicRoom:
            return CreateRoomRequest(
                visibility: .public, roomAliasName: spec.addressLocalPart, name: spec.name, topic: spec.topic, invite: spec.invitees,
                creationContent: creation, initialState: state, preset: .publicChat)
        case .privateRoom:
            return CreateRoomRequest(
                visibility: .private, roomAliasName: spec.addressLocalPart, name: spec.name, topic: spec.topic, invite: spec.invitees,
                creationContent: creation, initialState: state, preset: .privateChat)
        }
    }
}

/// File › Join Room: the server's public directory through the account's device, and `sync.membership` joins and
/// knocks on the room's lane, so one made offline completes by itself. Each room's join rule decides what is sent
/// (`DirectoryJoinAction`, the rule the preview pane shares): a join, a knock (`POST /knock/{roomId}` with the user's
/// message as its `reason`), or nothing for a room that needs an invitation.
///
/// A join or knock is followed for `outcomeWait`: one the server answers in that time ends joined, knocked or refused
/// (worded for the account's access, ES 1.4.7), and one still waiting (offline, retrying) is reported queued. A
/// `knock_restricted` room's join applies its `restricted` rule (`_index.md` "Join rules"); when the server refuses it
/// with `M_FORBIDDEN` (the user is in none of the allowed rooms), the answer offers the room's `knock` rule instead.
nonisolated private struct DirectoryRooms: RoomDirectorySearching {
    /// How long a join is followed before it is reported queued.
    static let outcomeWait = Duration.seconds(10)

    /// The directory reader.
    let directory: DirectoryReader
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's token access.
    let access: TokenAccess
    /// The account's homeserver, whose directory a guest lists when the query names no server.
    let server: ServerName
    /// Follows a queued join.
    let joins: JoinWatch

    /// One page of the directory; a guest's token-less list the server refuses is the directory hidden from guests,
    /// not a session problem (ES 1.4.7).
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let page = try await directory.publicRooms(PublicRoomsQuery(search: text.isEmpty ? nil : text, server: query.server, limit: 30, since: since))
            return .page(
                DirectoryPage(
                    rooms: page.rooms.map { room in
                        PublicRoomSummary(
                            id: room.id, name: room.name, topic: room.topic, alias: room.alias, memberCount: Int(clamping: room.joinedMembers),
                            worldReadable: room.worldReadable, joinRule: room.joinRule, guestAccess: room.guestsCanJoin ? .canJoin : .otherOrUnknown)
                    }, nextBatch: page.next))
        } catch {
            if case .guest = access, GuestTokenlessRefusal.refusesTokenlessRead(error) {
                return .hiddenFromGuests(query.server ?? server)
            }
            return .failed(.connection(ConnectionNotice(error)))
        }
    }

    /// Queues the join or knock `action` gives and follows it for `outcomeWait`; the room appears in the list once a
    /// sync carries it. A room that needs an invitation sends nothing.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        let via = server.map { [$0] } ?? []
        let joins = joins
        switch action {
        case .join, .joinRestricted, .joinRestrictedOrKnock:
            return await submit(.join(via: via), of: room, reason: reason) { intent in
                switch await joins.end(of: intent, in: room.id, known: room.guestAccess) {
                case .joined: .joined
                case .refused(let refusal): Self.answer(refusal, of: action)
                case .stoppedWaiting: .queued
                }
            }
        case .knock:
            return await submit(.knock(via: via), of: room, reason: reason) { intent in
                switch await joins.knockEnd(of: intent, in: room.id, known: room.guestAccess) {
                case .knocked: .knocked
                case .joined: .joined
                case .refused(let refusal): .refused(refusal)
                case .stoppedWaiting: .queued
                }
            }
        case .needsInvitation:
            return .needsInvitation
        }
    }

    /// Queues `request` for `room` with `reason` on the room's lane and answers what `follow` makes of its intent, or
    /// queued once `outcomeWait` passed first.
    private func submit(
        _ request: MembershipAction, of room: PublicRoomSummary, reason: StatedReason, follow: @escaping @Sendable (IntentID) async -> DirectoryJoinAnswer
    ) async -> DirectoryJoinAnswer {
        let receipt: CommandReceipt
        do {
            let membership = MembershipCommand(room: room.id, action: request, reason: reason)
            receipt = try await commands.submit(try RoomCommands.command(membership, lane: .serial(.room(room.id))))
        } catch {
            Log.ui.error("a join or knock could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
        let intent = IntentID(receipt.id)
        return await withTaskGroup(of: DirectoryJoinAnswer.self) { group in
            group.addTask {
                await follow(intent)
            }
            group.addTask {
                try? await Task.sleep(for: Self.outcomeWait)
                return .queued
            }
            let first = await group.next() ?? .queued
            group.cancelAll()
            return first
        }
    }

    /// The answer to a refused join of a room whose join rule gave `action`: a `knock_restricted` room's restricted join
    /// refused with `M_FORBIDDEN` leaves its `knock` rule to try, so the answer offers it; any other refusal is the
    /// refusal.
    static func answer(_ refusal: JoinRefusal, of action: DirectoryJoinAction) -> DirectoryJoinAnswer {
        guard case .joinRestrictedOrKnock = action, case .rejected(let code) = refusal.reason, MatrixErrorKind.payloadFree(code: code.rawValue) == .forbidden
        else {
            return .refused(refusal)
        }
        return .knockOffered(refusal)
    }
}

/// Room › Room Info: each change is one `sync.setState` on the room's lane.
nonisolated private struct CommandRoomSettings: RoomSettingsEditing {
    /// The account's commands.
    let commands: any CommandSubmitter

    /// Queues `change`.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        do {
            let command = try Self.state(of: change, in: room)
            _ = try await commands.submit(try RoomCommands.command(command, lane: .serial(.room(room))))
            return .applied
        } catch {
            Log.ui.error("a room setting could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
    }

    /// The state event of `change`; guest access is DC's own command (`RoomGuestAccess.command(in:)`).
    private static func state(of change: RoomSettingChange, in room: RoomId) throws(CommandSubmitFailure) -> SetStateCommand {
        let type: String
        let member: JSONKey
        let value: JSONValue
        switch change {
        case .guests(let guests): return try guestAccess(guests, in: room)
        case .name(let name): (type, member, value) = ("m.room.name", "name", .string(name))
        case .topic(let topic): (type, member, value) = ("m.room.topic", "topic", .string(topic))
        case .joinRule(.invite): (type, member, value) = ("m.room.join_rules", "join_rule", "invite")
        case .joinRule(.publicRoom): (type, member, value) = ("m.room.join_rules", "join_rule", "public")
        case .joinRule(.knock): (type, member, value) = ("m.room.join_rules", "join_rule", "knock")
        case .history(.invited): (type, member, value) = ("m.room.history_visibility", "history_visibility", "invited")
        case .history(.joined): (type, member, value) = ("m.room.history_visibility", "history_visibility", "joined")
        case .history(.shared): (type, member, value) = ("m.room.history_visibility", "history_visibility", "shared")
        case .history(.worldReadable): (type, member, value) = ("m.room.history_visibility", "history_visibility", "world_readable")
        case .enableEncryption: (type, member, value) = ("m.room.encryption", "algorithm", "m.megolm.v1.aes-sha2")
        }
        let content = JSONObject(members: [JSONObject.Member(key: member, value: value)])
        do {
            return SetStateCommand(room: room, eventType: try EventType(type), stateKey: StateKey(""), content: content)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(type) is not a valid state type")))
        }
    }
}

extension CommandRoomSettings {
    /// The `m.room.guest_access` command that lets guests join or keeps them out.
    private static func guestAccess(_ guests: RoomGuests, in room: RoomId) throws(CommandSubmitFailure) -> SetStateCommand {
        let access: RoomGuestAccess =
            switch guests {
            case .allowed: .canJoin
            case .notAllowed: .forbidden
            }
        do {
            return try access.command(in: room)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.guest_access is not a valid state type")))
        }
    }
}

/// Builds the content objects of the window's commands.
nonisolated enum JSONContent {
    /// An object of `pairs`, in order.
    static func object(_ pairs: KeyValuePairs<JSONKey, JSONValue>) -> JSONObject {
        JSONObject(members: pairs.map { JSONObject.Member(key: $0.key, value: $0.value) })
    }
}

/// Builds the window's commands.
nonisolated enum RoomCommands {
    /// `payload` as a command of the interface on `lane`.
    static func command<Payload: CommandPayload>(_ payload: Payload, lane: Lane) throws(CommandSubmitFailure) -> Command {
        do {
            return try Command(payload, lane: lane, origin: .ui)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(Payload.kind) declares invalid payload versions")))
        }
    }
}

/// Follows an intent the window's command created, through the account's change feed: each commit the feed carries
/// reads the intent again, so the answer comes with the commit that made it, whichever process owns the store.
nonisolated package struct IntentFollower: Sendable {
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed

    /// A follower over `readers` and `feed`.
    package init(readers: ReaderPool, feed: ChangeFeed) {
        self.readers = readers
        self.feed = feed
    }

    /// The room the creation intent `intent` (`sync.createRoom` or `sync.openDM`) made, or that it ended without one;
    /// returns `ended` when the calling task is cancelled.
    package func createdRoom(of intent: IntentID) async -> CreationEnd {
        let subscription = feed.subscribeToEveryCommit()
        while !Task.isCancelled {
            switch await read(intent) {
            case .created(let room): return .created(room)
            case .ended(let failure): return .ended(failure)
            case .running: break
            }
            var iterator = subscription.wakeups.makeAsyncIterator()
            guard await iterator.next() != nil else {
                return .ended(.connection(.cancelled))
            }
            _ = subscription.drain()
        }
        return .ended(.connection(.cancelled))
    }

    /// Where the creation stands in the store now.
    private func read(_ intent: IntentID) async -> CreationProgress {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> CreationProgress in
                switch try RoomCreations.room(of: intent, in: snapshot) {
                case .known(let room):
                    return .created(room)
                case .confirmedAbsent, .unknown, .unavailable:
                    guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
                        return .running
                    }
                    switch header.state {
                    case .failed: return .ended(Self.failure(of: header.terminalReason))
                    case .cancelled: return .ended(.connection(.cancelled))
                    case .pending, .awaitingObservation, .parked, .succeeded: return .running
                    }
                }
            }.value
        } catch {
            Log.ui.error("a creation could not be read: \(String(describing: error), privacy: .public)")
            return .running
        }
    }

    /// What a failed intent's terminal reason tells the user: the server's refusal keeps its code.
    private static func failure(of reason: ReasonColumn<TerminalReason>) -> RoomAdminFailure {
        switch reason {
        case .known(.rejected(let code)): .connection(.refused(MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code)))
        case .known(.gaveUp): .connection(.noAnswer)
        case .known(.cancelled): .connection(.cancelled)
        case .known(.localFault), .known(.concurrentEditing), .known(.preconditionFailed), .absent, .unreadable: .connection(.internalFault)
        }
    }
}

/// How a creation ended.
nonisolated package enum CreationEnd: Sendable, Equatable {
    /// The room exists.
    case created(RoomId)
    /// The creation failed, was cancelled, or nobody waits any more.
    case ended(RoomAdminFailure)
}

/// Where a creation stands.
nonisolated private enum CreationProgress: Sendable {
    /// The room exists.
    case created(RoomId)
    /// The intent failed or was cancelled.
    case ended(RoomAdminFailure)
    /// Not imported yet, or still running.
    case running
}
