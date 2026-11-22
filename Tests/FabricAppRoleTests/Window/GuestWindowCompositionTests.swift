import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// A guest account in the production window (ES 1.4.7, owner decision 13): every model that offers an action reads the
/// account's capabilities, so the window leaves out or explains what a guest is not offered, words the reasons a guest
/// meets (a refused Accept, a room that stopped allowing guests), and follows the registry when the guest upgrades.
/// Each test composes the app from its production composition root over a scratch store (`AppScene`); the account is
/// a guest exactly as `AccountCreation` stores one (a registry row and credentials of access `guest`), and a member
/// account through the same steps is the control.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestWindowCompositionTests {
    /// A guest's message menu has no Delete on a server whose versions are not known to reach v1.18; File › New Message
    /// and New Room explain that they need a full account instead of asking for a person or opening the form; Room Info
    /// has no Report Room, nor Invite on a server not known to reach v1.2 (N03), and a user link's person page no
    /// Message. A member gets all of them (a person's Report… waits for a server known to reach v1.14, which
    /// `reportUserSendsTheReportRequest` gives).
    @Test(arguments: [WindowAccess.member, .guest])
    func theWindowOffersAnAccountOnlyWhatItsAccessAllows(_ access: WindowAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "mine")], access: access.token)
        try await open.showRoomWithRows(open.rooms[0])

        // Act
        let ownActions = open.rowActions { Self.isOwnMessage($0) }
        open.window.perform(.newMessage)
        let newMessagePanes = open.window.newMessage == nil ? 0 : 1
        open.window.newMessage?.pane.onRequest?(.cancel)
        open.window.perform(.newRoom)
        let forms = open.window.statistics.formsPresented
        open.window.showRoomInfo()
        await open.commandsSettled()
        let roomInfo = (open.window.inspector.shown as? RoomInfoController)?.buttons
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/\(AppScene.alice.rawValue)", status: 200, body: #"{"displayname":"Example person"}"#)
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.commandsSettled()
        let profile = PersonPanelProbe.offers(in: open.window)
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(ownActions.contains(TimelineRowAction.delete.title) == access.expectations.deletes)
        #expect(ownActions.contains(TimelineRowAction.edit.title))
        #expect(newMessagePanes == access.expectations.newMessagePanes)
        #expect(forms == access.expectations.forms)
        #expect(told == access.expectations.told)
        #expect(roomInfo == access.expectations.roomInfo)
        #expect(profile == access.expectations.profile)
    }

    /// The versions the store's server facts advertise decide a guest's Delete (redaction through `PUT /send` from
    /// v1.18, EI S13): an own message offers it on v1.18 and leaves it out on v1.17, while Reply, React and Edit stay.
    @Test(arguments: [(["v1.17"], false), (["v1.18"], true)])
    func aGuestsOwnMessageOffersDeleteFromVersionOnePointEighteen(_ versions: [String], deletes: Bool) async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: versions)
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "mine")], access: .guest) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        try await open.showRoomWithRows(open.rooms[0])

        // Act
        let actions = open.rowActions { Self.isOwnMessage($0) }
        await open.close()

        // Assert
        #expect(actions.contains(TimelineRowAction.delete.title) == deletes)
        #expect(actions.contains(TimelineRowAction.reply.title))
        #expect(actions.contains(TimelineRowAction.edit.title))
    }

    /// A file pasted or dropped into a guest's composer becomes no attachment: the window explains that guest accounts
    /// can't send photos or files. A member's composer takes it as an attachment chip.
    @Test(arguments: [WindowAccess.member, .guest])
    func aPastedFileIsAttachedOnlyForAnAccountThatMayUpload(_ access: WindowAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access.token)
        open.session.open(open.rooms[0], origin: .keyboard)
        let composer = try #require(open.window.pane.composer)

        // Act
        composer.composer(composer.textView, didPasteAttachments: [.image(Data([1, 2, 3]), typeIdentifier: "public.png")], changeCount: 41)
        let attachments = composer.attachments.count
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(attachments == access.expectations.attachments)
        #expect(told == access.expectations.toldForPaste)
    }

    /// In a room whose guest access is no longer `can_join`, a leave in the guest's own name that this device did not
    /// request shows "This room no longer allows guests." in the composer's place; a leave another user sent there is a
    /// removal with its reason, even for a guest. A member's own leave in the same room is the member's line.
    @Test(arguments: [WindowAccess.member, .guest])
    func aLeftRoomShowsWhyTheAccountLeftInPlaceOfTheComposer(_ access: WindowAccess) async throws {
        // Arrange
        let forbidden = SceneState(type: "m.room.guest_access", content: #"{"guest_access":"forbidden"}"#)
        let open = try await OpenWindow.launch(rooms: 2, access: access.token) { scene, account in
            try await scene.leave(try RoomId("!room0:fabric.test"), sender: AppScene.me, reason: nil, state: [forbidden], in: account.key)
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: "spam", state: [forbidden], in: account.key)
        }

        // Act
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.window.pane.standingBar?.shown.line.isEmpty == false }
        let ownLeave = open.window.pane.standingBar?.shown
        let ownComposerHidden = open.window.pane.standing != .composer
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { open.window.pane.standingBar?.shown.line.isEmpty == false }
        let removal = open.window.pane.standingBar?.shown
        await open.close()

        // Assert
        let ownActions: Set<StandingBarButton> = access.token == .member ? [.forget] : []
        let removalActions: Set<StandingBarButton> = access.token == .member ? [.forget] : [.removeFromList]
        #expect(ownLeave == StandingBarContent(line: access.expectations.ownLeaveLine, buttons: ownActions))
        #expect(ownComposerHidden)
        #expect(removal == StandingBarContent(line: "@alice:fabric.test removed you: spam", buttons: removalActions))
    }

    /// A guest accepts an invite to a room whose stripped state says nothing of guests; the server refuses the join with
    /// 403 `M_FORBIDDEN` (the member event read back is absent), and the bar shows "This room doesn't allow guests." with
    /// the invite still there and Decline only. Decline then leaves: its request reaches the server although the refused
    /// join stood first in the room's lane, and the refused join is gone from the store. The test waits for each of the
    /// bar's answers to end (`standingActionsSettled()`), however it ends, and reads the bar and the requests once the
    /// scene rests, so an Accept that records no join, a refusal the bar never shows or a Decline that stops before its
    /// request fails the test at once.
    @Test func aGuestsRefusedAcceptIsWordedAndDeclineStillWorks() async throws {
        // Arrange
        let invited = try RoomId("!inv:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            try await scene.invite(to: invited, name: "Members only", in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/rooms/!inv:fabric.test/join", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Guests are not allowed"}"#)
        transport.answer(.get, "/_matrix/client/v3/rooms/!inv:fabric.test/state/m.room.member/@me:fabric.test", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
        transport.answer(.post, "/_matrix/client/v3/rooms/!inv:fabric.test/leave", status: 200, body: "{}")
        await open.waitUntilOwned()
        open.session.show(invited, anchor: .liveEnd, thread: .main)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons == [.accept, .decline] }
        let offered = open.window.pane.standingBar?.shown

        // Act
        open.window.pane.standingBar?.accept(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let restAfterAccept = await open.scene.rest()
        let refused = open.window.pane.standingBar?.shown
        open.window.pane.standingBar?.decline(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let restAfterDecline = await open.scene.rest()
        let failedJoin = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in try FailedJoins.newest(in: invited, in: snapshot) }
        await open.close()

        // Assert
        let alice = InvitationCaption(inviter: InviterName(user: AppScene.alice, name: nil), resembles: nil, firstContact: false)
        #expect(offered == StandingBarContent(invitation: alice, buttons: [.accept, .decline]))
        #expect(restAfterAccept == .resting)
        #expect(refused == StandingBarContent(line: "This room doesn't allow guests.", buttons: [.decline]))
        #expect(restAfterDecline == .resting)
        #expect(transport.count(.post, "/_matrix/client/v3/rooms/!inv:fabric.test/leave") == 1)
        #expect(failedJoin == .none)
    }

    /// A guest's Settings refuse what needs a full account before anything is asked: a push-rule choice and turning key
    /// backup on each end with their explanation, and with the composition at rest afterwards nothing reached the server
    /// or the account's inbox; this Mac's own preferences and the key export still apply. Another process keeps the
    /// account, so no owner of this process sends anything in the background and the counts are exact; the guest's own
    /// profile is answered, so its read loads and no retry of a failed read (the scene answers profiles 503) goes out in
    /// the background while the requests are counted.
    @Test func aGuestsSettingsRefuseWhatNeedsAFullAccountBeforeAnyRequestOrCommand() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, access: .guest) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v3/profile/", status: 200, body: #"{"displayname":"Guest"}"#)
        }
        let settings = bench.session.settings
        await bench.scene.settled { settings.startNotifications() }
        await bench.scene.settle { if case .ready = settings.notifications { true } else { false } }
        guard case .ready(let notifications) = settings.notifications else {
            Issue.record("the notification pane did not load: \(settings.notifications)")
            await bench.close()
            return
        }
        let security = settings.securityActions
        let restBefore = await bench.scene.rest()
        let requestsBefore = bench.scene.transport.count
        let commandsBefore = try await bench.commandKinds()

        // Act
        notifications.apply(.rule(.directChats(.off)))
        let rule = notifications.state.notice
        security.begin(.enableBackup)
        let backup = security.state
        let exportAvailability = security.availability(of: .exportKeys(destination: URL(filePath: "/dev/null"), passphrase: Passphrase("p")))
        let localAvailability = notifications.availability(of: .deviceDelivery(.off))
        let restAfter = await bench.scene.rest()
        let requestsAfter = bench.scene.transport.count
        let commandsAfter = try await bench.commandKinds()
        await bench.close()

        // Assert
        #expect(rule == .needsFullAccount(.pushRules))
        #expect(backup == .finished(.enableBackup, .refused(.needsFullAccount(.recoveryAndBackup))))
        #expect(exportAvailability == .offered)
        #expect(localAvailability == .offered)
        #expect(restBefore == .resting)
        #expect(restAfter == .resting)
        #expect(requestsAfter == requestsBefore)
        #expect(commandsAfter == commandsBefore)
    }

    /// A guest's directory: search terms ask nothing and say they need a full account; the list itself goes without a
    /// token, and the server's 401 `M_MISSING_TOKEN` shows "fabric.test doesn't show its room directory to guests." while
    /// the account stays active. A member's search terms reach the server. File › Join Room runs inside the scene, so
    /// the form's searches count in the scene's activity and the wait for the list's end rests only once it was applied.
    @Test func aGuestsDirectoryListsWithoutTermsAndWordsARefusedList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/publicRooms", status: 401, body: #"{"errcode":"M_MISSING_TOKEN","error":"Missing access token"}"#)
        await open.waitUntilOwned()
        await open.scene.settled { open.window.perform(.joinRoom) }
        guard case .directory(let model) = open.window.form?.kind else {
            Issue.record("the directory is not shown")
            return
        }

        await open.scene.settle { model.state.query != nil && model.state.activity == .idle }

        // Act
        let opened = model.state.notice
        let listedAtOpen = open.scene.transport.count(.get, "/_matrix/client/v3/publicRooms")
        model.search(text: "swift", server: nil)
        let terms = model.state.notice
        let asked =
            open.scene.transport.count(.post, "/_matrix/client/v3/publicRooms") + open.scene.transport.count(.get, "/_matrix/client/v3/publicRooms") - listedAtOpen
        model.search(text: "", server: nil)
        await open.scene.settle { model.state.activity == .idle }
        let listed = model.state.notice
        let credentials = open.scene.transport.requests(.get, "/_matrix/client/v3/publicRooms").map(\.authorization)
        let stage = try await open.composition.process?.registry.account(open.account.key)
        await open.close()

        // Assert
        #expect(opened == .hiddenFromGuests(try ServerName("fabric.test")))
        #expect(listedAtOpen == 1)
        #expect(terms == .needsFullAccount(.searchDirectory))
        #expect(asked == 0)
        #expect(listed == .hiddenFromGuests(try ServerName("fabric.test")))
        #expect(RoomCopy.notice(try #require(listed)) == "fabric.test doesn't show its room directory to guests.")
        #expect(credentials.allSatisfy { $0 == .none })
        #expect(credentials.count >= 1)
        if case .found(let row)? = stage {
            #expect(row.stage == .active)
        } else {
            Issue.record("the guest's row is gone")
        }
    }

    /// Room Info's Invite People for a guest hints, under a person of another server, that a guest's invitation may not
    /// reach them, and nothing under a person of its own server; the guest's people suggestions for a typed name never
    /// ask the server's user directory, which a guest may not use: no request leaves, and the search meets no refusal of
    /// the coordinator's guest rule (which would show as the server part's failure).
    @Test func aGuestsInviteFormHintsAcrossServersAndAsksNoUserDirectory() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        (open.window.inspector.shown as? RoomInfoController)?.invite(nil)
        guard case .invite(let model) = open.window.form?.kind else {
            Issue.record("the invite form is not shown")
            return
        }

        // Act
        model.suggestions.search("someone")
        await open.scene.settle { model.suggestions.state != .searching && model.suggestions.state != .none }
        let suggestions = model.suggestions.state
        let remote = model.hints.hint(for: try UserId("@someone:remote.test"))
        let local = model.hints.hint(for: try UserId("@neighbour:fabric.test"))
        let directory = open.scene.transport.count(.post, "/_matrix/client/v3/user_directory/search")
        await open.close()

        // Assert
        #expect(remote == .mayNotReach)
        #expect(local == .none)
        #expect(directory == 0)
        #expect(suggestions == .found(people: [], serverFailure: nil))
    }

    /// The search field's people for a typed name (the owner's report of 2026-11-18): a member's window asks its
    /// homeserver's user directory once typing rests and lists the person it answers, whom this Mac does not know; a
    /// guest's window never asks (`/user_directory/search` is not on the guest list) and lists no one, though its lookup
    /// asked its source for the same text after the same rest. Fails if a guest's window gives the people lookup the
    /// server, or if the member's never asks or does not list the answer (the test would then prove nothing).
    @Test(arguments: [WindowAccess.member, .guest])
    func theSearchFieldAsksTheUserDirectoryOnlyForAMember(_ access: WindowAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access.token)
        let field = open.window.searchField
        let people = try #require(field.people)
        let stranger = try UserId("@someone:fabric.test")
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/user_directory/search", status: 200,
            body: #"{"limited":false,"results":[{"user_id":"@someone:fabric.test","display_name":"Someone Else"}]}"#)

        // Act
        field.field.stringValue = "someone"
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        await open.scene.time.advance(by: .seconds(1))
        await people.settled()
        let asked = people.directoryAsks
        let listed = people.people.map(\.user)
        let directory = open.scene.transport.count(.post, "/_matrix/client/v3/user_directory/search")
        await open.close()

        // Assert
        #expect(asked == ["someone"])
        #expect(directory == (access.token == .guest ? 0 : 1))
        #expect(listed == (access.token == .guest ? [] : [stranger]))
    }

    /// The server refuses a guest's token-less profile read (401 `M_MISSING_TOKEN`, a server that needs a token for
    /// profiles): the guest's profile card names the user by the display name their member event holds, without an
    /// error. A member whose lookup fails the same way sees the user's ID, as before.
    @Test(arguments: [WindowAccess.member, .guest])
    func aProfileTheServerWillNotReadWithoutATokenShowsTheMemberEventsName(_ access: WindowAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access.token) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 401, body: #"{"errcode":"M_MISSING_TOKEN","error":"Missing access token"}"#)
        await open.waitUntilOwned()

        // Act
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/\(AppScene.alice.rawValue)", status: 200, body: #"{"displayname":"Example person"}"#)
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.commandsSettled()
        let lookups = open.scene.transport.count(.get, "/_matrix/client/v3/profile/@alice:fabric.test")
        let name = PersonPanelProbe.content(in: open.window)?.name
        await open.close()

        // Assert
        #expect(lookups > 0)
        #expect(name == access.expectations.profileName)
    }

    /// When the guest's registry row becomes a member's (the upgrade's access transition, EI 1.36 step 5), the open
    /// window offers a member's actions without being rebuilt: New Message shows its To pane instead of explaining.
    @Test func anUpgradeMakesTheOpenWindowOfferAMembersActions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(open.account.key) else {
            Issue.record("the guest has no row")
            return
        }
        let before = open.session.capabilities.current.tokenAccess

        // Act
        _ = try await registry.transitionAccess(open.account.key, from: row.sequence, to: .member)
        await open.scene.settle { open.session.capabilities.current.tokenAccess == .member }
        open.window.perform(.newMessage)
        let newMessagePanes = open.window.newMessage == nil ? 0 : 1
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(before == .guest)
        #expect(newMessagePanes == 1)
        #expect(told.isEmpty)
    }

    /// Room › Start Voice Call in a room of the account's user and Alice, on a server advertising v1.2 (from which a
    /// guest may send the `m.call.*` events, N03), places a call from the production window, its
    /// invite going out as `sync.sendRoomEvent` (`PUT /send`, on `guest_access.md`'s list). A guest's call uses direct
    /// paths only and asks no TURN credentials (`GET /voip/turnServer` is not on the list, ES 1.4.7); a member's call asks
    /// for them before its invite. The calls' policy says so too, since the coordinator's guest refusal would keep a
    /// guest's request off the wire even if the calls asked. This is the guest's one offered action the system host cannot
    /// reach (`everyActionAGuestIsOfferedWorksBehindGuestStrict`). The start returns once the call's media is prepared,
    /// and the call sends its invite after that, so the wait for the invite also ends once the start returned with no
    /// call in the registry, or the call it placed ended (`intentKinds(holding:orOnceEnded:)`); the wait for the call's
    /// session ends once the window took any phase of it. A start that sends nothing, or a call that ends at once, fails
    /// the test instead of hanging it.
    @Test(arguments: [WindowAccess.member, .guest])
    func aCallPlacedFromTheWindowAsksForTURNOnlyForAMember(_ access: WindowAccess) async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: ["v1.1", "v1.2"])
        let open = try await OpenWindow.launch(rooms: 1, access: access.token) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.session.callPeer != .unknown && open.window.conversation != .none }
        guard open.session.callPeer == .known(open.rooms[0], .user(AppScene.alice)) else {
            Issue.record("the room's call would go to \(open.session.callPeer)")
            await open.close()
            return
        }
        let offered = open.window.canPerform(.startVoiceCall)

        // Act
        let room = open.rooms[0]
        let registry = open.session.calls.registry
        open.window.perform(.startVoiceCall)
        let kinds = try await open.intentKinds(holding: "sync.sendRoomEvent") {
            await open.commandsSettled()
            guard await registry.sessions().contains(where: { $0.call.room == room }) else {
                return
            }
            await open.scene.settle { Self.callPhases(of: room, in: open).contains(.ended) }
        }
        guard kinds.contains("sync.sendRoomEvent") else {
            Issue.record("the call sent no invite: \(kinds)")
            await open.close()
            return
        }
        await open.scene.settle { !Self.callPhases(of: room, in: open).isEmpty }
        let phases = Self.callPhases(of: room, in: open)
        let turnAsks = open.scene.transport.count(.get, "/_matrix/client/v3/voip/turnServer")
        let policy = open.session.calls.turnRequests
        await open.close()

        // Assert
        #expect(phases.contains { $0 != .ended }, "the call's phases: \(phases)")
        #expect(offered)
        #expect(policy == (access.expectations.asksTurn ? TurnRequests.asked : .never))
        #expect((turnAsks > 0) == access.expectations.asksTurn, "\(turnAsks) TURN requests")
    }

    /// The phases the window took of `room`'s call so far, in order: `AccountCalls` records each as it applies the
    /// registry's sessions, and holds the call in `live` while its phase is not `ended`.
    static func callPhases(of room: RoomId, in open: OpenWindow) -> [CallPhaseName] {
        open.scene.milestones.milestones.compactMap { milestone in
            guard case .callPhase(room: room, phase: let phase) = milestone else {
                return nil
            }
            return phase
        }
    }

    /// An own text message of the scene's first room.
    static func own(_ id: String, body: String) -> SceneMessage {
        SceneMessage.ownText(id, in: try! RoomId("!room0:fabric.test"), body: body, at: 1_700_000_100_000)
    }

    /// Whether `item` is an own message.
    static func isOwnMessage(_ item: TimelineItem) -> Bool {
        guard case .message(let message) = item.content else {
            return false
        }
        return message.header.authorship == .own
    }
}

/// The account a window test signs in, with what the window offers it.
struct WindowAccess: Sendable, CustomTestStringConvertible {
    /// A full account.
    static let member = WindowAccess(token: .member)
    /// A guest.
    static let guest = WindowAccess(token: .guest)

    /// The token's access.
    let token: TokenAccess

    /// The access, for the test's name.
    var testDescription: String {
        switch token {
        case .member: "member"
        case .guest: "guest"
        }
    }

    /// What the window offers the account (ES 1.4.7's table, copied here as the oracle).
    @MainActor
    var expectations: WindowExpectations {
        switch token {
        case .member:
            WindowExpectations(
                deletes: true, newMessagePanes: 1, forms: 1, told: [], roomInfo: [.invite, .report], profile: [.message, .verify],
                attachments: 1, toldForPaste: [], ownLeaveLine: "You left this conversation.", profileName: "@alice:fabric.test", asksTurn: true)
        case .guest:
            WindowExpectations(
                deletes: false, newMessagePanes: 0, forms: 0,
                told: ["Guest accounts can't start new conversations.", "Guest accounts can't create rooms."], roomInfo: [],
                profile: [.verify], attachments: 0, toldForPaste: ["Guest accounts can't send photos or files."],
                ownLeaveLine: "This room no longer allows guests.", profileName: "Alice Liddell", asksTurn: false)
        }
    }
}

/// What a window test expects of one access.
struct WindowExpectations {
    /// Whether an own message offers Delete.
    let deletes: Bool
    /// How often New Message asks for a person.
    let newMessagePanes: Int
    /// How many forms New Room presents.
    let forms: Int
    /// What the window told the user, in order.
    let told: [String]
    /// Room Info's buttons.
    let roomInfo: Set<RoomInfoButton>
    /// A profile's buttons.
    let profile: Set<UserProfileButton>
    /// The attachment chips a pasted file makes.
    let attachments: Int
    /// What the window told the user about the pasted file.
    let toldForPaste: [String]
    /// The line of the account's own leave in a room that stopped allowing guests.
    let ownLeaveLine: String
    /// What a profile card names a user whose profile the server will not read without a token.
    let profileName: String
    /// Whether placing a call asks the server for TURN credentials.
    let asksTurn: Bool
}

extension OpenWindow {
    /// The accessibility actions of the first loaded timeline row whose item `matches`, as VoiceOver and the context
    /// menu offer them.
    func rowActions(where matches: (TimelineItem) -> Bool) -> [String] {
        window.timeline.view.layoutSubtreeIfNeeded()
        var actions: [String] = []
        window.timeline.table.enumerateAvailableRowViews { view, _ in
            guard actions.isEmpty, let row = view as? TimelineRowView, let item = row.item, matches(item) else {
                return
            }
            actions = row.accessibilityCustomActions()?.map(\.name) ?? []
        }
        return actions
    }
}
