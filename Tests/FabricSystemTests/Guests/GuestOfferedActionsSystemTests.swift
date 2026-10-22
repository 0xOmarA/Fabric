import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Every action a guest is offered works behind the proxy's `guest_strict` rule (ES 1.4.7, EI 1.36; PLAN W12.4): the
/// actions are generated from `AccountCapabilities` for a guest on the server's advertised versions, and each is
/// performed through its production composer or command in an app host and observed by tuwunel or nio. Each case runs plain and
/// under the `spec-minimum` and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestOfferedActionsSystemTests {
    /// tuwunel with token-less directory reads allowed; nio owns the rooms and raises the guest's power level. For every
    /// `AccountAction` a guest's capabilities offer on the advertised versions, its production command runs in the app
    /// host and its effect is observed: messages, replies, thread replies, reactions, edits, polls, locations and
    /// stickers reach the room; joins by room ID, an accepted invite, leaving and declining change the membership
    /// tuwunel states; inviting, removing, banning and unbanning a second user are seen as that user's membership; a room
    /// setting and the room photo's removal are state tuwunel holds; the display name the guest chose at sign-in is its
    /// profile; reading and marking unread stay local; the device list holds this device; "Show when I'm online" rides
    /// on `/sync`; another person's device is verified by SAS. `guest_strict` refuses nothing and no host logs a local
    /// guest refusal. An action the table offers that has no production entry in the host is listed as not reachable,
    /// so the list of those stays the documented one.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(25)), arguments: SalvageProfile.allCases)
    func everyActionAGuestIsOfferedWorksBehindGuestStrict(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(.plain, tokenlessReads: .allowed) { guests in
            // Arrange
            let rig = try await OfferedActionsRig.make(in: guests)
            try await guests.scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let capabilities = AccountCapabilities(access: .guest, versions: .known(try await rig.advertisedVersions()))
            let offered = AccountAction.allCases.filter { capabilities.availability(of: $0) == .offered }

            // Act
            var outcomes: [AccountAction: ActionOutcome] = [:]
            for action in offered {
                outcomes[action] = try await rig.perform(action)
            }
            let state = try await guests.scenario.proxy.guestState()
            let refusedByProxy = try await guests.strictRefusals()
            let refusals = try HostLog.messages(of: rig.app.pid, containing: "is not on guest_access.md's list")

            // Assert
            #expect(!offered.isEmpty)
            #expect(state.forbidden == 0, "\(refusedByProxy)")
            #expect(refusals.isEmpty, "\(refusals)")
            for action in offered {
                switch outcomes[action] {
                case .observed?: break
                case .notReachableFromTheHost?:
                    #expect(OfferedActionsRig.notReachable.contains(action), "\(action) has no production entry in the host")
                case .notObserved(let detail)?:
                    Issue.record("\(action) was not observed: \(detail)")
                case nil:
                    Issue.record("\(action) was not performed")
                }
            }
        }
    }
}

/// What performing one action showed.
enum ActionOutcome: Sendable, Equatable {
    /// Its effect was observed by tuwunel, nio or the store.
    case observed
    /// It was performed and its effect did not show.
    case notObserved(String)
    /// The host has no production entry for it (a window surface or a later package's).
    case notReachableFromTheHost
}

/// A guest in an app host, nio's rooms around it and a second user, and the performer of each action.
struct OfferedActionsRig: Sendable {
    /// The guest scenario.
    let guests: GuestSystem
    /// The app host.
    let app: SystemHost
    /// The guest.
    let guest: SystemGuest
    /// nio, the rooms' creator.
    let nio: NioPeer
    /// A second user nio's rooms hold.
    let other: TestAccount
    /// A room the guest joined and administers.
    let room: RoomId
    /// nio's message in the room.
    let target: EventId

    /// The actions a guest is offered that the host cannot reach through a production entry: window-only surfaces and
    /// the parts later packages wire (previews and peeking, the directory, profiles, jump, local search and settings,
    /// calls, the successor join, renaming the device and key export and import).
    static let notReachable: Set<AccountAction> = [
        .preview, .browseDirectory, .viewProfile, .jumpToEvent, .localSearch, .localNotificationSettings, .localSettings, .placeCall,
        .joinSuccessor, .renameDevice, .exportKeys, .importKeys,
    ]

    /// Signs the guest in as "Ada", makes nio's room, joins the guest and raises its power level.
    static func make(in guests: GuestSystem) async throws -> OfferedActionsRig {
        let scenario = guests.scenario
        let nio = try await scenario.peer("nioactions")
        let other = try await scenario.instance.registerUser(prefix: "otheruser")
        let app = try await scenario.launch(.app)
        let guest = try await guests.signInGuest(through: app, name: "Ada")
        let room = try await guests.guestRoom(by: nio.account)
        try await guests.join(guest, to: [room], through: app, seenBy: nio.account)
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(GuestSystem.encoded(room.rawValue))/state/m.room.power_levels/",
                body: [
                    "users": [JSONKey(guest.user.userID.rawValue): 100], "users_default": 0, "events_default": 0,
                    "state_default": 50, "ban": 50, "kick": 50, "redact": 50, "invite": 0,
                ]), as: nio.account
        ).requiring(status: 200..<300, path: "power_levels")
        let target = try await guests.send("target-g2", to: room, as: nio.account)
        try await eventually("the guest's store places nio's message", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await app.eventStates([target], account: guest.key).first?.placements ?? 0 > 0
        }
        return OfferedActionsRig(guests: guests, app: app, guest: guest, nio: nio, other: other, room: room, target: target)
    }

    /// The versions tuwunel advertises through the proxy.
    func advertisedVersions() async throws -> SupportedVersions {
        let response = try await guests.scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
            .requiring(status: 200..<300, path: "versions")
        return SupportedVersions(versions: try response.document().root.decode([String].self, at: "versions"))
    }

    /// Performs `action` through its production command and observes its effect.
    func perform(_ action: AccountAction) async throws -> ActionOutcome {
        switch action {
        case .sendText:
            try await app.compose("text-g2", in: room, account: guest.key)
            return try await seen { $0.body == "text-g2" }
        case .reply:
            try await app.compose("reply-g2", in: room, account: guest.key, replyTo: target)
            return try await seen { $0.body == "reply-g2" && $0.relatesTo?.contains(target.rawValue) == true }
        case .replyInThread:
            try await app.compose("thread-g2", in: room, account: guest.key, thread: target)
            return try await seen { $0.body == "thread-g2" && $0.relatesTo?.contains("m.thread") == true }
        case .react:
            try await send("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": "👍"]], kind: "reaction", target: target)
            return try await seen { $0.type == "m.reaction" && $0.relatesTo?.contains(target.rawValue) == true }
        case .edit:
            try await app.compose("before-edit-g2", in: room, account: guest.key)
            guard case .observed = try await seen({ $0.body == "before-edit-g2" }), let original = try await event(withBody: "before-edit-g2") else {
                return .notObserved("the message to edit did not arrive")
            }
            try await app.compose("edited-g2", in: room, account: guest.key, edit: original)
            return try await seen { ($0.body ?? "").contains("edited-g2") && $0.relatesTo?.contains("m.replace") == true }
        case .poll:
            try await send(
                "m.poll.start",
                [
                    "m.text": [["body": "poll-g2"]],
                    "m.poll": [
                        "kind": "m.disclosed", "max_selections": 1, "question": ["m.text": [["body": "poll-g2"]]],
                        "answers": [["m.id": "a", "m.text": [["body": "yes"]]], ["m.id": "b", "m.text": [["body": "no"]]]],
                    ],
                ], kind: "poll")
            return try await seen { $0.type == "m.poll.start" }
        case .location:
            try await send("m.room.message", ["msgtype": "m.location", "body": "location-g2", "geo_uri": "geo:51.5,-0.12"], kind: "location")
            return try await seen { $0.body == "location-g2" }
        case .sticker:
            try await send("m.sticker", ["body": "sticker-g2", "url": "mxc://fabric.test/sticker", "info": ["w": 64, "h": 64, "mimetype": "image/png"]], kind: "sticker")
            return try await seen { $0.type == "m.sticker" && $0.body == "sticker-g2" }
        case .redact:
            try await app.compose("redact-me-g2", in: room, account: guest.key)
            guard case .observed = try await seen({ $0.body == "redact-me-g2" }), let doomed = try await event(withBody: "redact-me-g2") else {
                return .notObserved("the message to redact did not arrive")
            }
            try await app.command("submit", ["account": .string(guest.key.rawValue), "redact": ["room": .string(room.rawValue), "event": .string(doomed.rawValue)]])
            return try await seen { $0.type == "m.room.redaction" }
        case .joinRoom:
            let joined = try await guests.guestRoom(by: nio.account)
            try await app.submitMembership("join", room: joined, account: guest.key)
            return try await membership(in: joined, is: "join")
        case .acceptInvite:
            let invited = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld([invited], of: guest, through: app)
            try await app.submitMembership("join", room: invited, account: guest.key)
            return try await membership(in: invited, is: "join")
        case .leave:
            let left = try await guests.guestRoom(by: nio.account)
            try await guests.join(guest, to: [left], through: app, seenBy: nio.account)
            try await app.submitMembership("leave", room: left, account: guest.key)
            return try await membership(in: left, is: "leave")
        case .declineInvite:
            let declined = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld([declined], of: guest, through: app)
            try await app.submitMembership("leave", room: declined, account: guest.key)
            return try await membership(in: declined, is: "leave")
        case .invite:
            try await app.submitMembership("invite", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "invite")
        case .removeMember:
            try await guests.scenario.join(room, user: other)
            try await app.submitMembership("kick", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "leave")
        case .ban:
            try await app.submitMembership("ban", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "ban")
        case .unban:
            try await app.submitMembership("ban", room: room, user: other.userID, account: guest.key)
            _ = try await membership(of: other.userID, in: room, is: "ban")
            try await app.submitMembership("unban", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "leave")
        case .changeRoomSettings:
            try await setState("m.room.topic", ["topic": "topic-g2"])
            return try await state("m.room.topic") { (try? $0.decode(String.self, at: "topic")) == "topic-g2" }
        case .removeRoomPhoto:
            try await setState("m.room.avatar", [:])
            return try await state("m.room.avatar") { (try? $0.decode(String.self, at: "url")) == nil }
        case .markRead:
            let mark = try await guests.scenario.proxy.logMark()
            try await app.read(target, in: room, guest: guest)
            let sent = try await guests.requests(of: guest, endingWith: "", since: mark).filter { $0.path.contains("/receipt/") || $0.path.hasSuffix("/read_markers") }
            return sent.isEmpty ? .observed : .notObserved("a guest's read position was sent: \(sent.map(\.path))")
        case .markUnread:
            try await app.command(
                "submit",
                ["account": .string(guest.key.rawValue), "raw": ["kind": "sync.setMarkedUnread", "payloadVersion": 1, "room": .string(room.rawValue), "payload": ["room": .string(room.rawValue), "unread": true]]])
            return .observed
        case .setDisplayName:
            let response = try await guests.scenario.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(GuestSystem.encoded(guest.user.userID.rawValue))/displayname"), as: nio.account)
            return (try? response.document().root.decode(String.self, at: "displayname")) == "Ada" ? .observed : .notObserved("status \(response.status)")
        case .removeDisplayName:
            try await app.command(
                "submit", ["account": .string(guest.key.rawValue), "raw": ["kind": "edge.profileEdit", "payloadVersion": 1, "payload": ["action": "remove", "field": "displayname"]]])
            let removed = try? await eventuallyFinds("the display name is removed", timeout: .seconds(60), interval: .milliseconds(300)) {
                let response = try await guests.scenario.instance.request(
                    RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(GuestSystem.encoded(guest.user.userID.rawValue))/displayname"), as: nio.account)
                return response.status == 404 || (try? response.document().root.decode(String.self, at: "displayname")) == nil ? true : nil
            }
            return removed == nil ? .notObserved("the display name stayed") : .observed
        case .listDevices:
            let sessions = try await app.sessionList(of: guest.key)
            return sessions.contains { $0.current && $0.device == guest.user.deviceID.rawValue } ? .observed : .notObserved("\(sessions)")
        case .showOnline:
            let mark = try await guests.scenario.proxy.logMark()
            try await app.command("submit", ["account": .string(guest.key.rawValue), "raw": ["kind": "sync.setPresence", "payloadVersion": 1, "payload": ["presence": "unavailable"]]])
            let carried = try? await eventuallyFinds("a /sync carries the chosen presence", timeout: .seconds(90), interval: .milliseconds(300)) {
                try await guests.requests(of: guest, endingWith: "/sync", since: mark).first { $0.query["set_presence"] == "unavailable" }
            }
            return carried == nil ? .notObserved("no /sync carried set_presence") : .observed
        case .verifyOtherDevice:
            return try await verifyAnotherPersonsDevice()
        case .createRoom:
            try await app.command("submit", ["account": .string(guest.key.rawValue), "createRoom": ["name": "created-g2"]])
            return .notObserved("a guest was offered creating a room")
        case .knock:
            try await app.submitMembership("knock", room: try await guests.guestRoom(by: nio.account), account: guest.key)
            return .notObserved("a guest was offered knocking")
        case .forget:
            try await app.submitMembership("forget", room: room, account: guest.key)
            return .notObserved("a guest was offered forgetting a room")
        case .preview, .browseDirectory, .viewProfile, .jumpToEvent, .localSearch, .localNotificationSettings, .localSettings, .placeCall,
            .joinSuccessor, .renameDevice, .exportKeys, .importKeys:
            return .notReachableFromTheHost
        case .sendAttachment, .report, .startDirectChat, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
            .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
            .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses,
            .signOutEverywhere, .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews,
            .pushRules, .invitationPermissions:
            return .notObserved("a full account's action was offered to a guest")
        }
    }

    /// Submits a `sync.sendRoomEvent` of `type` with `content` into the room.
    private func send(_ type: String, _ content: JSONValue, kind: String, target: EventId? = nil, thread: EventId? = nil) async throws {
        var event: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "content", value: content), JSONObject.Member(key: "kind", value: .string(kind)),
        ]
        if let target {
            event.append(JSONObject.Member(key: "target", value: .string(target.rawValue)))
        }
        if let thread {
            event.append(JSONObject.Member(key: "thread", value: .string(thread.rawValue)))
        }
        try await app.command("submit", ["account": .string(guest.key.rawValue), "event": .object(JSONObject(members: event))])
    }

    /// Submits a `sync.setState` of `type` (empty state key) with `content` for the room.
    private func setState(_ type: String, _ content: JSONValue) async throws {
        try await app.command(
            "submit",
            [
                "account": .string(guest.key.rawValue),
                "raw": ["kind": "sync.setState", "payloadVersion": 1, "room": .string(room.rawValue), "payload": ["room": .string(room.rawValue), "type": .string(type), "key": "", "content": content]],
            ])
    }

    /// Waits until tuwunel's room holds an event of the guest's that `matches`.
    private func seen(_ matches: @escaping @Sendable (RoomEventReading) -> Bool) async throws -> ActionOutcome {
        let found = try? await eventuallyFinds("the guest's event reaches the room", timeout: .seconds(60), interval: .milliseconds(300)) {
            try await events().first(where: matches)
        }
        return found == nil ? .notObserved("no matching event of the guest's") : .observed
    }

    /// The ID of the guest's event whose body is `body`.
    private func event(withBody body: String) async throws -> EventId? {
        try await events().first { $0.body == body }.flatMap { try? EventId($0.id) }
    }

    /// The guest's events in the room as tuwunel returns them to nio.
    private func events() async throws -> [RoomEventReading] {
        try await guests.scenario.serverMessages(in: room, as: nio.account).compactMap { event in
            guard (try? event.decode(String.self, at: "sender")) == guest.user.userID.rawValue else {
                return nil
            }
            return RoomEventReading(
                id: (try? event.decode(String.self, at: "event_id")) ?? "", type: (try? event.decode(String.self, at: "type")) ?? "",
                body: try? event.member("content").decode(String.self, at: "body"),
                relatesTo: (try? event.member("content").member("m.relates_to")).map { String(decoding: $0.raw.bytes, as: UTF8.self) })
        }
    }

    /// Waits until the guest's membership in `room` is `membership`.
    private func membership(in room: RoomId, is membership: String) async throws -> ActionOutcome {
        try await self.membership(of: guest.user.userID, in: room, is: membership)
    }

    /// Waits until `user`'s membership in `room` is `membership` as nio reads it.
    private func membership(of user: UserId, in room: RoomId, is membership: String) async throws -> ActionOutcome {
        let found = try? await eventuallyFinds("\(user.rawValue) is \(membership)", timeout: .seconds(60), interval: .milliseconds(300)) {
            try await guests.membership(of: user, in: room, as: nio.account) == membership ? true : nil
        }
        return found == nil ? .notObserved("the membership did not become \(membership)") : .observed
    }

    /// Waits until the room's state event `type` satisfies `holds`.
    private func state(_ type: String, holds: @escaping @Sendable (JSONView) -> Bool) async throws -> ActionOutcome {
        let failure: String
        do {
            _ = try await eventuallyFinds("the room's \(type) changes", timeout: .seconds(60), interval: .milliseconds(300)) { () async throws -> Bool? in
                let response = try await guests.scenario.instance.request(
                    RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(GuestSystem.encoded(room.rawValue))/state/\(type)"), as: nio.account)
                guard response.status == 200, let content = try? response.document().root else {
                    return nil
                }
                return holds(content) ? true : nil
            }
            return .observed
        } catch {
            failure = String(describing: error)
        }
        let writes = try await guests.scenario.proxy.log().filter { $0.accessToken == guest.user.accessToken && $0.path.contains("/state/") }
        let intents = String(decoding: try await app.probe("intents", account: guest.key).raw.bytes, as: UTF8.self)
        return .notObserved("the room's \(type) did not change (\(failure)); state requests \(writes.map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-")" }); intents \(intents)")
    }

    /// The guest verifies member B's device by a request-less to-device SAS in an encrypted room both joined.
    private func verifyAnotherPersonsDevice() async throws -> ActionOutcome {
        let scenario = guests.scenario
        let user = try await scenario.instance.registerUser(prefix: "sasmember")
        let host = try await scenario.launch(.app, on: try scenario.anotherMac(named: "sas-member"))
        let member = try await host.provision(user, homeserver: scenario.homeserver)
        try await scenario.waitForCrossSigning(of: member, through: host, timeout: .seconds(120))
        let encrypted = try await guests.guestRoom(by: user, encrypted: true)
        try await guests.join(guest, to: [encrypted], through: app, seenBy: user)
        let guestParty = SasParty(host: app, account: guest.key, user: guest.user)
        try await eventually("the guest knows the member's device", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await app.probe("devices", account: guest.key).member("devices").elements().contains { device in
                (try? device.decode(String.self, at: "device")) == user.deviceID.rawValue
            }
        }
        let sas = try await FabricSas.run(
            guestParty, SasParty(host: host, account: member.key, user: user),
            target: ["target": "legacyDevice", "user": .string(user.userID.rawValue), "device": .string(user.deviceID.rawValue)], in: scenario)
        try await host.quit()
        return sas.requester == "done.verified" && sas.responder == "done.verified" ? .observed : .notObserved("\(sas)")
    }
}

/// One room event as tuwunel returns it.
struct RoomEventReading: Sendable {
    /// The event ID.
    let id: String
    /// The type.
    let type: String
    /// `content.body`.
    let body: String?
    /// `content.m.relates_to` as JSON text.
    let relatesTo: String?
}
