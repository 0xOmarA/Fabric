import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The composer's room commands in the composed window (ES 1.8.6 rule 10): a command typed in a room's composer and sent
/// with Return is carried out for that room through the account's inbox, read back from the store as the intent the owner
/// imported, never from a mock; what cannot be done is said in a sheet.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlashCommandsCompositionTests {
    /// Power levels making the account an admin, so the room's rules (DC 9.7) let it moderate and set the topic.
    static let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":100}}"#)

    /// `/invite @user` queues the invitation of that person to the composer's room and empties the composer.
    @Test func inviteCommandQueuesTheInvitationOfTheNamedPerson() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.openRoom(open.rooms[1])
        let bob = try UserId("@bob:fabric.test")

        // Act
        await open.sendInComposer("/invite @bob:fabric.test")
        let memberships = try await open.payloads(of: MembershipKind.self, count: 1, orOnceEnded: { await open.commandWorkEnded() })
        let composerText = open.window.pane.composer?.textView.string
        await open.close()

        // Assert
        #expect(memberships.map(\.room) == [open.rooms[1]])
        #expect(memberships.map(\.action) == [.invite(bob)])
        #expect(composerText == "")
        #expect(open.window.statistics.slashCommands == 1)
    }

    /// `/invite` of someone who blocks invitations (`invite_permission.md`): the server's 403 `M_INVITE_BLOCKED` stands
    /// after the member event is read back, and a sheet says so, since the composer no longer holds the command.
    @Test func inviteCommandSaysWhenThePersonBlocksInvitations() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!room0:fabric.test/invite", status: 403, body: #"{"errcode":"M_INVITE_BLOCKED","error":"blocked"}"#)
        transport.answer(
            .get, "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.member/@bob:fabric.test", status: 404,
            body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
        await open.openRoom(open.rooms[0])

        // Act
        await open.sendInComposer("/invite @bob:fabric.test")
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(told == [RoomAdminCopy.failure(.connection(.refused(.inviteBlocked)))])
        #expect(told == ["That person does not accept invitations from you."])
    }

    /// `/topic text` typed by an admin records the room's `m.room.topic` with the typed text, the change Room Info makes.
    @Test func topicCommandRecordsTheTypedTopic() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.admin]])
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/", status: 200, body: #"{"event_id":"$state:fabric.test"}"#)
        await open.openRoom(open.rooms[0])

        // Act
        await open.sendInComposer("/topic Weekly sync on Fridays")
        let changes = try await open.payloads(of: SetStateKind.self, count: 1, orOnceEnded: { await open.commandWorkEnded() }).map(\.command)
        await open.close()

        // Assert
        #expect(changes.map(\.room) == [open.rooms[0]])
        #expect(changes.map(\.eventType.rawValue) == ["m.room.topic"])
        #expect(changes.map(\.stateKey.rawValue) == [""])
        #expect(changes.map { JSONValue.object($0.content) } == [["topic": "Weekly sync on Fridays"]])
    }

    /// `/myroomnick name` sends the user's own member event of the room again, still joined, with the new display name.
    @Test func roomNickCommandRenamesTheUserInThatRoomOnly() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])

        // Act
        await open.sendInComposer("/myroomnick Captain")
        let changes = try await open.payloads(of: SetStateKind.self, count: 1, orOnceEnded: { await open.commandWorkEnded() }).map(\.command)
        await open.close()

        // Assert
        #expect(changes.map(\.eventType.rawValue) == ["m.room.member"])
        #expect(changes.map(\.stateKey.rawValue) == [AppScene.me.rawValue])
        #expect(changes.map { JSONValue.object($0.content) } == [MemberContent(membership: .join, displayName: "Captain").jsonValue()])
    }

    /// `/myroomnick` in a joined room whose own member event the store holds with invalid content (so it reads as
    /// absent, C47) says the membership details cannot be read, not that the user has not joined, and records nothing:
    /// a guessed member event could drop the avatar or other members.
    @Test func roomNickCommandOverAnUnreadableOwnMemberEventSaysSoAndRecordsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.replaceOwnMember(of: try RoomId("!room0:fabric.test"), content: #"{"membership":7,"displayname":"Old"}"#, in: account.key)
        }
        await open.openRoom(open.rooms[0])

        // Act
        await open.sendInComposer("/myroomnick Captain")
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(told == [AppCopy.roomNickMemberEventUnreadable])
        #expect(kinds.contains(SetStateKind.id.rawValue) == false)
    }

    /// `/ban @user reason` and `/kick @user` typed by an admin queue the moderation of that member on the room, the ban
    /// with the typed reason and the kick without one.
    @Test func banAndKickCommandsQueueTheModerationWithTheTypedReason() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.admin]])
        await open.openRoom(open.rooms[0])
        let carol = try UserId("@carol:fabric.test")

        // Act
        await open.sendInComposer("/ban @carol:fabric.test posting spam")
        await open.sendInComposer("/kick @alice:fabric.test")
        let memberships = try await open.payloads(of: MembershipKind.self, count: 2, orOnceEnded: { await open.commandWorkEnded() })
        await open.close()

        // Assert
        #expect(memberships.map(\.action) == [.ban(carol), .kick(AppScene.alice)])
        #expect(memberships.map(\.reason) == [.stated("posting spam"), StatedReason.none])
        #expect(memberships.map(\.room) == [open.rooms[0], open.rooms[0]])
    }

    /// `/join` with something that is neither a room address nor a room ID stays in the composer with the composer's
    /// notice and records nothing, so the user corrects it in place; `/join !room` queues the join of that room.
    @Test func joinCommandQueuesTheJoinOfTheNamedRoomAndKeepsAnInvalidTargetInTheComposer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])
        let elsewhere = try RoomId("!elsewhere:fabric.test")
        await open.sendInComposer("/join nowhere")
        let textAfterInvalid = open.window.pane.composer?.textView.string
        let noticeAfterInvalid = open.window.pane.composer?.notice
        let informedAfterInvalid = open.scene.prompts.informations
        let kindsAfterInvalid = try await open.scene.intentKinds(of: open.account.key)
        let commandsAfterInvalid = open.window.statistics.slashCommands

        // Act
        await open.sendInComposer("/join !elsewhere:fabric.test")
        let memberships = try await open.payloads(of: MembershipKind.self, count: 1, orOnceEnded: { await open.commandWorkEnded() })
        await open.close()

        // Assert
        #expect(textAfterInvalid == "/join nowhere")
        #expect(noticeAfterInvalid == .invalidCommand("join"))
        #expect(informedAfterInvalid.isEmpty)
        #expect(kindsAfterInvalid.contains("sync.membership") == false)
        #expect(commandsAfterInvalid == 0)
        #expect(memberships.map(\.room) == [elsewhere])
        #expect(memberships.map(\.action) == [.join(via: [])])
    }

    /// `/join` of a room the server refuses because the account reached a limit (`M_USER_LIMIT_EXCEEDED`) says so in its
    /// sheet, naming the account's server (DESIGN 3.21.3; C-303); after the refusal the app reads the membership back (not
    /// a member) before it says so. Fails if the sheet says "your server" or the general refusal.
    @Test func joinCommandRefusedForAnAccountLimitNamesTheServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            scene.transport.answer(
                .post, "/_matrix/client/v3/join/!elsewhere:fabric.test", status: 403,
                body: #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Too many rooms.","can_upgrade":false}"#)
            scene.transport.answer(
                .get, "/_matrix/client/v3/rooms/!elsewhere:fabric.test/state/m.room.member/\(account.userId.rawValue)", status: 404,
                body: #"{"errcode":"M_NOT_FOUND","error":"not a member"}"#)
        }
        await open.openRoom(open.rooms[0])
        let server = open.account.userId.server.rawValue

        // Act
        await open.sendInComposer("/join !elsewhere:fabric.test")
        await open.scene.prompts.informations(atLeast: 1)
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(told == ["You've reached a limit on \(server)."], "\(told)")
    }

    /// `/leave` asks as Room › Leave does: cancelled it records nothing; confirmed it sends the leave of the composer's
    /// room and the window stops showing it once the server took it (the succeeded intent is deleted at once, so the
    /// request the wire saw is what counts).
    @Test func leaveCommandAsksLikeRoomLeaveBeforeQueuingTheLeave() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave", status: 200, body: "{}")
        await open.openRoom(open.rooms[0])
        open.scene.prompts.confirmation = .cancelled
        await open.sendInComposer("/leave")
        let kindsAfterCancel = try await open.scene.intentKinds(of: open.account.key)

        // Act
        open.scene.prompts.confirmation = .confirmed
        await open.sendInComposer("/leave")
        await open.commandsSettled()
        let shown = open.session.shownRoom
        let leaves = open.scene.transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave")
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.leaveConfirm, AppCopy.leaveConfirm])
        #expect(kindsAfterCancel.contains("sync.membership") == false)
        #expect(leaves == 1)
        #expect(shown == nil)
    }
}

extension OpenWindow {
    /// Puts `text` into the shown room's composer and sends it as Return does, then settles the scene until the composer
    /// has the send's outcome (a room command has been handed to the window by then), so a send that never ends fails at
    /// rest. The room must have been opened inside the scene (`openRoom(_:)`), which makes its sends tracked work.
    func sendInComposer(_ text: String) async {
        guard let composer = window.pane.composer else {
            Issue.record("no room is shown, so there is no composer")
            return
        }
        composer.textView.setDocument(RichDocument(blocks: [.paragraph([.text(UserText(text))])]))
        composer.send()
        await scene.settled { await composer.sendsSettled() }
    }

    /// The payloads of the account's intents of `kind`, in creation order, once there are at least `count` of them, read
    /// now, at every commit the window's feed carries and at rest (`AppScene.committed(feed:_:)`). When the scene comes
    /// to rest with fewer, the wait has recorded its issue there, and the store is read once more and returned, so the
    /// test's expectations report what the store holds instead of the test waiting for a row that cannot come.
    func payloads<Kind: IntentKind>(
        of kind: Kind.Type, count: Int, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [Kind.Payload] where Kind.Payload: Sendable {
        let open = self
        let found = await scene.committed(feed: session.surface.feed, sourceLocation: sourceLocation) { () async -> [Kind.Payload]? in
            guard let found = try? await open.payloads(of: kind), found.count >= count else {
                return nil
            }
            return found
        }
        if let found {
            return found
        }
        return try await payloads(of: kind)
    }

    /// The payloads of the account's intents of `kind`, in creation order, once there are at least `count` of them, or
    /// as the store holds them once `ended` returned and every command recorded by then was imported
    /// (`recorded(_:until:orOnceEnded:)`): a command the window refused, or one imported without a row, ends the wait
    /// with fewer for the test's expectations.
    func payloads<Kind: IntentKind>(of kind: Kind.Type, count: Int, orOnceEnded ended: @escaping @MainActor @Sendable () async -> Void) async throws
        -> [Kind.Payload] where Kind.Payload: Sendable
    {
        let open = self
        return try await recorded({ try await open.payloads(of: kind) }, until: { $0.count >= count }, orOnceEnded: ended)
    }

    /// The payloads of the account's intents of `kind`, in creation order.
    private func payloads<Kind: IntentKind>(of kind: Kind.Type) async throws -> [Kind.Payload] where Kind.Payload: Sendable {
        try await scene.read(account.key) { snapshot throws(StoreFailure) -> [Kind.Payload] in
            var payloads: [Kind.Payload] = []
            for bytes in try snapshot.query(IntentIDsOfKind.byKind, Parameters(Kind.id.rawValue)) {
                guard let intent = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: intent, as: kind, in: snapshot) else {
                    continue
                }
                payloads.append(payload)
            }
            return payloads
        }
    }
}

extension AppScene {
    /// Replaces the account user's member event of `room` with one whose content is the JSON text `content`, as an
    /// incremental sync's state delta would, before the app launches.
    func replaceOwnMember(of room: RoomId, content: String, in account: AccountKey) async throws {
        let event = try Self.event(
            #"{"event_id":"$own-member-replaced","type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"\#(Self.me.rawValue)","origin_server_ts":1700000050000,"content":\#(content)}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [event]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}

/// The IDs of the intents of one kind.
enum IntentIDsOfKind: StoreQuery {
    /// By kind, in creation order.
    case byKind

    /// The kind.
    typealias Bindings = Parameters<String>
    /// The intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
