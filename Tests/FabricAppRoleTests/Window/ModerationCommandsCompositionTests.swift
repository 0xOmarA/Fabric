import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// Moderation through the composed window (ES 1.8.6 rule 10, DESIGN 3.11 and 3.18.8; the W2.6 repair R113, R054): the
/// window's moderation reads the room's `RoomCapabilities` from the store before it records anything, the composer keeps
/// a room command the room's rules already refuse with that command's notice, `/unban` and Room Settings' unban queue
/// `sync.membership` unban, and a guest's sends follow ES 1.4.7's v1.2 gate (N03). Each test composes the app from its
/// production composition root over a scratch store (`AppScene`) whose rooms hold complete state; the intents are read
/// back from the account's store.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ModerationCommandsCompositionTests {
    /// Carol, a member of the crowded room.
    static let carol = try! UserId("@carol:fabric.test")

    /// (R113 1) A member at 0 in a room with the default levels typing `/kick @alice` is refused below the kick level, and
    /// no `sync.membership` intent is recorded.
    @Test func aMemberAtZeroKickingIsRefusedAndRecordsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let slash = Self.slash(of: open)

        // Act
        let failure = await Self.failure { () async throws(ModerationFailure) in try await slash.moderate(AppScene.alice, .kick, reason: UserText(""), in: open.rooms[0]) }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(failure == .notPermitted(.kick, .belowLevel(RequiredLevel(source: .kick, level: 50))))
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
    }

    /// (R113 2) A moderator at 50 banning Carol, also at 50, is refused for equal power and records nothing.
    @Test func aModeratorBanningAnEqualMemberIsRefused() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.levels(#"{"@me:fabric.test":50,"@carol:fabric.test":50}"#)]])
        let slash = Self.slash(of: open)

        // Act
        let failure = await Self.failure { () async throws(ModerationFailure) in try await slash.moderate(Self.carol, .ban, reason: UserText("spam"), in: open.rooms[0]) }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(failure == .notPermitted(.ban, .targetNotOutranked(.level(50))))
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
    }

    /// (R113 3) In a version 12 room an admin at 100 kicking its creator, Alice, is refused: a creator outranks every
    /// level.
    @Test func anAdminKickingAVersionTwelveCreatorIsRefused() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, state: [0: [SceneState(type: "m.room.create", content: #"{"room_version":"12"}"#), Self.levels(#"{"@me:fabric.test":100}"#)]])
        let slash = Self.slash(of: open)

        // Act
        let failure = await Self.failure { () async throws(ModerationFailure) in try await slash.moderate(AppScene.alice, .kick, reason: UserText(""), in: open.rooms[0]) }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(failure == .notPermitted(.kick, .targetNotOutranked(.creator)))
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
    }

    /// (R113 4) A moderator at 50 kicking Carol at 0 records exactly one kick of her with the stated reason.
    @Test func aModeratorKickingAMemberAtZeroRecordsOneIntentWithTheReason() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.levels(#"{"@me:fabric.test":50}"#)]])
        let slash = Self.slash(of: open)

        // Act
        let failure = await Self.failure { () async throws(ModerationFailure) in try await slash.moderate(Self.carol, .kick, reason: UserText(" off topic "), in: open.rooms[0]) }
        let memberships = failure == nil ? try await open.payloads(of: MembershipKind.self, count: 1) : []
        await open.close()

        // Assert
        #expect(failure == nil)
        #expect(memberships.map(\.action) == [.kick(Self.carol)])
        #expect(memberships.map(\.reason) == [.stated("off topic")])
        #expect(memberships.map(\.room) == [open.rooms[0]])
    }

    /// (R113 5) In a room whose power levels the store does not hold (one it has never seen), the answer is unknown and
    /// the kick is recorded: the server decides.
    @Test func unknownPowerLevelsRecordTheModeration() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let slash = Self.slash(of: open)
        let unseen = try RoomId("!unseen:fabric.test")

        // Act
        let failure = await Self.failure { () async throws(ModerationFailure) in try await slash.moderate(Self.carol, .kick, reason: UserText(""), in: unseen) }
        let memberships = failure == nil ? try await open.payloads(of: MembershipKind.self, count: 1) : []
        await open.close()

        // Assert
        #expect(failure == nil)
        #expect(memberships.map(\.action) == [.kick(Self.carol)])
        #expect(memberships.map(\.room) == [unseen])
    }

    /// `/unban @carol reason` typed by an admin queues `sync.membership` unban of Carol with the reason and empties the
    /// composer.
    @Test func slashUnbanQueuesSyncMembershipUnban() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]])
        open.session.open(open.rooms[0], origin: .keyboard)

        // Act
        await open.sendInComposer("/unban @carol:fabric.test apologised")
        let memberships = try await open.payloads(of: MembershipKind.self, count: 1)
        let composerText = open.window.pane.composer?.textView.string
        await open.close()

        // Assert
        #expect(memberships.map(\.action) == [.unban(Self.carol)])
        #expect(memberships.map(\.reason) == [.stated("apologised")])
        #expect(memberships.map(\.room) == [open.rooms[0]])
        #expect(composerText == "")
    }

    /// Room Settings' unbanner refuses a member at 0, below the ban level, before it queues anything; an admin's unban of
    /// the same person is queued as `sync.membership` unban.
    @Test func unbanBelowTheBanLevelIsRefusedBeforeQueueing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [Self.levels(#"{"@me:fabric.test":100}"#)]])
        let unbanner = open.session.surface.admin.unbanner

        // Act
        let refused = await unbanner.unban(Self.carol, in: open.rooms[0], reason: .none)
        let kindsAfterRefusal = try await open.scene.intentKinds(of: open.account.key)
        let queued = await unbanner.unban(Self.carol, in: open.rooms[1], reason: .stated("forgiven"))
        let memberships = queued == .queued ? try await open.payloads(of: MembershipKind.self, count: 1) : []
        await open.close()

        // Assert
        #expect(refused == .notPermitted(.belowLevel(RequiredLevel(source: .ban, level: 50))))
        #expect(kindsAfterRefusal.contains(MembershipKind.id.rawValue) == false)
        #expect(queued == .queued)
        #expect(memberships.map(\.action) == [.unban(Self.carol)])
        #expect(memberships.map(\.reason) == [.stated("forgiven")])
        #expect(memberships.map(\.room) == [open.rooms[1]])
    }

    /// Once the room's rules are read, a member at 0 typing `/invite` (invite at 50), `/kick`, `/ban`, `/unban` or
    /// `/topic` keeps the text in the composer with that command's notice, nothing is recorded and the window carries out
    /// no command (ES 1.8.6 rule 10, DESIGN 3.11's notice rows).
    @Test func refusedRoomCommandsStayInTheComposerWithTheirNotice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels("{}", invite: 50)]])
        try await open.showRoomWithRows(open.rooms[0])
        let typed = ["/invite @bob:fabric.test", "/kick @alice:fabric.test", "/ban @alice:fabric.test", "/unban @bob:fabric.test", "/topic Fridays"]
        var kept: [String] = []
        var notices: [String] = []

        // Act
        for text in typed {
            await open.sendInComposer(text)
            kept.append(open.window.pane.composer?.textView.string ?? "")
            notices.append(open.window.pane.composer?.notice?.text ?? "")
        }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        let carriedOut = open.window.statistics.slashCommands
        await open.close()

        // Assert
        #expect(kept == typed)
        #expect(
            notices == [
                "You can't invite people to this conversation.", "You can't remove people from this conversation.",
                "You can't ban people from this conversation.", "You can't unban people in this conversation.",
                "You can't change the topic of this conversation.",
            ])
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
        #expect(kinds.contains(SetStateKind.id.rawValue) == false)
        #expect(carriedOut == 0)
    }

    /// A moderator at 50 typing `/kick`, `/ban` or `/unban` of Carol, also at 50, keeps the text in the composer with
    /// that command's own sentence naming Carol (DESIGN 3.11's role rows, CR-W14-22 (8)); nothing is recorded and the
    /// window carries out no command.
    @Test func aTargetWhoseRoleIsTheSameKeepsTheCommandWithItsRoleNotice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: [0], state: [0: [Self.levels(#"{"@me:fabric.test":50,"@carol:fabric.test":50}"#)]])
        try await open.showRoomWithRows(open.rooms[0])
        let typed = ["/kick @carol:fabric.test", "/ban @carol:fabric.test spam", "/unban @carol:fabric.test"]
        var kept: [String] = []
        var notices: [String] = []

        // Act
        for text in typed {
            await open.sendInComposer(text)
            kept.append(open.window.pane.composer?.textView.string ?? "")
            notices.append(open.window.pane.composer?.notice?.text ?? "")
        }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        let carriedOut = open.window.statistics.slashCommands
        await open.close()

        // Assert
        #expect(kept == typed)
        #expect(
            notices == [
                "\u{2068}@carol:fabric.test\u{2069}'s role is the same as yours or higher, so you can't remove them.",
                "\u{2068}@carol:fabric.test\u{2069}'s role is the same as yours or higher, so you can't ban them.",
                "\u{2068}@carol:fabric.test\u{2069}'s role is the same as yours or higher, so you can't unban them.",
            ])
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
        #expect(carriedOut == 0)
    }

    /// A `/kick` and a `/ban` the composer handed to the window (as it does while the room's rules are unknown) that the
    /// store's rules refuse are said in the window's sheet with the composer's sentences (ES 1.8.6 rule 10): the kick
    /// below the room's kick level of 100, the ban of Carol, whose level is the same as the user's; nothing is recorded.
    @Test func aCommandTheStoresRulesRefuseIsSaidInTheWindowsSheet() async throws {
        // Arrange
        let levels = SceneState(type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":50,"@carol:fabric.test":50},"kick":100}"#)
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [levels]])
        open.session.open(open.rooms[0], origin: .keyboard)
        guard let composer = open.window.pane.composer else {
            Issue.record("no room is shown, so there is no composer")
            await open.close()
            return
        }

        // Act
        open.window.pane.composer(composer, perform: .kick(AppScene.alice, reason: UserText("")))
        open.window.pane.composer(composer, perform: .ban(Self.carol, reason: UserText("spam")))
        await open.scene.settle { open.window.moderations.isIdle }
        let told = open.scene.prompts.informations
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(
            told == [
                "You can't remove people from this conversation.",
                "\u{2068}@carol:fabric.test\u{2069}'s role is the same as yours or higher, so you can't ban them.",
            ])
        #expect(kinds.contains(MembershipKind.id.rawValue) == false)
    }

    /// A guest on a server advertising only v1.1, in an encrypted room: the message menu of Alice's message has no Reply,
    /// Add Reaction or Reply in Thread, and text sent in the composer stays there with the explanation that the
    /// encrypted send needs a newer server; in an unencrypted room the menu keeps Reply and Reply in Thread without
    /// Add Reaction. On v1.2 both rooms offer all three. A member on v1.1 is offered all three too.
    @Test(arguments: [GuestGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func aGuestsSendsFollowTheVersionOnePointTwoGate(_ entry: GuestGateCase) async throws {
        // Arrange
        let facts = ServerFacts(
            versions: .known(SupportedVersions(versions: entry.versions)), capabilities: .unknown(.notYetLoaded), mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, access: entry.access, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        await Self.show(open.rooms[1], encryption: .unencrypted, in: open)
        let unencryptedMenu = Self.menuActions(of: open)
        await Self.show(open.rooms[0], encryption: .encrypted, in: open)
        let encryptedMenu = Self.menuActions(of: open)

        // Act
        await open.sendInComposer("hello")
        let kept = open.window.pane.composer?.textView.string
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        let sendItems = [TimelineRowAction.reply.title, TimelineRowAction.react.title, TimelineRowAction.replyInThread.title]
        #expect(sendItems.map { encryptedMenu.contains($0) } == entry.encryptedMenu)
        #expect(sendItems.map { unencryptedMenu.contains($0) } == entry.unencryptedMenu)
        #expect(kept == entry.keptText)
        #expect(told == entry.told)
    }

    /// The window's room commands of the open window's account.
    static func slash(of open: OpenWindow) -> RoomSlashCommands {
        let surface = open.session.surface
        return RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
    }

    /// The power levels whose `users` are `users` (JSON object text), with `invite` when given.
    static func levels(_ users: String, invite: Int? = nil) -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":\#(users)\#(invite.map { #","invite":\#($0)"# } ?? "")}"#)
    }

    /// The moderation failure `body` throws, nil when it records the command.
    static func failure(_ body: () async throws(ModerationFailure) -> Void) async -> ModerationFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    /// Shows `room` and runs frames until its rows are shown with its rules read, its encryption `encryption` telling it
    /// from the room shown before.
    static func show(_ room: RoomId, encryption: CapabilityEncryption, in open: OpenWindow) async {
        open.session.open(room, origin: .keyboard)
        await open.scene.settle {
            guard open.session.shownRoom == room, !open.window.timeline.displayed.isEmpty,
                case .read(let capabilities) = open.window.timeline.shownRoomCapabilities, case .known = capabilities.powerReading
            else {
                return false
            }
            return capabilities.encryption == encryption
        }
    }

    /// The VoiceOver actions of the first message row Alice sent, which the hover bar and the message menu share.
    static func menuActions(of open: OpenWindow) -> [String] {
        open.window.timeline.view.layoutSubtreeIfNeeded()
        var actions: [String] = []
        open.window.timeline.table.enumerateAvailableRowViews { view, _ in
            guard actions.isEmpty, let row = view as? TimelineRowView, let item = row.item, case .message = item.content else {
                return
            }
            actions = row.accessibilityCustomActions()?.map(\.name) ?? []
        }
        return actions
    }
}

/// One account and server of the guest gate test, with what the window offers it.
struct GuestGateCase: Sendable, CustomTestStringConvertible {
    /// A guest on a server advertising only v1.1.
    static let guestOnOne = GuestGateCase(
        access: .guest, versions: ["v1.1"], encryptedMenu: [false, false, false], unencryptedMenu: [true, false, true], keptText: "hello",
        told: [GuestCopy.needsFullAccount(.sendInEncryptedRoom)])
    /// A guest on a server advertising v1.2.
    static let guestOnTwo = GuestGateCase(
        access: .guest, versions: ["v1.1", "v1.2"], encryptedMenu: [true, true, true], unencryptedMenu: [true, true, true], keptText: "", told: [])
    /// A member on a server advertising only v1.1.
    static let memberOnOne = GuestGateCase(
        access: .member, versions: ["v1.1"], encryptedMenu: [true, true, true], unencryptedMenu: [true, true, true], keptText: "", told: [])

    /// The account's access.
    let access: TokenAccess
    /// The versions the server advertises.
    let versions: [String]
    /// Whether the encrypted room's menu offers Reply, Add Reaction and Reply in Thread.
    let encryptedMenu: [Bool]
    /// Whether the unencrypted room's menu offers them.
    let unencryptedMenu: [Bool]
    /// The composer's text after sending "hello" in the encrypted room.
    let keptText: String
    /// What the window said.
    let told: [String]

    /// The case, for the test's name.
    var testDescription: String {
        "\(access == .guest ? "guest" : "member") on \(versions.last ?? "")"
    }
}
