import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Every action a guest is offered works behind the proxy's `guest_strict` rule (ES 1.4.7, EI 1.36; PLAN W12.4): the
/// actions are generated from `AccountCapabilities` for a guest on the server's advertised versions, and each is
/// performed in both roles through its production command, composer or the component the window's pane uses (the
/// host's window lines), and observed by tuwunel, nio or the store. Each case runs plain and under the `spec-minimum`
/// and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestOfferedActionsSystemTests {
    /// tuwunel with token-less directory reads allowed; nio owns the rooms and raises the guest's power level. For every
    /// `AccountAction` a guest's capabilities offer on the advertised versions, the app host performs it and its effect is
    /// observed: messages, replies, thread replies, reactions, edits, polls, locations and stickers reach the room;
    /// joins by a link's room ID and servers, by an alias the server resolves, from a preview and from the directory
    /// list, an accepted invite, leaving, declining and joining an upgraded room's successor change the membership tuwunel
    /// states; inviting, removing, banning and unbanning a second user are seen as that user's membership; a room setting
    /// and the room photo's removal are state tuwunel holds; a world-readable room's preview shows its summary and peeks
    /// its message; another person's profile shows their name; a permalink to an event the store does not hold is placed
    /// from its context; local search finds nio's message; the display name the guest chose at sign-in is its profile and
    /// its removal empties it; this Mac is renamed at the server; room keys are exported to a file and imported back;
    /// reading, marking a room unread and the local settings are what the store holds; the device list holds this device; "Show when I'm
    /// online" rides on `/sync`; another person's device is verified by SAS. The app then quits, the agent takes the
    /// account over and performs every offered action its owner carries out (`OfferedActionsRig.appOnly` lists the
    /// window's own reads and the app's jobs, which it does not), each observed the same way. `guest_strict` refuses
    /// nothing and neither host logs a local guest refusal. Placing a call is the only action the host cannot reach
    /// (`notReachable`): it needs the window's call media, and `GuestWindowCompositionTests` places one from the
    /// production window.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(40)), arguments: SalvageProfile.allCases)
    func everyActionAGuestIsOfferedWorksBehindGuestStrict(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(.plain, tokenlessReads: .allowed) { guests in
            // Arrange
            let rig = try await OfferedActionsRig.make(in: guests)
            try await guests.scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let capabilities = AccountCapabilities(access: .guest, versions: .known(try await rig.advertisedVersions()))
            let offered = AccountAction.allCases.filter { capabilities.availability(of: $0) == .offered }
            let agentActions = offered.filter { !OfferedActionsRig.appOnly.contains($0) }

            // Act
            var appOutcomes: [AccountAction: ActionOutcome] = [:]
            for action in offered {
                appOutcomes[action] = try await rig.perform(action, through: rig.app, in: .app)
            }
            try await rig.app.quit()
            let agent = try await guests.scenario.launch(.agent)
            try await agent.waitForOwning(rig.guest.key, timeout: .seconds(90))
            var agentOutcomes: [AccountAction: ActionOutcome] = [:]
            for action in agentActions {
                agentOutcomes[action] = try await rig.perform(action, through: agent, in: .agent)
            }
            let state = try await guests.scenario.proxy.guestState()
            let refusedByProxy = try await guests.strictRefusals()
            let refusals = try [rig.app, agent].flatMap { host in try HostLog.messages(of: host.pid, containing: "is not on guest_access.md's list") }

            // Assert
            #expect(!offered.isEmpty)
            #expect(OfferedActionsRig.appOnly.isSubset(of: Set(offered)), "\(OfferedActionsRig.appOnly.subtracting(offered)) is not offered")
            #expect(state.forbidden == 0, "\(refusedByProxy)")
            #expect(refusals.isEmpty, "\(refusals)")
            for (leg, actions, outcomes) in [(OfferedActionsLeg.app, offered, appOutcomes), (.agent, agentActions, agentOutcomes)] {
                for action in actions {
                    switch outcomes[action] {
                    case .observed?: break
                    case .notReachableFromTheHost?:
                        #expect(OfferedActionsRig.notReachable.contains(action), "\(action) has no production entry in the \(leg) host")
                    case .notObserved(let detail)?:
                        Issue.record("\(action) was not observed in the \(leg): \(detail)")
                    case nil:
                        Issue.record("\(action) was not performed in the \(leg)")
                    }
                }
            }
        }
    }
}

/// The role a leg of the scenario performs the actions in.
enum OfferedActionsLeg: Sendable, CustomStringConvertible {
    /// The app owns the guest; the window's reads run there too.
    case app
    /// The agent owns the guest and carries out its commands.
    case agent

    /// The role's name.
    var description: String {
        switch self {
        case .app: "app"
        case .agent: "agent"
        }
    }
}

/// What performing one action showed.
enum ActionOutcome: Sendable, Equatable {
    /// Its effect was observed by tuwunel, nio or the store.
    case observed
    /// It was performed and its effect did not show.
    case notObserved(String)
    /// The host has no production entry for it.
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
    /// A room nio filled with its first message and then more than a sync's timeline holds.
    let jumpRoom: RoomId
    /// The jump room's first message.
    let jumpTarget: EventId

    /// The name nio's profile holds.
    static let nioName = "Nio g2"

    /// The actions a guest is offered that the host cannot reach: placing a call needs the window's call media
    /// (`AccountCalls`), so the production window places one in `GuestWindowCompositionTests`.
    static let notReachable: Set<AccountAction> = [.placeCall]

    /// The offered actions only the app performs: the window's own reads (previews and peeking, the directory, profiles,
    /// jumps, local search, the device list, the read position the window's attention gives), its local settings,
    /// the app's key file jobs (`appOnly`), verification, which the window runs, the call, and "Show when I'm online",
    /// whose choice only the app's `/sync` carries (the agent always sends `offline`, DC 6.3). Every other offered action
    /// is a command the owner carries out, so the agent performs it as well.
    static let appOnly: Set<AccountAction> = [
        .preview, .browseDirectory, .viewProfile, .jumpToEvent, .localSearch, .listDevices, .markRead, .localNotificationSettings,
        .localSettings, .exportKeys, .importKeys, .verifyOtherDevice, .placeCall, .showOnline,
    ]

    /// Fills the jump room, signs the guest in as "Ada", makes nio's room, joins the guest and raises its power level.
    static func make(in guests: GuestSystem) async throws -> OfferedActionsRig {
        let scenario = guests.scenario
        let nio = try await scenario.peer("nioactions")
        let other = try await scenario.instance.registerUser(prefix: "otheruser")
        let jumpRoom = try await guests.guestRoom(by: nio.account)
        let jumpTarget = try await guests.send("jump-target-g2", to: jumpRoom, as: nio.account)
        for index in 0..<30 {
            _ = try await guests.send("jump-filler-\(index)", to: jumpRoom, as: nio.account)
        }
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/profile/\(GuestSystem.encoded(nio.account.userID.rawValue))/displayname",
                body: ["displayname": .string(nioName)]), as: nio.account
        ).requiring(status: 200..<300, path: "displayname")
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
        return OfferedActionsRig(
            guests: guests, app: app, guest: guest, nio: nio, other: other, room: room, target: target, jumpRoom: jumpRoom, jumpTarget: jumpTarget)
    }

    /// The versions tuwunel advertises through the proxy.
    func advertisedVersions() async throws -> SupportedVersions {
        let response = try await guests.scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
            .requiring(status: 200..<300, path: "versions")
        return SupportedVersions(versions: try response.document().root.decode([String].self, at: "versions"))
    }

    /// Performs `action` through `host`, the owner in `leg`, and observes its effect.
    func perform(_ action: AccountAction, through host: SystemHost, in leg: OfferedActionsLeg) async throws -> ActionOutcome {
        let tag = "\(leg)-g2"
        switch action {
        case .sendText:
            try await host.compose("text-\(tag)", in: room, account: guest.key)
            return try await seen { $0.body == "text-\(tag)" }
        case .reply:
            try await host.compose("reply-\(tag)", in: room, account: guest.key, replyTo: target)
            return try await seen { $0.body == "reply-\(tag)" && $0.relatesTo?.contains(target.rawValue) == true }
        case .replyInThread:
            try await host.compose("thread-\(tag)", in: room, account: guest.key, thread: target)
            return try await seen { $0.body == "thread-\(tag)" && $0.relatesTo?.contains("m.thread") == true }
        case .react:
            let key = leg == .app ? "👍" : "🎉"
            let expected = leg == .app ? 1 : 2
            try await send("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]], kind: "reaction", target: target, through: host)
            let reacted = try? await eventuallyFinds("the guest's reaction reaches the room", timeout: .seconds(60), interval: .milliseconds(300)) { () async throws -> Bool? in
                try await events().filter { $0.type == "m.reaction" && $0.relatesTo?.contains(target.rawValue) == true }.count >= expected ? true : nil
            }
            return reacted == nil ? .notObserved("fewer than \(expected) reactions of the guest's") : .observed
        case .edit:
            try await host.compose("before-edit-\(tag)", in: room, account: guest.key)
            guard case .observed = try await seen({ $0.body == "before-edit-\(tag)" }), let original = try await event(withBody: "before-edit-\(tag)") else {
                return .notObserved("the message to edit did not arrive")
            }
            try await host.compose("edited-\(tag)", in: room, account: guest.key, edit: original)
            return try await seen { ($0.body ?? "").contains("edited-\(tag)") && $0.relatesTo?.contains("m.replace") == true }
        case .poll:
            try await send(
                "m.poll.start",
                [
                    "m.text": [["body": .string("poll-\(tag)")]],
                    "m.poll": [
                        "kind": "m.disclosed", "max_selections": 1, "question": ["m.text": [["body": .string("poll-\(tag)")]]],
                        "answers": [["m.id": "a", "m.text": [["body": "yes"]]], ["m.id": "b", "m.text": [["body": "no"]]]],
                    ],
                ], kind: "poll", through: host)
            return try await seen { $0.type == "m.poll.start" && $0.raw.contains("poll-\(tag)") }
        case .location:
            try await send("m.room.message", ["msgtype": "m.location", "body": .string("location-\(tag)"), "geo_uri": "geo:51.5,-0.12"], kind: "location", through: host)
            return try await seen { $0.body == "location-\(tag)" }
        case .sticker:
            try await send(
                "m.sticker", ["body": .string("sticker-\(tag)"), "url": "mxc://fabric.test/sticker", "info": ["w": 64, "h": 64, "mimetype": "image/png"]], kind: "sticker",
                through: host)
            return try await seen { $0.type == "m.sticker" && $0.body == "sticker-\(tag)" }
        case .redact:
            try await host.compose("redact-me-\(tag)", in: room, account: guest.key)
            guard case .observed = try await seen({ $0.body == "redact-me-\(tag)" }), let doomed = try await event(withBody: "redact-me-\(tag)") else {
                return .notObserved("the message to redact did not arrive")
            }
            try await host.command("submit", ["account": .string(guest.key.rawValue), "redact": ["room": .string(room.rawValue), "event": .string(doomed.rawValue)]])
            return try await seen { $0.type == "m.room.redaction" && $0.raw.contains(doomed.rawValue) }
        case .joinRoom:
            return try await joinEveryWay(through: host, in: leg)
        case .acceptInvite:
            let invited = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld([invited], of: guest, through: host)
            try await host.submitMembership("join", room: invited, account: guest.key)
            return try await membership(in: invited, is: "join")
        case .leave:
            let left = try await guests.guestRoom(by: nio.account)
            try await guests.join(guest, to: [left], through: host, seenBy: nio.account)
            try await host.submitMembership("leave", room: left, account: guest.key)
            return try await membership(in: left, is: "leave")
        case .declineInvite:
            let declined = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld([declined], of: guest, through: host)
            try await host.submitMembership("leave", room: declined, account: guest.key)
            return try await membership(in: declined, is: "leave")
        case .joinSuccessor:
            return try await joinSuccessor(through: host)
        case .invite:
            try await host.submitMembership("invite", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "invite")
        case .removeMember:
            try await guests.scenario.join(room, user: other)
            try await host.submitMembership("kick", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "leave")
        case .ban:
            try await host.submitMembership("ban", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "ban")
        case .unban:
            try await host.submitMembership("ban", room: room, user: other.userID, account: guest.key)
            _ = try await membership(of: other.userID, in: room, is: "ban")
            try await host.submitMembership("unban", room: room, user: other.userID, account: guest.key)
            return try await membership(of: other.userID, in: room, is: "leave")
        case .changeRoomSettings:
            try await setState("m.room.topic", ["topic": .string("topic-\(tag)")], through: host)
            return try await state("m.room.topic", through: host) { (try? $0.decode(String.self, at: "topic")) == "topic-\(tag)" }
        case .removeRoomPhoto:
            try await setState("m.room.avatar", ["url": "mxc://fabric.test/photo"], through: host)
            _ = try await state("m.room.avatar", through: host) { (try? $0.decode(String.self, at: "url")) != nil }
            try await setState("m.room.avatar", [:], through: host)
            return try await state("m.room.avatar", through: host) { (try? $0.decode(String.self, at: "url")) == nil }
        case .preview:
            let previewed = try await nioRoom(named: "preview-\(tag)", directory: false, alias: nil)
            let answer = try await host.command("preview", ["account": .string(guest.key.rawValue), "room": .string(previewed.room.rawValue)])
            return try Self.peeked(previewed.message, in: answer)
        case .browseDirectory:
            let listed = try await nioRoom(named: "directory-\(tag)", directory: true, alias: nil)
            let rooms = try await directoryRooms(through: host)
            return rooms.contains(listed.room) ? .observed : .notObserved("the directory listed \(rooms)")
        case .viewProfile:
            let answer = try await host.command("profile", ["account": .string(guest.key.rawValue), "user": .string(nio.account.userID.rawValue)])
            let name = try? answer.decode(String.self, at: "displayName")
            return name == Self.nioName ? .observed : .notObserved("the profile answered \(String(describing: answer))")
        case .jumpToEvent:
            return try await jumpToAnEventTheStoreDoesNotHold(through: host)
        case .localSearch:
            let found = try? await eventuallyFinds("local search finds nio's message", timeout: .seconds(60), interval: .milliseconds(300)) { () async throws -> Bool? in
                let events = try await host.command("searchMessages", ["account": .string(guest.key.rawValue), "text": "target"]).decode([String].self, at: "events")
                return events.contains(target.rawValue) ? true : nil
            }
            return found == nil ? .notObserved("no search page held nio's message") : .observed
        case .markRead:
            let mark = try await guests.scenario.proxy.logMark()
            try await host.read(target, in: room, guest: guest)
            let sent = try await guests.requests(of: guest, endingWith: "", since: mark).filter { $0.path.contains("/receipt/") || $0.path.hasSuffix("/read_markers") }
            return sent.isEmpty ? .observed : .notObserved("a guest's read position was sent: \(sent.map(\.path))")
        case .markUnread:
            let marked = try await guests.guestRoom(by: nio.account)
            try await guests.join(guest, to: [marked], through: host, seenBy: nio.account)
            try await guests.waitUntilHeld([marked], of: guest, through: host)
            try await host.command(
                "submit",
                ["account": .string(guest.key.rawValue), "raw": ["kind": "sync.setMarkedUnread", "payloadVersion": 1, "room": .string(marked.rawValue), "payload": ["room": .string(marked.rawValue), "unread": true]]])
            let flagged = try? await eventuallyFinds("the store marks the room unread", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await host.probe("room", account: guest.key, room: marked).decode(Bool.self, at: "markedUnread") ? true : nil
            }
            return flagged == nil ? .notObserved("the room was not marked unread") : .observed
        case .localNotificationSettings:
            try await host.command("notificationSettings", ["account": .string(guest.key.rawValue), "deviceDelivery": "off"])
            try await host.command("notificationSettings", ["account": .string(guest.key.rawValue), "deviceDelivery": "on"])
            return .observed
        case .localSettings:
            try await host.command("storageSettings", ["account": .string(guest.key.rawValue), "budgetBytes": 2_000_000_000, "keepAllEncryptedHistory": true])
            let applied = try? await eventuallyFinds("the owner applies the storage settings", timeout: .seconds(60), interval: .milliseconds(200)) {
                let storage = try await host.probe("storage", account: guest.key)
                return try storage.decode(Int64.self, at: "budgetBytes") == 2_000_000_000 && storage.decode(Bool.self, at: "keepAllEncryptedHistory") ? true : nil
            }
            return applied == nil ? .notObserved("the storage settings were not applied") : .observed
        case .setDisplayName:
            let name = leg == .app ? "Ada" : "Ada in the agent"
            if leg == .agent {
                try await host.command(
                    "submit",
                    ["account": .string(guest.key.rawValue), "raw": ["kind": "edge.profileEdit", "payloadVersion": 1, "payload": ["action": "set", "field": "displayname", "value": .string(name)]]])
            }
            return try await displayName(is: name)
        case .removeDisplayName:
            try await host.command(
                "submit", ["account": .string(guest.key.rawValue), "raw": ["kind": "edge.profileEdit", "payloadVersion": 1, "payload": ["action": "remove", "field": "displayname"]]])
            return try await displayName(is: nil)
        case .listDevices:
            let sessions = try await host.sessionList(of: guest.key)
            return sessions.contains { $0.current && $0.device == guest.user.deviceID.rawValue } ? .observed : .notObserved("\(sessions)")
        case .renameDevice:
            let name = "Ada's Mac \(tag)"
            let answer = try await host.command(
                "renameSession", ["account": .string(guest.key.rawValue), "device": .string(guest.user.deviceID.rawValue), "name": .string(name)])
            return try await deviceName(is: name, after: answer)
        case .exportKeys:
            let exported = try await exportRoomKeys(through: host, tag: "export-\(tag)")
            return exported.sessions > 0 ? .observed : .notObserved("the export held no session")
        case .importKeys:
            let exported = try await exportRoomKeys(through: host, tag: "import-\(tag)")
            let answer = try await host.command(
                "importKeys", ["account": .string(guest.key.rawValue), "file": .string(exported.file.path), "passphrase": .string(exported.passphrase)])
            let merged = try answer.decode(Int.self, at: "imported") + answer.decode(Int.self, at: "skipped")
            let lost = try answer.decode(Int.self, at: "rejected") + answer.decode(Int.self, at: "undecodable") + answer.decode(Int.self, at: "unattributable")
            return exported.sessions > 0 && merged == exported.sessions && lost == 0 ? .observed : .notObserved("\(exported.sessions) exported, import \(String(describing: answer))")
        case .showOnline:
            let presence = leg == .app ? "unavailable" : "online"
            let mark = try await guests.scenario.proxy.logMark()
            try await host.command("submit", ["account": .string(guest.key.rawValue), "raw": ["kind": "sync.setPresence", "payloadVersion": 1, "payload": ["presence": .string(presence)]]])
            let carried = try? await eventuallyFinds("a /sync carries the chosen presence", timeout: .seconds(90), interval: .milliseconds(300)) {
                try await guests.requests(of: guest, endingWith: "/sync", since: mark).first { $0.query["set_presence"] == presence }
            }
            return carried == nil ? .notObserved("no /sync carried set_presence") : .observed
        case .verifyOtherDevice:
            return try await verifyAnotherPersonsDevice()
        case .placeCall:
            return .notReachableFromTheHost
        case .createRoom:
            try await host.command("submit", ["account": .string(guest.key.rawValue), "createRoom": ["name": "created-g2"]])
            return .notObserved("a guest was offered creating a room")
        case .knock:
            try await host.submitMembership("knock", room: try await guests.guestRoom(by: nio.account), account: guest.key)
            return .notObserved("a guest was offered knocking")
        case .forget:
            try await host.submitMembership("forget", room: room, account: guest.key)
            return .notObserved("a guest was offered forgetting a room")
        case .sendAttachment, .report, .startDirectChat, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
            .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
            .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses,
            .signOutEverywhere, .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews,
            .pushRules, .invitationPermissions:
            return .notObserved("a full account's action was offered to a guest")
        }
    }

    /// Joins every way the window offers in `leg`: in the app a link's room ID with its servers, an alias the server
    /// resolves, a room shown in a preview and an entry of the directory list (each a `sync.membership` join by room ID,
    /// the route `guest_access.md` lists); in the agent, whose owner runs the join a notification's Accept or the inbox
    /// brings, the room ID. Observed when nio sees the guest joined to every room.
    private func joinEveryWay(through host: SystemHost, in leg: OfferedActionsLeg) async throws -> ActionOutcome {
        let server = guests.scenario.instance.serverName
        var joined: [RoomId] = []
        let linked = try await guests.guestRoom(by: nio.account)
        try await host.submitMembership("join", room: linked, via: [server], account: guest.key)
        joined.append(linked)
        if leg == .app {
            let aliased = try await nioRoom(named: "alias-g2", directory: false, alias: "aliasg2\(UUID().uuidString.prefix(6).lowercased())")
            guard let alias = aliased.alias else {
                return .notObserved("the aliased room has no alias")
            }
            let resolved = try await host.command("resolveAlias", ["account": .string(guest.key.rawValue), "alias": .string(alias)])
            let room = try resolved.decode(RoomId.self, at: "room")
            let servers = try resolved.decode([String].self, at: "servers")
            try await host.submitMembership("join", room: room, via: servers, account: guest.key)
            joined.append(room)
            let previewed = try await nioRoom(named: "join-preview-g2", directory: false, alias: nil)
            let preview = try await host.command("preview", ["account": .string(guest.key.rawValue), "room": .string(previewed.room.rawValue)])
            guard case .observed = try Self.peeked(previewed.message, in: preview) else {
                return .notObserved("the room to join from its preview was not previewed: \(String(describing: preview))")
            }
            try await host.submitMembership("join", room: try preview.decode(RoomId.self, at: "room"), account: guest.key)
            joined.append(previewed.room)
            let listed = try await nioRoom(named: "join-directory-g2", directory: true, alias: nil)
            guard try await directoryRooms(through: host).contains(listed.room) else {
                return .notObserved("the directory did not list the room to join")
            }
            try await host.submitMembership("join", room: listed.room, account: guest.key)
            joined.append(listed.room)
        }
        for room in joined {
            guard case .observed = try await membership(in: room, is: "join") else {
                return .notObserved("the guest did not join \(room.rawValue) (\(joined.firstIndex(of: room) ?? -1) of the routes)")
            }
        }
        return .observed
    }

    /// nio upgrades a room the guest joined (tuwunel copies its join rule and guest access); the guest's "Join the new
    /// room" joins the successor.
    private func joinSuccessor(through host: SystemHost) async throws -> ActionOutcome {
        let old = try await guests.guestRoom(by: nio.account)
        try await guests.join(guest, to: [old], through: host, seenBy: nio.account)
        let upgraded = try await guests.scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(GuestSystem.encoded(old.rawValue))/upgrade", body: ["new_version": "11"]),
            as: nio.account
        ).requiring(status: 200..<300, path: "upgrade").document().root.decode(String.self, at: "replacement_room")
        let successor = try RoomId(upgraded)
        try await host.command(
            "joinSuccessor",
            [
                "account": .string(guest.key.rawValue), "room": .string(old.rawValue), "successor": .string(successor.rawValue),
                "tombstoneSender": .string(nio.account.userID.rawValue),
            ])
        return try await membership(in: successor, is: "join")
    }

    /// A public room nio makes that guests may join, whose history is world-readable, holding one message of nio's;
    /// published in the directory when `directory`, with the local alias `alias` when given.
    private func nioRoom(named name: String, directory: Bool, alias: String?) async throws -> NioRoom {
        var body: [JSONObject.Member] = [
            JSONObject.Member(key: "preset", value: "public_chat"), JSONObject.Member(key: "name", value: .string(name)),
            JSONObject.Member(key: "visibility", value: directory ? "public" : "private"),
            JSONObject.Member(
                key: "initial_state",
                value: [
                    ["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]],
                    ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": "world_readable"]],
                ]),
        ]
        if let alias {
            body.append(JSONObject.Member(key: "room_alias_name", value: .string(alias)))
        }
        let text = try await guests.scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: .object(JSONObject(members: body))), as: nio.account
        ).requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        let room = try RoomId(text)
        let message = try await guests.send("\(name)-message", to: room, as: nio.account)
        return NioRoom(room: room, message: message, alias: alias.map { "#\($0):\(guests.scenario.instance.serverName)" })
    }

    /// Whether a preview line's `answer` shows a world-readable room whose peek holds `message`.
    private static func peeked(_ message: EventId, in answer: JSONView) throws -> ActionOutcome {
        let events = try answer.member("events").elements().compactMap { try? $0.decode(String.self, at: "event_id") }
        guard try answer.decode(Bool.self, at: "worldReadable"), try answer.decode(String.self, at: "content") == "peeked", events.contains(message.rawValue) else {
            return .notObserved("the preview showed \(String(describing: answer))")
        }
        return .observed
    }

    /// The rooms the directory line lists.
    private func directoryRooms(through host: SystemHost) async throws -> [RoomId] {
        try await host.command("directory", ["account": .string(guest.key.rawValue)]).member("rooms").elements().map { try $0.decode(RoomId.self, at: "room") }
    }

    /// The guest joins the jump room, whose first message lies more than a sync's timeline before its newest, while the
    /// proxy refuses the guest's `/messages` of that room, so no background page (the notification gap fill) places the
    /// message; a permalink to it is then placed from `GET /rooms/{roomId}/context/{eventId}`.
    private func jumpToAnEventTheStoreDoesNotHold(through host: SystemHost) async throws -> ActionOutcome {
        let proxy = guests.scenario.proxy
        let escaped = NSRegularExpression.escapedPattern(for: jumpRoom.rawValue).replacingOccurrences(of: ":", with: "(?:[:]|%3A)")
            .replacingOccurrences(of: "!", with: "(?:!|%21)")
        let noHistory = try await proxy.addRule(
            ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/" + escaped + "/messages$", token: guest.user.accessToken),
            .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "no history in this test"])), forward: .never))
        let joining = try await proxy.logMark()
        try await guests.join(guest, to: [jumpRoom], through: host, seenBy: nio.account)
        let newest = try await guests.send("jump-newest-g2", to: jumpRoom, as: nio.account)
        try await eventually("the guest's store places nio's newest message", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await host.eventStates([newest], account: guest.key).first?.placements ?? 0 > 0
        }
        guard try await host.eventStates([jumpTarget], account: guest.key).first?.placements == 0 else {
            let reads = try await guests.requests(of: guest, endingWith: "", since: joining).filter { !$0.path.hasSuffix("/sync") }
            try await proxy.removeRule(noHistory)
            return .notObserved("the store already held the message, so the jump would ask nothing; requests \(reads.map { "\($0.method) \($0.path) \($0.query)" })")
        }
        let mark = try await guests.scenario.proxy.logMark()
        let result = try await host.command("jump", ["account": .string(guest.key.rawValue), "room": .string(jumpRoom.rawValue), "event": .string(jumpTarget.rawValue)])
        let context = try await guests.requests(of: guest, endingWith: "", since: mark).filter { $0.path.contains("/context/") && $0.status == 200 }
        try await proxy.removeRule(noHistory)
        guard try result.decode(String.self, at: "result") == "placed", !context.isEmpty else {
            return .notObserved("the jump answered \(String(describing: result)) after \(context.count) context reads")
        }
        return .observed
    }

    /// nio's encrypted room the guest joined and sent one message into, so its store holds the guest's own room key,
    /// exported through `host` into a new file; the file, its passphrase and the sessions the export wrote.
    private func exportRoomKeys(through host: SystemHost, tag: String) async throws -> ExportedKeys {
        let encrypted = try await guests.guestRoom(by: nio.account, encrypted: true)
        try await guests.join(guest, to: [encrypted], through: host, seenBy: nio.account)
        try await host.compose("secret-\(tag)", in: encrypted, account: guest.key)
        try await eventually("the guest's encrypted message reaches the room", timeout: .seconds(90), interval: .milliseconds(300)) {
            try await guests.scenario.serverMessages(in: encrypted, as: nio.account).contains { message in
                (try? message.decode(String.self, at: "sender")) == guest.user.userID.rawValue && (try? message.decode(String.self, at: "type")) == "m.room.encrypted"
            }
        }
        let file = try TestScratch.newFolder(named: "keys-\(tag)").appending(path: "keys.txt")
        let passphrase = "export passphrase \(tag)"
        let answer = try await host.command(
            "exportKeys", ["account": .string(guest.key.rawValue), "file": .string(file.path), "passphrase": .string(passphrase)], timeout: .seconds(120))
        return ExportedKeys(file: file, passphrase: passphrase, sessions: try answer.decode(Int.self, at: "sessions"))
    }

    /// Waits until tuwunel's profile of the guest names `name` (none when `nil`).
    private func displayName(is name: String?) async throws -> ActionOutcome {
        let found = try? await eventuallyFinds("the guest's display name is \(name ?? "removed")", timeout: .seconds(60), interval: .milliseconds(300)) {
            let response = try await guests.scenario.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(GuestSystem.encoded(guest.user.userID.rawValue))/displayname"), as: nio.account)
            let stored = response.status == 200 ? try? response.document().root.decode(String.self, at: "displayname") : nil
            return stored == name ? true : nil
        }
        return found == nil ? .notObserved("the display name did not become \(name ?? "absent")") : .observed
    }

    /// Waits until tuwunel names this device `name`, after the rename line answered `answer`.
    private func deviceName(is name: String, after answer: JSONView) async throws -> ActionOutcome {
        let found = try? await eventuallyFinds("the device is named \(name)", timeout: .seconds(60), interval: .milliseconds(300)) {
            let response = try await guests.scenario.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices/\(GuestSystem.encoded(guest.user.deviceID.rawValue))"), as: guest.user)
            return (try? response.document().root.decode(String.self, at: "display_name")) == name ? true : nil
        }
        return found == nil ? .notObserved("the device was not renamed; the line answered \(String(describing: answer))") : .observed
    }

    /// Submits a `sync.sendRoomEvent` of `type` with `content` into the room through `host`.
    private func send(_ type: String, _ content: JSONValue, kind: String, target: EventId? = nil, through host: SystemHost) async throws {
        var event: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "content", value: content), JSONObject.Member(key: "kind", value: .string(kind)),
        ]
        if let target {
            event.append(JSONObject.Member(key: "target", value: .string(target.rawValue)))
        }
        try await host.command("submit", ["account": .string(guest.key.rawValue), "event": .object(JSONObject(members: event))])
    }

    /// Submits a `sync.setState` of `type` (empty state key) with `content` for the room through `host`.
    private func setState(_ type: String, _ content: JSONValue, through host: SystemHost) async throws {
        try await host.command(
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
                relatesTo: (try? event.member("content").member("m.relates_to")).map { String(decoding: $0.raw.bytes, as: UTF8.self) },
                raw: String(decoding: event.raw.bytes, as: UTF8.self))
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
    private func state(_ type: String, through host: SystemHost, holds: @escaping @Sendable (JSONView) -> Bool) async throws -> ActionOutcome {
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
        let intents = String(decoding: try await host.probe("intents", account: guest.key).raw.bytes, as: UTF8.self)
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

/// A room nio made for one action, with its one message and its alias.
struct NioRoom: Sendable {
    /// The room.
    let room: RoomId
    /// nio's message.
    let message: EventId
    /// The room's alias, when it has one.
    let alias: String?
}

/// A key export the guest made.
struct ExportedKeys: Sendable {
    /// The file.
    let file: URL
    /// The passphrase.
    let passphrase: String
    /// The sessions it holds.
    let sessions: Int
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
    /// The whole event as JSON text.
    let raw: String
}
