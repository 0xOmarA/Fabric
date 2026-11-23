package import FabricAPI
package import FabricAccount
package import FabricPresentation
package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricMedia
internal import FabricNet
package import FabricProtocol
package import FabricRuntime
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
/// let model = CreateRoomModel(creator: RoomFormBackends(surface: surface, sender: sender).creator, time: time)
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
    /// The account's owner, which takes a refused room setting off the room's lane once read.
    private let owner: OwnerAccess
    /// The directory reader of the account's device.
    private let directory: DirectoryReader
    /// The account's media, whose preparer stages a room photo the user chose.
    private let media: AccountMedia
    /// Times how long File › Join Room follows a join before it reports it queued (`DirectoryRooms.outcomeWait`): the
    /// process's continuous clock, or a clock a test moves so the answer never depends on how fast a server answers.
    private let outcomeClock: any Clock<Duration>

    /// The backends of an account whose user is `user`, submitting through `commands`, following through `readers` and
    /// `feed`, searching the directory through `directory`, staging room photos through `media`, and bounding a
    /// directory join's wait on `outcomeClock`.
    package init(
        user: UserId, commands: any CommandSubmitter, readers: ReaderPool, feed: ChangeFeed, owner: OwnerAccess, directory: DirectoryReader,
        media: AccountMedia, outcomeClock: any Clock<Duration>
    ) {
        self.user = user
        self.commands = commands
        self.readers = readers
        self.feed = feed
        self.owner = owner
        self.directory = directory
        self.media = media
        self.outcomeClock = outcomeClock
    }

    /// The same backends with a directory join's wait timed on `clock` (CR-W12-69 (6)): a test that drives the clock
    /// tells "queued" apart from a server's answer by moving it, and one that never moves it gets the server's answer
    /// however long the server takes, with no race against a real-time bound.
    package func timingJoins(on clock: any Clock<Duration>) -> RoomFormBackends {
        RoomFormBackends(
            user: user, commands: commands, readers: readers, feed: feed, owner: owner, directory: directory, media: media, outcomeClock: clock)
    }

    /// File › New Room.
    package var creator: any RoomCreating {
        CommandRoomCreator(user: user, commands: commands, readers: readers, follower: IntentFollower(readers: readers, feed: feed), identity: nil)
    }

    /// File › New Room, inviting email addresses through `identity` (DESIGN 3.17.4).
    package func creator(inviting identity: AccountIdentity) -> any RoomCreating {
        CommandRoomCreator(user: user, commands: commands, readers: readers, follower: IntentFollower(readers: readers, feed: feed), identity: identity)
    }

    /// The joined-space choices for New Group or Room, including nested spaces.
    func spacesGrantingAccess(locale: Locale) async -> [ScopeSpace] {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                let ids = try snapshot.query(RoomCreationSpacesQuery.joined, NoBindings()).compactMap { try? RoomId($0) }
                var choices: [ScopeSpace] = []
                for id in ids {
                    guard case .summarised(let summary) = try RoomSummaryRead.summary(of: id, in: snapshot) else { continue }
                    let name = RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
                    choices.append(ScopeSpace(id: id, name: name, photo: summary.avatar))
                }
                return choices
            }.value
        } catch {
            Log.ui.error("joined spaces could not be read before New Group or Room: \(cases: error)")
            return []
        }
    }

    /// Whether the account may add a new room to `space` (`m.space.child` at its level, `SpacePlacement`), so New Group
    /// or Room offers its Add to the space switch; false when the space's rules cannot be read.
    package func mayAddRooms(to space: RoomId) async -> Bool {
        let placement = SpacePlacement(user: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try placement.refusalOfNewChild(in: space, in: snapshot) }.value == nil
        } catch {
            Log.ui.error("a space's rules could not be read before New Group or Room: \(cases: error)")
            return false
        }
    }

    /// The directory's bridged networks for an account of `capabilities` (W12.2, R048): a guest is not offered them
    /// (`thirdPartyLookup` is not on `guest_access.md`'s list, ES 1.4.7).
    package func bridgedNetworks(for capabilities: AccountCapabilities) -> BridgedNetworksAccess {
        switch capabilities.availability(of: .thirdPartyLookup) {
        case .offered: .available(BridgedNetworksModel(directory: directory))
        case .needsFullAccount: .needsFullAccount
        case .notOfferedByServer(let refusal): .notOfferedByServer(refusal)
        }
    }

    /// The join rules Room Settings may offer for `room`: its version's (`RoomJoinAccess.offered`); none beyond the rule
    /// in effect while the room's state cannot be read.
    package func joinRules(of room: RoomId) async -> [JoinRuleKind] {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [JoinRuleKind] in
                guard case .known(let access) = try facts.joinAccess(of: room, in: snapshot) else {
                    return []
                }
                return access.offered
            }.value
        } catch {
            Log.ui.error("a room's join rules could not be read: \(cases: error)")
            return []
        }
    }

    /// File › Join Room for an account whose token is of `access`: a guest's refusals are worded for a guest, and a
    /// server that will not show a guest its directory says so (ES 1.4.7).
    package func rooms(access: TokenAccess) -> any RoomDirectorySearching {
        DirectoryRooms(
            directory: directory, commands: commands, access: access, server: user.server, user: user, readers: readers,
            joins: JoinWatch(readers: readers, feed: feed, own: user, access: access), clock: outcomeClock)
    }

    /// Room › Room Info.
    package var settings: any RoomSettingsEditing {
        CommandRoomSettings(
            user: user, commands: commands, readers: readers, media: media, follower: IntentFollower(readers: readers, feed: feed),
            dismissal: FailedIntentDismissal(owner: owner))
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
                let rule: RoomJoinRule
                switch try facts.joinAccess(of: room, in: snapshot) {
                case .known(let access): rule = RoomJoinRule(access.rule)
                case .confirmedAbsent, .unknown, .unavailable: return .unavailable
                }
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
                let avatar: MxcUri?
                if case .content(let content) = try facts.state("m.room.avatar", of: room, in: snapshot) {
                    avatar = (try? RoomAvatarContent(json: content))?.url
                } else {
                    avatar = nil
                }
                let failedChange = try FailedEncryptionChange.failure(in: room, in: snapshot) != nil
                return .settings(
                    RoomSettings(
                        name: name, topic: topic, joinRule: rule, history: history, encrypted: encrypted, guests: guests, encryptionChangeFailed: failedChange,
                        avatar: avatar))
            }.value
        } catch {
            Log.ui.error("a room's settings could not be read: \(cases: error)")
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
}

/// Whether an account is offered the directory's bridged networks.
nonisolated package enum BridgedNetworksAccess: Sendable {
    /// The networks, through the account's directory reader.
    case available(BridgedNetworksModel)
    /// A guest is not offered them (ES 1.4.7).
    case needsFullAccount
    /// The server's policy does not offer them.
    case notOfferedByServer(ServerRefusal)
}

/// What reading a room's settings found.
nonisolated package enum RoomSettingsReading: Sendable, Equatable {
    /// The settings.
    case settings(RoomSettings)
    /// The room's state is not in the store, or the store cannot be read now.
    case unavailable
}

/// File › New Room: `sync.createRoom`, followed until the intent names the room it created (W12.1, W12.2).
///
/// The request follows the server (owner decisions 3 and 15): a room opened to a space's members or naming co-creators
/// is created in a room version the server lists with those features (`RoomCreationVersions`), and refused before
/// queueing when it lists none. A room created inside a space names the space as its canonical parent in its initial
/// state, and the command carries the space, so the creation intent itself queues the space's `m.space.child` once the
/// room exists (CR-W12-98), whether or not the form still waits; it is refused before queueing when the account may not
/// add rooms to the space (`SpacePlacement`).
nonisolated private struct CommandRoomCreator: RoomCreating {
    /// The account's user, whose server leads every `via`.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool, where the server facts and the space's rules are read.
    let readers: ReaderPool
    /// Follows the creation's intent.
    let follower: IntentFollower
    /// The account's identity features, which look up and invite email addresses; nil where New Room takes none.
    let identity: AccountIdentity?

    /// Submits the creation and waits until the room exists or the creation failed; the form bounds the wait.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome {
        if let topic = spec.topic, case .tooLong = RoomTopicLimit.check(topic) {
            return .refused(.topicTooLong(maximum: RoomTopicLimit.maximum))
        }
        let version = await creationVersions().choice(needing: RoomCreationRequests.features(of: spec))
        if case .notOffered = version {
            return .refused(.versionNotOffered)
        }
        if case .inSpace(let space) = spec.place, let refusal = await placementRefusal(in: space) {
            return .refused(.placement(refusal))
        }
        let request = RoomCreationRequests.request(for: spec, version: version, server: user.server)
        let receipt: CommandReceipt
        if spec.emailInvitees.isEmpty {
            do {
                receipt = try await commands.submit(try RoomCommands.command(CreateRoomCommand(request: request, place: spec.place, firstMessage: spec.firstMessage), lane: .independent))
            } catch {
                Log.ui.error("a room creation could not be recorded: \(cases: error)")
                return .failed(.storage)
            }
        } else {
            switch await recordWithAddresses(request, spec: spec) {
            case .some(let recorded): receipt = recorded
            case .none: return .refused(.emailInvitationsUnavailable)
            }
        }
        switch await follower.createdRoom(of: IntentID(receipt.id)) {
        case .created(let room):
            return .created(room)
        case .ended(let failure):
            return .failed(failure)
        }
    }

    /// Records the creation with its email invitees looked up at the account's identity server (`AddressInvitations`):
    /// the bound ones invited as Matrix users, the others by address; nil when nothing was recorded (no identity
    /// server, terms not accepted, a failed lookup), in which case nothing was sent to the homeserver.
    private func recordWithAddresses(_ request: CreateRoomRequest, spec: CreateRoomSpec) async -> CommandReceipt? {
        let addresses = spec.emailInvitees.compactMap { try? ThreePidAddress(email: $0) }
        guard let identity, let invitations = try? await identity.invitations() else {
            return nil
        }
        do throws(IdentityLookupFailure) {
            let creation = try await invitations.createRoom(request, place: spec.place, inviting: addresses, interaction: .none, trace: TraceID.random())
            guard case .recorded(let receipt) = creation.recorded else {
                return nil
            }
            return receipt
        } catch {
            Log.ui.notice("a room creation's email invitees could not be looked up: \(cases: error)")
            return nil
        }
    }

    /// The server's room versions as the store last recorded them; not read when the store cannot answer.
    private func creationVersions() async -> RoomCreationVersions {
        do {
            let facts = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            return RoomCreationVersions(capabilities: facts.values.capabilities)
        } catch {
            Log.ui.error("the server facts could not be read before a room creation: \(cases: error)")
            return RoomCreationVersions(capabilities: .unknown(.notYetLoaded))
        }
    }

    /// Why a new room cannot be added to `space`, or nil.
    private func placementRefusal(in space: RoomId) async -> SpacePlacementRefusal? {
        let placement = SpacePlacement(user: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try placement.refusalOfNewChild(in: space, in: snapshot) }.value
        } catch {
            Log.ui.error("a space's rules could not be read before a room creation: \(cases: error)")
            return nil
        }
    }
}

/// The `createRoom` request of New Room's spec (W12.1, W12.2; `create_room.yaml`), built in one place so tests read
/// exactly what the creator sends.
nonisolated package enum RoomCreationRequests {
    /// The selected access rule and additional creators determine the room-version features this request needs.
    package static func features(of spec: CreateRoomSpec) -> Set<RoomVersionFeature> {
        var features: Set<RoomVersionFeature> = []
        switch spec.joining {
        case .byVisibility: break
        case .requests: features.insert(.knocking)
        case .spaceMembers(_, let mayRequest): features.insert(mayRequest ? .knockRestrictedJoinRule : .restrictedJoinRule)
        }
        if !spec.coCreators.isEmpty {
            features.insert(.additionalCreators)
        }
        return features
    }

    /// The request of `spec` in `version` for an account on `server`: private rooms as private chats (encrypted unless
    /// switched off), public ones as public chats published under their address; spaces with the space room type and
    /// `events_default` 100 so their members cannot post (`spaces.md`, R023); a room opened to a space's members with
    /// that `restricted` rule in its initial state; a room created in a space naming it as its canonical parent; and
    /// co-creators as `additional_creators`.
    package static func request(for spec: CreateRoomSpec, version: CreationVersionChoice, server: ServerName) -> CreateRoomRequest {
        var state: [CreateRoomRequestInitialState] = []
        if spec.encrypted {
            state.append(CreateRoomRequestInitialState(type: "m.room.encryption", stateKey: "", content: JSONContent.object(["algorithm": "m.megolm.v1.aes-sha2"])))
        }
        let access: JoinRulesContent?
        switch spec.joining {
        case .byVisibility: access = nil
        case .requests: access = JoinRulesContent(joinRule: .knock)
        case .spaceMembers(let spaces, let mayRequest):
            let allowed = spaces.map { AllowCondition(type: .roomMembership, roomId: $0) }
            access = JoinRulesContent(joinRule: mayRequest ? .knockRestricted : .restricted, allow: allowed)
        }
        if let access, case .object(let content) = access.jsonValue() {
            state.append(CreateRoomRequestInitialState(type: "m.room.join_rules", stateKey: "", content: content))
        }
        if case .inSpace(let space) = spec.place {
            state.append(
                CreateRoomRequestInitialState(
                    type: "m.space.parent", stateKey: space.rawValue,
                    content: JSONContent.object(["via": .array([.string(server.rawValue)]), "canonical": true])))
        }
        var creation: [JSONObject.Member] = []
        if spec.isSpace {
            creation.append(JSONObject.Member(key: "type", value: "m.space"))
        }
        if !spec.coCreators.isEmpty {
            creation.append(JSONObject.Member(key: "additional_creators", value: .array(spec.coCreators.map { .string($0.rawValue) })))
        }
        let override: JSONObject? = spec.isSpace ? JSONContent.object(["events_default": 100]) : nil
        let roomVersion: String? =
            switch version {
            case .explicit(let known): known.rawValue
            case .serverDefault, .notOffered: nil
            }
        let (visibility, preset): (CreateRoomRequestVisibility, CreateRoomRequestPreset) =
            switch spec.visibility {
            case .publicRoom: (.public, .publicChat)
            case .privateRoom: (.private, .privateChat)
            }
        return CreateRoomRequest(
            visibility: visibility, roomAliasName: spec.addressLocalPart, name: spec.name.isEmpty ? nil : spec.name, topic: spec.topic, invite: spec.invitees,
            roomVersion: roomVersion, creationContent: creation.isEmpty ? nil : JSONObject(members: creation), initialState: state, preset: preset,
            powerLevelContentOverride: override)
    }
}

/// File › Join Room: the server's public directory through the account's device, and `sync.membership` joins and
/// knocks on the room's lane, so one made offline completes by itself. Each room's join rule decides what is sent
/// (`DirectoryJoinAction`, the rule the preview pane shares): a join, a knock (`POST /knock/{roomId}` with the user's
/// message as its `reason`), or nothing for a room that needs an invitation.
///
/// A join or knock is followed for `outcomeWait` on `clock`: one the server answers in that time ends joined, knocked or
/// refused (worded for the account's access, ES 1.4.7), and one still waiting (offline, retrying) is reported queued. A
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
    /// The account's user, whose own membership the rows show.
    let user: UserId
    /// The account's store.
    let readers: ReaderPool
    /// Follows a queued join.
    let joins: JoinWatch
    /// Times `outcomeWait`.
    let clock: any Clock<Duration>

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
                            worldReadable: room.worldReadable, joinRule: room.joinRule, guestAccess: room.guestsCanJoin ? .canJoin : .otherOrUnknown,
                            guestsCanJoin: room.guestsCanJoin)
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

    /// Withdraws the account's pending request to join `room`: a leave of its knock, queued on the room's lane
    /// (`knocking.md`: a knock is rescinded by leaving the room).
    func cancelRequest(_ room: PublicRoomSummary) async -> DirectoryJoinAnswer {
        do {
            _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room.id, action: .leave), lane: .serial(.room(room.id))))
            return .queued
        } catch {
            Log.ui.error("a request's withdrawal could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// The account's own standing in `rooms` as its store holds it: joined, asked to join, banned, or asked and refused.
    func standing(in rooms: [RoomId]) async -> [RoomId: DirectoryStanding] {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [RoomId: DirectoryStanding] in
                var found: [RoomId: DirectoryStanding] = [:]
                for room in Set(rooms) {
                    switch try facts.ownMembership(of: room, in: snapshot) {
                    case .known(.joined): found[room] = .joined
                    case .known(.knocked): found[room] = .requestPending
                    case .known(.banned): found[room] = .banned
                    case .known(.left):
                        if try facts.knockRefused(of: room, in: snapshot) {
                            found[room] = .requestRefused
                        }
                    default: break
                    }
                }
                return found
            }.value
        } catch {
            Log.ui.error("the account's standing in listed rooms could not be read: \(cases: error)")
            return [:]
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
            Log.ui.error("a join or knock could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
        let intent = IntentID(receipt.id)
        let activity = Activity.current
        let clock = OpenedClock(clock, activity: activity)
        return await withTrackedTaskGroup(in: activity, of: DirectoryJoinAnswer.self) { group in
            group.addTask("directory.joinOutcome") {
                await follow(intent)
            }
            group.addTask("directory.joinWait") {
                try? await clock.sleep(for: Self.outcomeWait)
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

/// Room › Room Info: each change is one `sync.setState` on the room's lane, but a new photo, which is staged the way the
/// composer stages an attachment (ES 1.5.7: ciphertext only, under the server's `m.upload.size`) and queued as one
/// `sync.setRoomPhoto` (DC 12.1). Removing the photo is `m.room.avatar` with empty content (`m.room.avatar.yaml`: "If
/// this property is not present, the room has no avatar").
///
/// A photo change reads the room's `RoomCapabilities` first (DC 9.7): when the account's power is known to be below the
/// `m.room.avatar` state level, nothing is staged or queued and the change ends `notPermitted` (R055). An unknown answer
/// queues it: the server is authoritative and the state may be partial.
///
/// A topic longer than `RoomTopicLimit` is refused before queueing, so `/topic`, which shares this editor, is limited
/// too (R060). A join rule is written as the event's whole content from the stored one (`RoomJoinAccess`), refused when
/// the room's version lacks it (R052).
nonisolated private struct CommandRoomSettings: RoomSettingsEditing {
    /// The account's user, whose power the capabilities read.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool, where the room's rules are read.
    let readers: ReaderPool
    /// The account's media, whose preparer stages a chosen photo.
    let media: AccountMedia
    /// Follows each state write to the server's answer.
    let follower: IntentFollower
    /// Takes a refused state write off the room's lane once its refusal was read.
    let dismissal: FailedIntentDismissal

    /// Uses the account's existing repository and the shared portrait subscription path.
    @MainActor func roomPhotoSource() -> (any RoomAvatarImages)? {
        RepositoryRoomAvatars(repository: media.repository, readers: readers)
    }

    /// Queues `change` and, for a state write, follows it until the server took or refused it (second audit S8): a
    /// refusal is the change's answer, so the tab says it and stops showing the value, and the refused write is taken
    /// off the room's lane, where it would hold the room's later sends (C54). A photo is queued as before.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        switch change {
        case .photo(let choice):
            if case .denied(let denial) = await avatarVerdict(in: room) {
                return .refused(.notPermitted(denial))
            }
            return await setPhoto(choice, in: room)
        case .removePhoto:
            if case .denied(let denial) = await avatarVerdict(in: room) {
                return .refused(.notPermitted(denial))
            }
        case .topic(let topic):
            if case .tooLong = RoomTopicLimit.check(topic) {
                return .refused(.topicTooLong(maximum: RoomTopicLimit.maximum))
            }
        case .joinRule(let rule):
            return await setJoinRule(rule, in: room)
        case .enableEncryption:
            // A person without the right is told at once and nothing is queued, so no hold is recorded (DC 9.4): the
            // room's messages go as before. An unknown answer queues it; the server decides, and its refusal ends the hold.
            if case .denied(let denial) = await stateVerdict("m.room.encryption", in: room) {
                return .refused(.notPermitted(denial))
            }
        case .name, .history, .guests:
            break
        case .retryEncryptionChange:
            return await queue(RetryEncryptionChangeCommand(room: room))
        case .keepUnencrypted:
            return await queue(KeepUnencryptedCommand(room: room))
        }
        let command: SetStateCommand
        do {
            command = try Self.state(of: change, in: room)
        } catch {
            Log.ui.error("a room setting could not be made: \(cases: error)")
            return .failed(.storage)
        }
        return await submitFollowing(command, in: room)
    }

    /// Follows `command` to the server's answer. Encryption changes run independently of the room's messages
    /// and keep their failed intent for the room's recovery actions.
    private func submitFollowing(_ command: SetStateCommand, in room: RoomId) async -> RoomSettingOutcome {
        let changesEncryption = SetStateKind.changesEncryption(command)
        let lane: Lane = changesEncryption ? .independent : .serial(.room(room))
        let intent: IntentID
        let bound: CommitSeq
        do {
            bound = try await readers.read { _ throws(StoreFailure) in }.version.commitSeq
            intent = IntentID(try await commands.submit(try RoomCommands.command(command, lane: lane)).id)
        } catch {
            Log.ui.error("a room setting could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
        switch await follower.end(of: intent, shownBy: StateWriteLanded(write: command, syncedAfter: bound)) {
        case .accepted, .stoppedWaiting:
            return .applied
        case .withdrawn:
            return .failed(.connection(.cancelled))
        case .failed(let failure):
            Log.ui.notice("a room setting was refused: \(cases: failure)")
            if !changesEncryption {
                await dismissal.dismiss(intent)
            }
            return .failed(failure)
        }
    }

    /// Stages the chosen image and queues `sync.setRoomPhoto`; a file that is not an image, or that the preparer refuses,
    /// leaves nothing staged. The preparer's thumbnail is not used (a room photo is shown from the image itself) and is
    /// deleted at once.
    private func setPhoto(_ choice: RoomPhotoChoice, in room: RoomId) async -> RoomSettingOutcome {
        let preparer = await media.preparers().attachments
        let prepared: PreparedAttachment
        do {
            switch try await preparer.prepare(.file(choice.file), name: choice.file.lastPathComponent, budget: .interface) {
            case .prepared(let made): prepared = made
            case .notAnImage: return .refused(.photoNotPrepared(.notAnImage))
            }
        } catch {
            return .refused(.photoNotPrepared(.preparation(MediaPreparationFailure(error))))
        }
        if case .staged(let thumbnail, _) = prepared.thumbnail {
            preparer.remove(thumbnail)
        }
        let dimensions: PhotoDimensions =
            switch prepared.geometry {
            case .pixels(let size): .pixels(width: Int64(size.width), height: Int64(size.height))
            case .none: .unmeasured
            }
        do {
            let command = SetRoomPhotoCommand(room: room, image: prepared.content, dimensions: dimensions)
            _ = try await commands.submit(try RoomCommands.command(command, lane: .serial(.room(room))))
            return .applied
        } catch {
            preparer.remove(prepared.content)
            Log.ui.error("a room photo could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// Queues the room's join rule `rule` as its whole `m.room.join_rules` content (`RoomJoinAccess`): the allow list of
    /// a restricted rule, the foreign conditions and other members of the event as stored; a rule the room's version
    /// lacks is refused before anything is queued (R052).
    private func setJoinRule(_ rule: RoomJoinRule, in room: RoomId) async -> RoomSettingOutcome {
        let facts = RoomFacts(account: user)
        let reading: Knowledge<RoomJoinAccess>
        do {
            reading = try await readers.read { snapshot throws(StoreFailure) in try facts.joinAccess(of: room, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's join rule could not be read: \(cases: error)")
            return .failed(.storage)
        }
        guard case .known(let access) = reading else {
            return .failed(.storage)
        }
        let command: SetStateCommand
        do {
            command = try access.command(setting: rule.access, in: room)
        } catch {
            switch error {
            case .notSupportedByVersion(let kind, _): return .refused(.joinRuleNotSupported(kind))
            case .invalidType: return .failed(.storage)
            }
        }
        return await submitFollowing(command, in: room)
    }

    /// Whether the room lets the account set its photo: not when its power is known to be below the `m.room.avatar` state
    /// level (`avatarVerdict`).
    func photoAllowed(in room: RoomId) async -> Bool {
        if case .denied = await avatarVerdict(in: room) {
            return false
        }
        return true
    }

    /// What the room's capabilities answer for writing `m.room.avatar` now; unknown when the store cannot be read.
    private func avatarVerdict(in room: RoomId) async -> CapabilityVerdict {
        await stateVerdict("m.room.avatar", in: room)
    }

    /// What the room's capabilities answer for writing the state `type` now; unknown when the store cannot be read.
    private func stateVerdict(_ typeName: String, in room: RoomId) async -> CapabilityVerdict {
        let facts = RoomFacts(account: user)
        do {
            let type = try EventType(typeName)
            return try await readers.read { snapshot throws(StoreFailure) in
                try facts.capabilities(of: room, in: snapshot).sendState(type, stateKey: "")
            }.value
        } catch {
            Log.ui.error("a room's rules could not be read before a state change: \(cases: error)")
            return .unknown(.power(.partialData))
        }
    }

    /// Queues one of the choices on a failed change of the room's encryption (DC 9.4), which are not state writes.
    private func queue<Payload: CommandPayload>(_ payload: Payload) async -> RoomSettingOutcome {
        do {
            _ = try await commands.submit(try RoomCommands.command(payload, lane: .independent))
            return .applied
        } catch {
            Log.ui.error("a choice on a failed encryption change could not be recorded: \(cases: error)")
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
        case .removePhoto, .photo: return try avatarRemoval(in: room)
        case .name(let name): (type, member, value) = ("m.room.name", "name", .string(name))
        case .topic(let topic): (type, member, value) = ("m.room.topic", "topic", .string(topic))
        case .joinRule: throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "a join rule is written whole by setJoinRule")))
        case .history(.invited): (type, member, value) = ("m.room.history_visibility", "history_visibility", "invited")
        case .history(.joined): (type, member, value) = ("m.room.history_visibility", "history_visibility", "joined")
        case .history(.shared): (type, member, value) = ("m.room.history_visibility", "history_visibility", "shared")
        case .history(.worldReadable): (type, member, value) = ("m.room.history_visibility", "history_visibility", "world_readable")
        case .enableEncryption, .retryEncryptionChange: (type, member, value) = ("m.room.encryption", "algorithm", "m.megolm.v1.aes-sha2")
        case .keepUnencrypted: throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "Keep Unencrypted writes no state")))
        }
        return try RoomSettingsStates.textCommand(type, member: member, value: value, in: room)
    }
}

extension CommandRoomSettings {
    /// The `m.room.avatar` command without `url`, which removes the photo; Use Monogram is the same write.
    private static func avatarRemoval(in room: RoomId) throws(CommandSubmitFailure) -> SetStateCommand {
        do {
            return SetStateCommand(room: room, eventType: try EventType("m.room.avatar"), stateKey: StateKey(""), content: JSONObject())
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.avatar is not a valid state type")))
        }
    }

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

/// Joined local spaces eligible for use in a room-creation allow list.
nonisolated private enum RoomCreationSpacesQuery: StoreQuery {
    /// The account's full space list in room-list order.
    case joined

    /// There are no parameters.
    typealias Bindings = NoBindings
    /// A space's room ID.
    typealias Row = String

    /// Only joined room-list entries of the space kind.
    var sql: StaticString {
        """
        SELECT r.room_id
        FROM room_list_entry AS e
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        JOIN room_meta AS m ON m.room_nid = e.room_nid
        WHERE s.kind = 2 AND m.own_membership = 1
        ORDER BY e.sort_key
        """
    }

    /// The summary and list tables belong to sync.
    var module: SchemaModuleID { .sync }
}
