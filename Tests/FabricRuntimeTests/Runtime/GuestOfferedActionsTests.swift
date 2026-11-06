import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// Every action a guest is offered sends only what `guest_access.md` lets a guest send (ES 1.4.7, EI 1.36, DC 9.10):
/// generated over `AccountAction` for a guest on a server advertising v1.19, in the app and in the agent, each action is
/// performed through its production entry (the command the window or the agent submits into the owner's inbox, or the
/// owner-side component a window read uses) by a production `ProcessRuntime` against a `ServerModel` (`GuestWorld`).
/// Each case checks that the action's own operation left the guest's device, or, for an action that keeps its effect
/// local for a guest, that nothing but the long poll did, and that every request of the guest's device is on the
/// spec's own list for v1.19 or needs no token (`GuestRequestJudge`). Every read follows a settle; no clock moves.
///
/// What each action does at the server is not this test's: tuwunel's acceptance of the listed operations for a guest
/// token is `GuestServerInteropTests`' list, and the window's wording of each surface is `GuestWindowCompositionTests`'.
@Suite(.scratchDirectory)
struct GuestOfferedActionsTests {
    /// The offered actions whose production entry is a window or app component the runtime does not compose, so this
    /// test does not perform them: local search and the local notification settings (no request), the device list
    /// (FabricUI's `DeviceSessions`, `GET /devices`), the key file export and import (the app's local file jobs) and
    /// verifying another device (the window's verification sheet). `GuestOfferedActionsCompositionTests`
    /// (FabricAppRoleTests) performs them through the app's composition root.
    static let performedInTheWindow: Set<AccountAction> = [.localSearch, .localNotificationSettings, .listDevices, .exportKeys, .importKeys, .verifyOtherDevice]

    /// The actions a guest's capabilities offer on a server advertising v1.19, but those performed in the window.
    static let offered: [AccountAction] = {
        let capabilities = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1", "v1.2", "v1.19"])))
        return AccountAction.allCases.filter { capabilities.availability(of: $0) == .offered && !performedInTheWindow.contains($0) }
    }()

    /// The action, performed in a guest's owner of `role`, sends its own operation (or nothing of its own) and nothing a
    /// guest may not send.
    @Test(arguments: Self.offered, [RuntimeRole.app, .agent])
    func everyOfferedGuestActionSendsOnlyGuestListedOperations(_ action: AccountAction, _ role: RuntimeRole) async throws {
        // Arrange
        let fixture = try await OfferedActionFixture.make(role: role)
        let start = fixture.world.server.exchanges.count

        // Act
        let expectation = try await fixture.perform(action)
        let requests = fixture.world.guestRequests(from: start)
        await fixture.launch.quit()
        fixture.world.server.shutDown()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))
        let own = requests.filter { !OfferedActionFixture.isBackground($0) }.map { "\($0.method.rawValue) \($0.path)" }

        // Assert
        #expect(unlisted == [])
        #expect(expectation.isMet(by: own), "\(action) sent \(own)")
    }
}

/// What performing an action must send.
enum ActionExpectation: Sendable {
    /// At least one request of this method whose path contains this text.
    case sends(HTTPMethod, String)
    /// Nothing but the owner's long poll and key upkeep: the action's effect stays in the guest's store (DC 9.10).
    case nothingOfItsOwn

    /// Whether `requests` (`METHOD path`, background requests left out) meet the expectation.
    func isMet(by requests: [String]) -> Bool {
        switch self {
        case .sends(let method, let fragment): requests.contains { $0.hasPrefix(method.rawValue + " ") && $0.contains(fragment) }
        case .nothingOfItsOwn: requests.isEmpty
        }
    }
}

/// A guest owned by a runtime of one role, joined to Bob's room with Carol in it and Bob's message there, on a server
/// advertising v1.19; the reads the model does not serve have standing answers (the directory, room summaries,
/// profiles, the device list and its renames).
struct OfferedActionFixture: Sendable {
    /// The world.
    let world: GuestWorld
    /// The guest's runtime.
    let launch: GuestLaunch
    /// Bob, who made the room.
    let bob: InProcessPeer
    /// Bob's account.
    let bobAccount: ModelAccount
    /// Carol, a member of the room.
    let carol: ModelAccount
    /// The room.
    let room: RoomId
    /// Bob's message in it.
    let target: EventId

    /// The fixture of a guest owned by a runtime of `role`.
    static func make(role: RuntimeRole) async throws -> OfferedActionFixture {
        let world = try await GuestWorld.make(role: role, versions: ["v1.1", "v1.2", "v1.19"])
        Self.answerUnmodelledReads(of: world)
        let launch = try await world.launch()
        let bobAccount = try world.model.registerUser("bob")
        let carol = try world.model.registerUser("carol")
        let bob = try InProcessPeer(connection: world.server, account: bobAccount)
        try await bob.uploadKeys()
        let room = try await bob.createRoom(inviting: [world.guest.userId, carol.userId], encrypted: false)
        try await InProcessPeer(connection: world.server, account: carol).join(room)
        await world.time.settle()
        try await launch.join(room)
        let target = try await bob.send(text: "target", in: room)
        await world.time.settle()
        world.server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/context/"),
            with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Event not found")))
        return OfferedActionFixture(world: world, launch: launch, bob: bob, bobAccount: bobAccount, carol: carol, room: room, target: target)
    }

    /// Standing answers for the reads and writes `ServerModel` does not serve, so no action waits on a request nobody
    /// answers: the directory list, room summaries, profiles and the device list and its renames.
    private static func answerUnmodelledReads(of world: GuestWorld) {
        let client = "/_matrix/client/v3/"
        world.server.answerAlways(
            RequestPattern(.get, pathPrefix: client + "publicRooms"), with: .response(.ok(["chunk": [], "total_room_count_estimate": 0])))
        world.server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v1/room_summary/"),
            with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        world.server.answerAlways(RequestPattern(.get, pathPrefix: client + "profile/"), with: .response(.ok(["displayname": "Bob"])))
        world.server.answerAlways(RequestPattern(.put, pathPrefix: client + "profile/"), with: .response(.ok([:])))
        world.server.answerAlways(RequestPattern(.delete, pathPrefix: client + "profile/"), with: .response(.ok([:])))
        world.server.answerAlways(
            RequestPattern(.get, client + "devices"), with: .response(.ok(["devices": [["device_id": .string(world.guest.deviceId.rawValue)]]])))
        world.server.answerAlways(RequestPattern(.put, pathPrefix: client + "devices/"), with: .response(.ok([:])))
    }

    /// Whether `request` is the owner's own upkeep rather than an action's: the long poll and the device's keys.
    static func isBackground(_ request: ServerRequest) -> Bool {
        let path = request.path
        return path == "/_matrix/client/v3/sync" || path == "/_matrix/client/v3/keys/upload" || path == "/_matrix/client/v3/keys/query"
    }

    /// Performs `action` through its production entry and returns what it must send.
    func perform(_ action: AccountAction) async throws -> ActionExpectation {
        let send = "/send/"
        switch action {
        case .sendText:
            try await sendEvent("m.room.message", ["msgtype": "m.text", "body": "hello"])
            return .sends(.put, send + "m.room.message/")
        case .reply:
            try await sendEvent("m.room.message", ["msgtype": "m.text", "body": "re", "m.relates_to": ["m.in_reply_to": ["event_id": .string(target.rawValue)]]])
            return .sends(.put, send + "m.room.message/")
        case .replyInThread:
            let relation: JSONValue = [
                "rel_type": "m.thread", "event_id": .string(target.rawValue), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(target.rawValue)],
            ]
            try await sendEvent("m.room.message", ["msgtype": "m.text", "body": "in thread", "m.relates_to": relation], thread: .thread(root: target))
            return .sends(.put, send + "m.room.message/")
        case .edit:
            let own = try await ownMessage("before the edit")
            let relation: JSONValue = ["rel_type": "m.replace", "event_id": .string(own.rawValue)]
            try await sendEvent(
                "m.room.message", ["msgtype": "m.text", "body": "* edited", "m.new_content": ["msgtype": "m.text", "body": "edited"], "m.relates_to": relation],
                kind: .edit, target: .event(own))
            return .sends(.put, send + "m.room.message/")
        case .location:
            try await sendEvent("m.room.message", ["msgtype": "m.location", "body": "here", "geo_uri": "geo:52.5,13.4"])
            return .sends(.put, send + "m.room.message/")
        case .react:
            try await sendEvent(
                "m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": "👍"]], kind: .reaction,
                target: .event(target))
            return .sends(.put, send + "m.reaction/")
        case .poll:
            let poll: JSONValue = [
                "question": ["m.text": [["body": "Lunch?"]]], "kind": "m.disclosed", "max_selections": 1,
                "answers": [["m.id": "a", "m.text": [["body": "Yes"]]], ["m.id": "b", "m.text": [["body": "No"]]]],
            ]
            try await sendEvent("m.poll.start", ["m.text": [["body": "Lunch?"]], "m.poll": poll])
            return .sends(.put, send + "m.poll.start/")
        case .sticker:
            try await sendEvent("m.sticker", ["body": "sticker", "url": "mxc://example.org/sticker", "info": ["w": 64, "h": 64]], kind: .sticker)
            return .sends(.put, send + "m.sticker/")
        case .placeCall:
            let invite: JSONObject = [
                "call_id": "call-1", "party_id": "party-1", "version": "1", "lifetime": 60000, "offer": ["type": "offer", "sdp": "v=0"],
            ]
            try await sendEvent("m.call.invite", invite)
            return .sends(.put, send + "m.call.invite/")
        case .redact:
            let own = try await ownMessage("redact me")
            try await launch.submit(
                RedactCommand(room: room, target: .event(own), reason: .none, transaction: .generate()), lane: .serial(.room(room)))
            return .sends(.put, send + "m.room.redaction/")
        case .sendInEncryptedRoom:
            let encrypted = try await bob.createRoom(inviting: [world.guest.userId], encrypted: true)
            await world.time.settle()
            try await launch.join(encrypted)
            try await sendEvent("m.room.message", ["msgtype": "m.text", "body": "secret"], in: encrypted)
            try await untilEncryptedSendLeft(in: encrypted)
            return .sends(.put, send + "m.room.encrypted/")
        case .joinRoom, .acceptInvite, .joinSuccessor:
            let invited = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
            await world.time.settle()
            try await launch.join(invited)
            return .sends(.post, "/rooms/\(GuestWorld.segment(invited))/join")
        case .declineInvite:
            let invited = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
            await world.time.settle()
            try await membership(.leave, in: invited)
            return .sends(.post, "/rooms/\(GuestWorld.segment(invited))/leave")
        case .leave:
            try await membership(.leave, in: room)
            return .sends(.post, "/rooms/\(GuestWorld.segment(room))/leave")
        case .invite:
            let dave = try world.model.registerUser("dave")
            try await membership(.invite(dave.userId), in: room)
            return .sends(.put, "/state/m.room.member/")
        case .removeMember:
            try await membership(.kick(carol.userId), in: room)
            return .sends(.put, "/state/m.room.member/")
        case .ban:
            try await membership(.ban(carol.userId), in: room)
            return .sends(.put, "/state/m.room.member/")
        case .unban:
            try await membership(.unban(carol.userId), in: room)
            return .sends(.put, "/state/m.room.member/")
        case .changeRoomSettings:
            try await setState("m.room.topic", key: "", ["topic": "a topic"])
            return .sends(.put, "/state/m.room.topic")
        case .removeRoomPhoto:
            try await setState("m.room.avatar", key: "", [:])
            return .sends(.put, "/state/m.room.avatar")
        case .setRoomNickname:
            try await setState("m.room.member", key: world.guest.userId.rawValue, ["membership": "join", "displayname": "Nick"])
            return .sends(.put, "/state/m.room.member/")
        case .editImagePack:
            try await setState("im.ponies.room_emotes", key: "", ["images": [:]])
            return .sends(.put, "/state/im.ponies.room_emotes")
        case .markRead:
            try await launch.submit(
                MarkRoomReadCommand(room: room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)), lane: .independent)
            return .nothingOfItsOwn
        case .markUnread:
            try await launch.submit(SetMarkedUnreadCommand(room: room, flag: .yes), lane: .independent)
            return .nothingOfItsOwn
        case .showOnline:
            try await launch.submit(SetPresenceCommand(presence: .online), lane: .independent)
            return .nothingOfItsOwn
        case .localSettings:
            try await launch.submit(SetStorageSettingsCommand(settings: .defaults), lane: .independent)
            return .nothingOfItsOwn
        case .setDisplayName:
            try await launch.submit(
                AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Ada")), lane: .serial(.accountSecurity))
            return .sends(.put, "/displayname")
        case .removeDisplayName:
            try await launch.submit(AccountOperationCommand(ProfileEditOperation.remove(field: "displayname")), lane: .serial(.accountSecurity))
            return .sends(.delete, "/displayname")
        case .renameDevice:
            try await launch.submit(
                AccountOperationCommand(RenameDeviceOperation(device: world.guest.deviceId, name: "Mac")), lane: .serial(.accountSecurity))
            return .sends(.put, "/devices/\(world.guest.deviceId.rawValue)")
        case .browseDirectory:
            _ = try? await directory().publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 20, since: nil))
            return .sends(.get, "/publicRooms")
        case .preview:
            _ = try? await directory().summary(of: .room(room), via: [])
            return .sends(.get, "/room_summary/")
        case .viewProfile:
            _ = await ServerPeopleDirectory(account: world.key, user: world.guest.userId, sender: world.server.sender(time: world.time.timeSource))
                .profile(of: bobAccount.userId)
            return .sends(.get, "/profile/")
        case .jumpToEvent:
            let owner = try await launch.owner()
            _ = await owner.paginationController(sender: world.server.sender(time: world.time.timeSource), time: world.time.timeSource)
                .paginate(.focus(room, try EventId("$not-stored:example.org")))
            await world.time.settle()
            return .sends(.get, "/context/")
        case .localSearch, .listDevices, .exportKeys, .importKeys, .verifyOtherDevice, .localNotificationSettings:
            throw OfferedActionError.performedInTheWindow(action)
        case .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
            .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
            .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses, .signOutEverywhere,
            .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews, .pushRules,
            .invitationPermissions:
            throw OfferedActionError.notOffered(action)
        }
    }

    /// Sends `content` as an event of `type` in the fixture's room (or `other`) through the production send command.
    private func sendEvent(
        _ type: String, _ content: JSONObject, kind: OutgoingKind = .message, target: SendTarget = .none, thread: SendThread = .main,
        in other: RoomId? = nil
    ) async throws {
        let command = SendRoomEventCommand(
            room: other ?? room, transaction: .generate(), eventType: try EventType(type), content: content, kind: kind, target: target, thread: thread)
        try await launch.submit(command, lane: command.queue)
    }

    /// Sends a text of the guest's own and returns its event ID, as the model stored it.
    private func ownMessage(_ body: String) async throws -> EventId {
        try await sendEvent("m.room.message", ["msgtype": "m.text", "body": .string(body)])
        let sent = world.model.timeline(of: room).last { $0.sender == world.guest.userId.rawValue && $0.type == "m.room.message" }
        guard let sent else {
            throw OfferedActionError.ownMessageMissing
        }
        return try EventId(sent.eventId)
    }

    /// Advances the clock to each next deadline, at most `deadlineSteps` times, until the guest's encrypted send in
    /// `room` left. The send waits when its encryption step ran before Bob's device list arrived: Bob is then a deferred
    /// recipient (EI 1.17; an `m.no_olm` notice goes to his devices) and the message follows his list within the
    /// sharing step's bound on the clock. Whether the list or the step comes first is the engine's order, so the test
    /// lets the bound pass instead of depending on it.
    private func untilEncryptedSendLeft(in room: RoomId) async throws {
        let path = "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/send/m.room.encrypted/"
        for _ in 0..<Self.deadlineSteps {
            guard !world.guestRequests().contains(where: { $0.method == .put && $0.path.hasPrefix(path) }), let deadline = world.time.nextDeadline else {
                return
            }
            await world.time.advance(by: deadline.after)
        }
    }

    /// The most deadlines `untilEncryptedSendLeft(in:)` passes.
    static let deadlineSteps = 8

    /// Submits the membership change `action` in `target`.
    private func membership(_ action: MembershipAction, in target: RoomId) async throws {
        try await launch.submit(MembershipCommand(room: target, action: action), lane: .serial(.room(target)))
    }

    /// Writes the state event `type` / `key` with `content` in the fixture's room.
    private func setState(_ type: String, key: String, _ content: JSONObject) async throws {
        try await launch.submit(
            SetStateCommand(room: room, eventType: try EventType(type), stateKey: StateKey(key), content: content), lane: .serial(.room(room)))
    }

    /// The directory reader a window's directory and previews use, over the guest's device.
    private func directory() -> DirectoryReader {
        DirectoryReader(
            device: OwnDevice(user: world.guest.userId, device: world.guest.deviceId, account: world.key),
            sender: world.server.sender(time: world.time.timeSource))
    }
}

/// Why an action could not be performed.
enum OfferedActionError: Error, Equatable {
    /// The action is not offered to a guest on v1.19, so it has no case.
    case notOffered(AccountAction)
    /// The action's production entry is a window or app component (`performedInTheWindow`).
    case performedInTheWindow(AccountAction)
    /// The guest's own message is not at the server.
    case ownMessageMissing
}
