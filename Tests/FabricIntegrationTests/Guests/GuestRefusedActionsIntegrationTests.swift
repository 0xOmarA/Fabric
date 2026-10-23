import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Actions a guest is not offered (ES 1.4.7, DC 9.10): submitted anyway through the production paths, each ends with
/// its kind's typed failure and sends nothing, while commands on other lanes still run.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestRefusedActionsIntegrationTests {
    /// Generated over every `AccountAction`: `AccountCapabilities` of a guest on a server advertising v1.19 answers
    /// `needsFullAccount` for exactly the actions ES 1.4.7's table puts in its right-hand column, and each one is
    /// attempted anyway through its production path (`GuestRefusedAttempts.attempt(of:)`, an exhaustive switch, so an
    /// action added later has no path until the test names one): a command through the owner's production submitter
    /// ends its intent `failed` with `rejected(M_GUEST_ACCESS_FORBIDDEN)`, a read through the production reader that
    /// serves it (or, for an action whose producer a later wave builds, the request it needs through the owner's
    /// coordinator) ends with that reader's typed refusal, and typing and explicit presence (`sync.setPresence`, which no
    /// row offers) are dropped with no request and no failure. None of the attempts reaches the proxy, and a text message
    /// on another lane is sent. A failed head holds its serial lane (C54), so each account-security command goes to a
    /// guest of its own (one lane per account), the refused knock and forget to rooms of their own, and the refused
    /// attachment to a room other than the text message's.
    @Test func everyActionAGuestIsNotOfferedEndsTypedWithoutARequest() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let room = try await GuestRooms.joinOne(run, member: member)
            let event = try await GuestRooms.send("report me", in: room, as: member, scenario: scenario)
            let elsewhere = try await GuestRooms.createRoom(as: member, in: scenario)
            let forgotten = try await GuestRooms.createRoom(as: member, in: scenario)
            let mediaRoom = try await GuestRooms.joinOne(run, member: member)
            let capabilities = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))
            let owner = try await scenario.owner(of: run.account, in: run.runtime)
            let context = GuestRefusedAttempts(
                run: run, owner: owner, member: member.userID, room: room, event: event, elsewhere: elsewhere, forgotten: forgotten, mediaRoom: mediaRoom,
                staging: scenario.paths.account(run.account).staging, scratch: try TestScratch.newFolder(named: "refused"))
            let refused = AccountAction.allCases.filter { capabilities.availability(of: $0) == .needsFullAccount }
            let attempts = try refused.map { action in try GuestRefusedAttempt(action: action, attempt: context.attempt(of: action)) }
            let mark = try await scenario.proxy.logMark()

            // Act
            var reads: [AccountAction: ReadEnd] = [:]
            var accountGuests: [GuestRun] = []
            for attempt in attempts {
                switch attempt.attempt {
                case .command(let command) where command.lane == .serial(.accountSecurity):
                    let guest = try await run.another()
                    accountGuests.append(guest)
                    _ = try await scenario.owner(of: guest.account, in: guest.runtime).submitter.submit(command)
                case .command(let command), .dropped(let command):
                    _ = try await owner.submitter.submit(command)
                case .read(let read):
                    reads[attempt.action] = await read()
                }
            }
            _ = try await owner.submitter.submit(try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui))
            try await GuestPositions.submit(try RecentEmojiRuntimeTests.text("still here", in: room), lane: room, run: run)
            let commands = attempts.filter { if case .command = $0.attempt { true } else { false } }.count
            var failures = try await GuestRefusals.waitForTerminal(count: commands - accountGuests.count, of: run)
            for guest in accountGuests {
                failures += try await GuestRefusals.waitForTerminal(count: 1, of: guest)
            }
            let sent = try await GuestRefusals.waitForSend(in: room, since: mark, scenario: scenario)
            try await run.waitForSync(after: try await scenario.proxy.logMark())
            let tokens = Set([run.tokenText] + accountGuests.map(\.tokenText))
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken.map(tokens.contains) ?? true }
            var pending = try await GuestRefusals.unfinishedIntents(of: run)
            for guest in accountGuests {
                pending += try await GuestRefusals.unfinishedIntents(of: guest)
            }
            await run.stop()

            // Assert
            #expect(Set(refused) == GuestRefusedAttempts.needsFullAccount, "\(Set(refused).symmetricDifference(GuestRefusedAttempts.needsFullAccount))")
            #expect(failures.count == commands, "\(failures)")
            #expect(
                failures.allSatisfy { $0.hasSuffix(#"["rejected","M_GUEST_ACCESS_FORBIDDEN"]"#) },
                "\(failures.map { $0.split(separator: " ").first ?? "" } + failures.map { $0.split(separator: " ").last ?? "" }) \(log.map { "\($0.method) \($0.path) \(String(describing: $0.status))" })")
            #expect(reads.filter { $0.value != .refusedForGuest }.isEmpty, "\(reads.filter { $0.value != .refusedForGuest })")
            #expect(pending.isEmpty, "\(pending)")
            #expect(sent)
            #expect(log.filter(GuestRefusals.isRefusedRequest).isEmpty, "\(log.filter(GuestRefusals.isRefusedRequest).map(\.path))")
        }
    }
}

/// How one action a guest is not offered is attempted anyway.
enum RefusedAttemptPath: Sendable {
    /// A command through the production submitter; its intent ends `failed` with the guest refusal.
    case command(Command)
    /// A read through the production reader (or the request the action needs); returns how it ended.
    case read(@Sendable () async -> ReadEnd)
    /// A command whose producer a guest owner does not compose: dropped with no request and no failure.
    case dropped(Command)
}

/// One action and its attempt.
struct GuestRefusedAttempt: Sendable {
    /// The action.
    let action: AccountAction
    /// How it is attempted.
    let attempt: RefusedAttemptPath
}

/// How a read ended.
enum ReadEnd: Sendable, Equatable {
    /// With the reader's typed refusal of a guest (`rejected(M_GUEST_ACCESS_FORBIDDEN)`, or the reader's class of it).
    case refusedForGuest
    /// Otherwise, described.
    case other(String)

    /// The end of a request that failed with `failure`.
    init(_ failure: NetworkFailure) {
        self = failure == .rejected(.guestAccessForbidden, status: 403) ? .refusedForGuest : .other(String(describing: failure))
    }

    /// The end of a reader whose typed failure keeps only the failure class: a rejection is `permanent`.
    init(failureClass: FailureClass) {
        self = failureClass == .permanent ? .refusedForGuest : .other(String(describing: failureClass))
    }
}

/// The production paths of the actions a guest is not offered (ES 1.4.7's right-hand column).
struct GuestRefusedAttempts: Sendable {
    /// The run.
    let run: GuestRun
    /// The guest's owner.
    let owner: AccountRuntime
    /// The other member of the rooms.
    let member: UserId
    /// A room the guest joined.
    let room: RoomId
    /// A message in it.
    let event: EventId
    /// A room the guest did not join (the refused knock's).
    let elsewhere: RoomId
    /// Another room the guest did not join (the refused forget's).
    let forgotten: RoomId
    /// A room the guest joined, whose send lane the refused attachment holds (a failed send keeps the room's later sends
    /// behind it, DC 12.6, so the text message goes to `room`).
    let mediaRoom: RoomId
    /// The account's staging folder.
    let staging: URL
    /// A scratch folder for the user's chosen file.
    let scratch: URL

    /// Every action ES 1.4.7 puts in its right-hand column on a server advertising v1.19, typed out from the table (the
    /// oracle the capabilities are compared with).
    static let needsFullAccount: Set<AccountAction> = [
        .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
        .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
        .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses, .signOutEverywhere,
        .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews, .pushRules,
        .invitationPermissions,
    ]

    /// The attempt of `action`; an action a guest is offered has none here (`everyActionAGuestIsOfferedWorksBehindGuestStrict`
    /// performs those).
    func attempt(of action: AccountAction) throws -> RefusedAttemptPath {
        let server = String(member.rawValue.split(separator: ":", maxSplits: 1).last ?? "")
        let device = OwnDevice(user: run.row.userId, device: run.row.deviceId, account: run.account)
        let directory = DirectoryReader(device: device, sender: run.scenario.coordinator)
        let sender: any RequestSender = run.scenario.coordinator
        let scope = RequestScope.account(run.account)
        switch action {
        case .sendText, .reply, .replyInThread, .react, .edit, .poll, .location, .sticker, .redact, .joinRoom, .acceptInvite, .joinSuccessor, .preview,
            .leave, .declineInvite, .invite, .removeMember, .ban, .unban, .changeRoomSettings, .removeRoomPhoto, .markRead, .markUnread, .localSearch,
            .browseDirectory, .viewProfile, .jumpToEvent, .placeCall, .setDisplayName, .removeDisplayName, .listDevices, .renameDevice, .exportKeys,
            .importKeys, .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings:
            throw GuestRefusedAttemptError.offered(action)
        case .sendAttachment:
            let staged = try MediaCases.stage(MediaCases.file(size: 4_096, marker: "GUEST-PHOTO"), mimeType: "image/png", into: staging, scratch: scratch)
            let send = try MediaCases.send(staged, msgtype: "m.image", name: "photo.png", in: mediaRoom)
            return .command(try Command(send, lane: send.queue, origin: .ui))
        case .report:
            return .command(try Command(RoomAdminCommand(.reportEvent(room, event, reason: .none)), lane: .independent, origin: .ui))
        case .startDirectChat:
            return .command(try Command(OpenDMCommand(user: member), lane: .independent, origin: .ui))
        case .createRoom:
            return .command(
                try Command(CreateRoomCommand(request: CreateRoomRequest(name: "Not for guests", preset: .privateChat)), lane: .independent, origin: .ui))
        case .knock:
            return .command(try Command(MembershipCommand(room: elsewhere, action: .knock(via: [])), lane: .serial(.room(elsewhere)), origin: .ui))
        case .forget:
            return .command(try Command(MembershipCommand(room: forgotten, action: .forget), lane: .serial(.room(forgotten)), origin: .ui))
        case .setRoomPhoto, .setProfilePhoto:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.send(CreateContent(), scope: scope, options: SendOptions(priority: .userInitiated, trace: .random()))
                    return .other("the upload's media ID was created")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .editRoomAddresses:
            return .command(
                try Command(RoomAdminCommand(.publishAlias(try RoomAlias("#guestless:\(server)"), room: room)), lane: .independent, origin: .ui))
        case .upgradeRoom:
            return .command(try Command(RoomAdminCommand(.upgradeRoom(room, version: "11", additionalCreators: [])), lane: .independent, origin: .ui))
        case .tagRoom:
            return try edit(.roomTags(room, .add(TagName(wireValue: "m.favourite"), nil)))
        case .setRoomNotificationLevel:
            return try edit(.pushRule(PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(room.rawValue)), .setEnabled(.disabled)))
        case .ignoreUser:
            return try edit(.ignoredUsers(.add(member)))
        case .serverSearch:
            let search = owner.serverSearch(sender: sender, time: .system)
            return .read {
                do throws(ServerSearchFailure) {
                    _ = try await search.search(ServerSearchRequest(term: UserText("hello"), rooms: [], batch: nil))
                    return .other("the server search answered")
                } catch {
                    guard case .failed(let failureClass) = error else {
                        return .other(String(describing: error))
                    }
                    return ReadEnd(failureClass: failureClass)
                }
            }
        case .searchDirectory:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.publicRooms(PublicRoomsQuery(search: "guests", server: nil, limit: 10, since: nil))
                    return .other("the directory search answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .searchUsers:
            let people = ServerPeopleDirectory(account: run.account, user: run.row.userId, sender: sender)
            return .read {
                do throws(PeopleDirectoryFailure) {
                    _ = try await people.searchDirectory(UserText("host"), limit: 10)
                    return .other("the user directory answered")
                } catch {
                    guard case .failed(let failureClass) = error else {
                        return .other(String(describing: error))
                    }
                    return ReadEnd(failureClass: failureClass)
                }
            }
        case .browseSpace:
            let room = room
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(GetSpaceHierarchy(roomId: room), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the hierarchy answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .mutualRooms:
            let member = member
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.mutualRooms(with: member)
                    return .other("the mutual rooms answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .thirdPartyLookup:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.thirdPartyNetworks()
                    return .other("the protocols answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .jumpToDate:
            let room = room
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetEventByTimestamp(roomId: room, ts: 1_700_000_000_000, dir: .f), scope: scope,
                        options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random())))
                    return .other("the timestamp lookup answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .editOtherProfileFields:
            return try operation(ProfileEditOperation.set(field: "m.tz", value: .string("Europe/London")))
        case .removeOtherDevices:
            return try operation(DeleteDevicesOperation(devices: [try DeviceId("OTHERMAC")]))
        case .changePassword:
            return try operation(ChangePasswordOperation(newPassword: Passphrase("never-set"), otherSessions: .keep))
        case .editContactAddresses:
            return .command(
                try Command(ThreePidCommand(.remove(medium: .email, address: "guest@example.org")), lane: .serial(.accountSecurity), origin: .ui))
        case .signOutEverywhere:
            return try operation(LogoutAllOperation())
        case .deactivate:
            return try operation(DeactivateAccountOperation(erasure: .keepContent))
        case .crossSigning:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.send(UploadCrossSigningKeys(), scope: scope, options: SendOptions(priority: .userInitiated, trace: .random()))
                    return .other("the cross-signing upload answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .recoveryAndBackup:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(GetRoomKeysVersionCurrent(), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the backup version answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .pushers:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.pushers()
                    return .other("the pushers answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .integrations:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.requestOpenIdToken()
                    return .other("an OpenID token was issued")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .receiptsAndTyping:
            return .dropped(try Command(SetTypingCommand(room: room, typing: .typing), lane: .serial(.room(room)), origin: .ui))
        case .linkPreviews:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetUrlPreviewAuthed(url: "https://example.org/"), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the preview answered")
                } catch {
                    return ReadEnd(error)
                }
            }
        case .pushRules:
            return try edit(.pushRule(PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(".m.rule.master")), .setEnabled(.enabled)))
        case .invitationPermissions:
            return try edit(.invitePermission(.setDefaultAction(.block)))
        }
    }

    /// A shared-document edit's command on its lane.
    private func edit(_ edit: SharedDocumentEdit) throws -> RefusedAttemptPath {
        let keyed = try KeyedDocumentEdit(edit)
        return .command(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
    }

    /// An account operation's command on the account-security lane.
    private func operation<Operation: AccountOperation>(_ operation: Operation) throws -> RefusedAttemptPath {
        .command(try Command(AccountOperationCommand(operation), lane: .serial(.accountSecurity), origin: .ui))
    }
}

/// Why an attempt could not be built.
enum GuestRefusedAttemptError: Error {
    /// The action is offered to a guest; it has no refused attempt.
    case offered(AccountAction)
}

/// The steps of the refused-actions scenario.
enum GuestRefusals {
    /// Whether a logged request belongs to an action a guest is not offered. A token-less alias lookup is not one: it is
    /// the read-back the intent engine makes before the first send of a `.requiresVerification` step it did not prepare
    /// in this run (backbone 4.4), which reads and changes nothing.
    static func isRefusedRequest(_ entry: ProxyLogEntry) -> Bool {
        let path = entry.path.removingPercentEncoding ?? entry.path
        if entry.method == "GET", entry.accessToken == nil, path.contains("/directory/room/") {
            return false
        }
        let fragments = [
            "/createRoom", "/account_data/", "/knock/", "/forget", "/typing/", "/presence/", "/report", "/directory/", "/upgrade", "/tags/",
            "/pushrules/", "/search", "/user_directory/", "/hierarchy", "/mutual_rooms", "/thirdparty/", "/timestamp_to_event", "/m.tz", "/avatar_url",
            "/delete_devices", "/devices/OTHERMAC", "/account/password", "/account/3pid", "/logout/all", "/account/deactivate", "/keys/device_signing",
            "/room_keys/", "/pushers", "/openid/", "/preview_url", "/media/v1/create", "/media/v3/upload", "/publicRooms",
        ]
        return fragments.contains { path.contains($0) }
    }

    /// The kinds and terminal reasons of the guest store's failed intents, once `count` of them ended `failed` or 60 s
    /// passed (then the assertions show what did end).
    static func waitForTerminal(count: Int, of run: GuestRun) async throws -> [String] {
        let readers = try run.scenario.readers(of: run.account)
        let read = { () async throws -> [String] in
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(RefusalProbe.terminal, NoBindings()) }.value
        }
        do {
            return try await eventuallyFinds("the refused commands ended", timeout: .seconds(60)) {
                let reasons = try await read()
                return reasons.count >= count ? reasons : nil
            }
        } catch {
            return try await read()
        }
    }

    /// The guest store's intents that have not ended, with their kinds, except the account's standing work.
    static func unfinishedIntents(of run: GuestRun) async throws -> [String] {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(RefusalProbe.unfinished, NoBindings()) }.value
    }

    /// Whether the guest's `PUT /send` in `room` was answered 200 within 60 s.
    static func waitForSend(in room: RoomId, since mark: Int, scenario: GuestScenario) async throws -> Bool {
        let proxy = scenario.proxy
        do {
            return try await eventuallyFinds("the text message was sent", timeout: .seconds(60)) {
                let sends = try await proxy.log(since: mark).filter {
                    $0.method == "PUT" && ($0.path.removingPercentEncoding ?? $0.path).contains("/rooms/\(room.rawValue)/send/") && $0.status == 200
                }
                return sends.isEmpty ? nil : true
            }
        } catch {
            return false
        }
    }
}

/// The store's failed and unfinished intents.
private enum RefusalProbe: StoreQuery {
    /// Every failed intent's kind, the start of its payload, its last failure and its terminal reason.
    case terminal
    /// Every intent of a refused action's kind that is neither done nor failed.
    case unfinished

    /// No parameters.
    typealias Bindings = NoBindings
    /// `kind reason`.
    typealias Row = String

    /// The SQL: state 4 is `succeeded`, 5 `failed`, 6 `cancelled`.
    var sql: StaticString {
        switch self {
        case .terminal:
            """
            SELECT kind || ' ' || substr(CAST(payload AS TEXT), 1, 48) || ' ' || coalesce(last_failure, '-') || ' ' || terminal_reason
            FROM intent WHERE state = 5 ORDER BY created_commit
            """
        case .unfinished:
            """
            SELECT kind || ' ' || state FROM intent WHERE state NOT IN (4, 5, 6)
            AND kind IN ('sync.createRoom', 'sync.openDM', 'sync.membership', 'sync.roomAdmin', 'sync.sharedDocumentEdit', 'sync.sendRoomEvent',
            'edge.profileEdit', 'account.deleteDevices', 'account.changePassword', 'account.logoutAll', 'account.deactivate',
            'account.administrativeContact', 'sync.typing', 'sync.presence')
            """
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
