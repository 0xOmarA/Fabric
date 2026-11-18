import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Actions a guest is not offered (ES 1.4.7, DC 9.10, EI 1.36), attempted anyway through the app role's production
/// composition (`AppScene`, `OpenWindow` signed in as a guest exactly as `AccountCreation` stores one, FabricNet's own
/// coordinator in front of a wire that records every request it is handed): each ends with its kind's typed refusal
/// and none reaches the wire, while a text message on another lane is sent. The coordinator's rule per operation is
/// `GuestRuleTests`' subject and the table's `GuestCapabilityTests`'; this test proves the composition puts both in
/// every path. Every wait is the scene's: it ends at the event it names or fails as soon as the scene is at rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestRefusedActionsCompositionTests {
    /// Generated over every `AccountAction`: a guest's `AccountCapabilities` on a server advertising v1.19 answer
    /// `needsFullAccount` for exactly the actions ES 1.4.7's table puts in its right-hand column, and each one is
    /// attempted through its production path (`GuestRefusedAttempts.attempt(of:)`, an exhaustive switch, so an action
    /// added later has no path until the test names one). A command the window submits ends its intent `failed` with
    /// `rejected(M_GUEST_ACCESS_FORBIDDEN)` and the window's owner removes it as the window does (`FailedIntentDismissal`,
    /// so a failed head holds no lane for the next); a read through the reader that serves it ends with that reader's
    /// typed refusal; typing and explicit presence (`sync.setPresence`, which no row offers) are dropped with no request
    /// and no failure. Afterwards the wire holds no request of any of those routes, and the text message in another
    /// room was sent.
    @Test func everyActionAGuestIsNotOfferedEndsTypedInTheAppWithoutARequest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, access: .guest) { scene, account in
            try await scene.recordFacts(versions: ["v1.19"], capabilities: GuestRefusedAttempts.capabilities, of: account.key)
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.19"]}"#)
            scene.transport.answer(
                .get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: GuestRefusedAttempts.capabilities)
        }
        await open.waitUntilOwned()
        let attempts = try await GuestRefusedAttempts(open: open)
        let capabilities = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))
        let refused = AccountAction.allCases.filter { capabilities.availability(of: $0) == .needsFullAccount }
        let text = "/_matrix/client/v3/rooms/\(open.rooms[0].rawValue)/send/m.room.message/"
        open.scene.transport.answer(.put, pathPrefix: text, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v3/directory/room/", status: 404, body: GuestRefusedAttempts.notFound)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v3/rooms/\(open.rooms[0].rawValue)/state/", status: 404, body: GuestRefusedAttempts.notFound)
        let start = open.scene.transport.urls.count

        // Act
        var ends: [AccountAction: RefusedEnd] = [:]
        for action in refused {
            ends[action] = try await attempts.end(of: try attempts.attempt(of: action))
        }
        let presence = try await attempts.end(of: .dropped(try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui)))
        let message = SendRoomEventCommand(
            room: open.rooms[0], transaction: .generate(), eventType: try EventType("m.room.message"), content: ["msgtype": "m.text", "body": "still here"])
        let textEnd = try await attempts.end(of: .delivered(try Command(message, lane: message.queue, origin: .ui)))
        let requests = Array(open.scene.transport.urls.dropFirst(start))
        await open.close()

        // Assert
        #expect(Set(refused) == GuestRefusedAttempts.needsFullAccount, "\(Set(refused).symmetricDifference(GuestRefusedAttempts.needsFullAccount))")
        #expect(ends.filter { $0.key != .receiptsAndTyping && $0.value != .refusedForGuest } == [:])
        #expect(ends[.receiptsAndTyping] == .noRowLeft)
        #expect(presence == .noRowLeft)
        #expect([RefusedEnd.noRowLeft, .succeeded].contains(textEnd), "\(textEnd)")
        #expect(requests.filter { ($0.removingPercentEncoding ?? $0).contains(text) }.count == 1)
        #expect(requests.filter(GuestRefusedAttempts.isRefusedRequest) == [])
    }
}

/// How one action a guest is not offered is attempted anyway.
enum RefusedAttemptPath: Sendable {
    /// A command the window submits; its intent ends `failed` with the guest refusal.
    case command(Command)
    /// A read through the production reader (or the request the action needs); returns how it ended.
    case read(@Sendable () async -> RefusedEnd)
    /// A command a guest's import drops: no intent, no request and no failure.
    case dropped(Command)
    /// A command a guest is offered, which must be sent (the text message beside the refusals).
    case delivered(Command)
}

/// How an attempt ended.
enum RefusedEnd: Sendable, Equatable {
    /// With the typed refusal of a guest: the intent failed `rejected(M_GUEST_ACCESS_FORBIDDEN)`, or the reader's
    /// `rejected(M_GUEST_ACCESS_FORBIDDEN)` (or the reader's class of it).
    case refusedForGuest
    /// The command was imported and left no intent row and no failure: a dropped command, or one whose kind deletes
    /// its row once it succeeded.
    case noRowLeft
    /// The command's intent succeeded and its row is kept.
    case succeeded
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

/// The production paths of the actions a guest is not offered (ES 1.4.7's right-hand column), in the guest's window.
@MainActor
struct GuestRefusedAttempts {
    /// The window.
    let open: OpenWindow
    /// The process's request sender: FabricNet's coordinator.
    let sender: any RequestSender
    /// The guest's runtime of the current lease.
    let owner: AccountRuntime
    /// A room the guest joined (`Room 0`), whose lane the text message takes.
    let room: RoomId
    /// A message in it.
    let event: EventId
    /// A room the guest did not join (the refused knock's).
    let elsewhere: RoomId
    /// Another room the guest did not join (the refused forget's).
    let forgotten: RoomId
    /// A room the guest joined (`Room 1`), whose send lane the refused attachment takes.
    let mediaRoom: RoomId
    /// The account's inbox, opened as the window's echoes open it: a command is imported once it left.
    let inbox: InboxWriter

    /// The attempts of `open`'s guest, which this process owns.
    init(open: OpenWindow) async throws {
        guard let process = open.composition.process, let owner = await process.runtime.coordinator.runtime(of: open.account.key) else {
            throw GuestRefusedAttemptError.notOwned
        }
        self.open = open
        sender = process.environment.network.sender
        self.owner = owner
        room = open.rooms[0]
        event = try EventId("$m0-0:fabric.test")
        elsewhere = try RoomId("!elsewhere:fabric.test")
        forgotten = try RoomId("!forgotten:fabric.test")
        mediaRoom = open.rooms[1]
        inbox = try await InboxWriter.open(
            StoreLocation(root: open.scene.paths, account: open.account.key).paths, profile: .app,
            sealing: open.scene.custodian.sealingKey(for: open.account.key), modules: try SchemaModuleSet.inbox)
    }

    /// Every action ES 1.4.7 puts in its right-hand column on a server advertising v1.19, typed out from the table (the
    /// oracle the capabilities are compared with).
    static let needsFullAccount: Set<AccountAction> = [
        .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
        .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
        .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses, .signOutEverywhere,
        .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews, .pushRules,
        .invitationPermissions, .chooseActivityLines,
    ]

    /// The capabilities the scene's server answers: every account change the operations need is enabled, so the
    /// account policy (`ServerAccountPermissions`) permits each operation and only the guest rule refuses it.
    nonisolated static let capabilities =
        #"{"capabilities":{"m.change_password":{"enabled":true},"m.3pid_changes":{"enabled":true},"m.set_displayname":{"enabled":true},"#
        + #""m.set_avatar_url":{"enabled":true},"m.profile_fields":{"enabled":true}}}"#

    /// A `404 M_NOT_FOUND` body: the alias lookup before an alias is published and the tombstone read before an upgrade.
    nonisolated static let notFound = #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#

    /// Whether a request URL belongs to an action a guest is not offered. A token-less alias lookup is not one: it is
    /// the read-back the intent engine makes before the first send of a `.requiresVerification` step it did not prepare
    /// in this run (backbone 4.4), which reads and changes nothing; the held wire's URLs carry no token, so every alias
    /// lookup is left out.
    nonisolated static func isRefusedRequest(_ url: String) -> Bool {
        let path = url.removingPercentEncoding ?? url
        if path.contains("/directory/room/") {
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

    /// Runs `attempt` and returns how it ended: a command once its intent ended (a failed one then removed as the window
    /// removes it), a read once it answered.
    func end(of attempt: RefusedAttemptPath) async throws -> RefusedEnd {
        switch attempt {
        case .read(let read):
            return await open.scene.settled { await read() }
        case .command(let command), .dropped(let command), .delivered(let command):
            let receipt = try await open.session.surface.commands.submit(command)
            let intent = IntentID(receipt.id)
            let readers = open.session.surface.readers
            let inbox = inbox
            await open.scene.settle(untilAsync: { await Self.reading(of: receipt.id, in: readers, inbox: inbox).ended })
            let reading = await Self.reading(of: receipt.id, in: readers, inbox: inbox)
            if case .failed = reading {
                await FailedIntentDismissal(owner: open.session.surface.owner).dismiss(intent)
                await open.scene.settle(untilAsync: { await Self.reading(of: receipt.id, in: readers, inbox: inbox) != reading })
            }
            return reading.end
        }
    }

    /// The intent of `command` as `readers` read it now: not imported while `inbox` still holds the command.
    private static func reading(of command: CommandID, in readers: ReaderPool, inbox: InboxWriter) async -> RefusedIntentReading {
        let intent = IntentID(command)
        if (try? await inbox.contains(command)) != false {
            return .notImported
        }
        let read = try? await readers.read { snapshot throws(StoreFailure) -> RefusedIntentReading in
            guard let row = try snapshot.query(RefusedIntentQuery.byID, intent.bytes).first else {
                return .gone
            }
            switch row.state {
            case IntentState.failed.rawValue: return .failed(row.reason)
            case IntentState.succeeded.rawValue: return .succeeded
            case IntentState.cancelled.rawValue: return .cancelled
            default: return .running
            }
        }.value
        return read ?? .unreadable
    }

    /// The attempt of `action`; an action a guest is offered has none here (`GuestOfferedActionsTests` and
    /// `GuestOfferedActionsCompositionTests` perform those).
    func attempt(of action: AccountAction) throws -> RefusedAttemptPath {
        let device = OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key)
        let directory = DirectoryReader(device: device, sender: sender)
        let sender = sender
        let scope = RequestScope.account(open.account.key)
        let room = room
        switch action {
        case .sendText, .reply, .replyInThread, .react, .edit, .poll, .location, .sticker, .redact, .joinRoom, .acceptInvite, .joinSuccessor, .preview,
            .leave, .declineInvite, .invite, .removeMember, .ban, .unban, .changeRoomSettings, .removeRoomPhoto, .markRead, .markUnread, .localSearch,
            .browseDirectory, .viewProfile, .jumpToEvent, .placeCall, .setDisplayName, .removeDisplayName, .listDevices, .renameDevice, .exportKeys,
            .importKeys, .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings, .setRoomNickname, .editImagePack,
            .sendInEncryptedRoom:
            throw GuestRefusedAttemptError.offered(action)
        case .sendAttachment:
            let send = try GuestStagedPhoto.send(in: mediaRoom, staging: open.scene.paths.account(open.account.key).staging)
            return .command(try Command(send, lane: send.queue, origin: .ui))
        case .report:
            return .command(try Command(RoomAdminCommand(.reportEvent(room, event, reason: .none)), lane: .independent, origin: .ui))
        case .startDirectChat:
            return .command(try Command(OpenDMCommand(user: AppScene.alice), lane: .independent, origin: .ui))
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
                    return RefusedEnd(error)
                }
            }
        case .editRoomAddresses:
            return .command(
                try Command(RoomAdminCommand(.publishAlias(try RoomAlias("#guestless:fabric.test"), room: room)), lane: .independent, origin: .ui))
        case .upgradeRoom:
            return .command(try Command(RoomAdminCommand(.upgradeRoom(room, version: "11", additionalCreators: [])), lane: .independent, origin: .ui))
        case .tagRoom:
            return try edit(.roomTags(room, .add(.favourite, nil)))
        case .setRoomNotificationLevel:
            return try edit(.pushRule(PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(room.rawValue)), .setEnabled(.disabled)))
        case .ignoreUser:
            return try edit(.ignoredUsers(.add(AppScene.alice)))
        case .serverSearch:
            let search = owner.serverSearch(sender: sender, time: open.scene.time.timeSource)
            return .read {
                do throws(ServerSearchFailure) {
                    _ = try await search.search(ServerSearchRequest(term: UserText("hello"), rooms: [], batch: nil))
                    return .other("the server search answered")
                } catch {
                    guard case .failed(let failureClass) = error else {
                        return .other(String(describing: error))
                    }
                    return RefusedEnd(failureClass: failureClass)
                }
            }
        case .searchDirectory:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.publicRooms(PublicRoomsQuery(search: "guests", server: nil, limit: 10, since: nil))
                    return .other("the directory search answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .searchUsers:
            let people = ServerPeopleDirectory(account: open.account.key, user: open.account.userId, sender: sender)
            return .read {
                do throws(PeopleDirectoryFailure) {
                    _ = try await people.searchDirectory(UserText("alice"), limit: 10)
                    return .other("the user directory answered")
                } catch {
                    guard case .failed(let failureClass) = error else {
                        return .other(String(describing: error))
                    }
                    return RefusedEnd(failureClass: failureClass)
                }
            }
        case .browseSpace:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetSpaceHierarchy(roomId: room), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the hierarchy answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .mutualRooms:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.mutualRooms(with: AppScene.alice)
                    return .other("the mutual rooms answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .thirdPartyLookup:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.thirdPartyNetworks()
                    return .other("the protocols answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .jumpToDate:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetEventByTimestamp(roomId: room, ts: 1_700_000_000_000, dir: .f), scope: scope,
                        options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random())))
                    return .other("the timestamp lookup answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .editOtherProfileFields:
            return try operation(ProfileEditOperation.set(field: "m.tz", value: .string("Europe/London")))
        case .removeOtherDevices:
            return try operation(DeleteDevicesOperation(devices: [try DeviceId("OTHERMAC")]))
        case .changePassword:
            return try operation(ChangePasswordOperation(newPassword: try StrongPassword("Never-set-guest-password-41"), otherSessions: .keep))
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
                    return RefusedEnd(error)
                }
            }
        case .recoveryAndBackup:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetRoomKeysVersionCurrent(), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the backup version answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .pushers:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.pushers()
                    return .other("the pushers answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .integrations:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await directory.requestOpenIdToken()
                    return .other("an OpenID token was issued")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .receiptsAndTyping:
            return .dropped(try Command(SetTypingCommand(room: room, typing: .typing), lane: .serial(.room(room)), origin: .ui))
        case .linkPreviews:
            return .read {
                do throws(NetworkFailure) {
                    _ = try await sender.read(
                        GetUrlPreviewAuthed(url: "https://example.org/"), scope: scope,
                        options: ReadOptions(base: SendOptions(priority: .visible, trace: .random())))
                    return .other("the preview answered")
                } catch {
                    return RefusedEnd(error)
                }
            }
        case .pushRules:
            return try edit(.pushRule(PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(".m.rule.master")), .setEnabled(.enabled)))
        case .invitationPermissions:
            return try edit(.invitePermission(.setDefaultAction(.block)))
        case .chooseActivityLines:
            return try edit(.activityLines(.set(.joinsAndLeaves, .hide)))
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

/// An intent of a refused attempt as the store holds it.
enum RefusedIntentReading: Sendable, Equatable {
    /// The command is still in the inbox.
    case notImported
    /// Imported, not ended.
    case running
    /// Failed, with its terminal reason.
    case failed(String)
    /// Succeeded.
    case succeeded
    /// Cancelled.
    case cancelled
    /// Imported and no row is left (a kind that keeps none, or a dropped command).
    case gone
    /// The store could not be read.
    case unreadable

    /// Whether the intent ended.
    var ended: Bool {
        switch self {
        case .notImported, .running: false
        case .failed, .succeeded, .cancelled, .gone, .unreadable: true
        }
    }

    /// How the attempt ended: a failure with the guest refusal is the refusal, a kept success a success, an imported
    /// command that left no row `noRowLeft`.
    var end: RefusedEnd {
        switch self {
        case .failed(let reason): reason.hasSuffix(#"["rejected","M_GUEST_ACCESS_FORBIDDEN"]"#) ? .refusedForGuest : .other("failed \(reason)")
        case .succeeded: .succeeded
        case .gone: .noRowLeft
        case .cancelled: .other("cancelled")
        case .notImported, .running, .unreadable: .other("\(self)")
        }
    }
}

/// A staged photo, as the composer stages the user's chosen file: encrypted into the account's staging folder.
enum GuestStagedPhoto {
    /// A media message of a staged 4 KiB photo into `room`.
    static func send(in room: RoomId, staging: URL) throws -> SendRoomEventCommand {
        let source = try TestScratch.newFolder(named: "photo").appending(path: "photo.png", directoryHint: .notDirectory)
        try Data(repeating: 0x47, count: 4_096).write(to: source)
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let name = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(sink.bytes).write(to: staging.appending(path: name, directoryHint: .notDirectory))
        let file = try StagedUpload(name: name, size: 4_096, mimeType: "image/png", encryption: encryption)
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: .string("m.image")), JSONObject.Member(key: "body", value: .string("photo.png")),
                JSONObject.Member(key: "info", value: ["mimetype": .string("image/png"), "size": .number(JSONNumber(4_096))]),
            ]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: nil)))
    }
}

/// One intent's state and terminal reason.
private struct RefusedIntentRow: SQLRowDecodable, Sendable {
    /// `state`.
    let state: Int64
    /// `terminal_reason`, empty when it has none.
    let reason: String

    /// Decodes the two columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.int64(0)
        reason = try row.text(1)
    }
}

/// The state and terminal reason of an intent.
private enum RefusedIntentQuery: StoreQuery {
    /// By intent ID.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// The state and reason.
    typealias Row = RefusedIntentRow

    /// The SQL.
    var sql: StaticString {
        "SELECT state, coalesce(terminal_reason, '') FROM intent WHERE intent_id = ?"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Why an attempt could not be built.
enum GuestRefusedAttemptError: Error {
    /// The action is offered to a guest; it has no refused attempt.
    case offered(AccountAction)
    /// This process does not own the guest.
    case notOwned
}
