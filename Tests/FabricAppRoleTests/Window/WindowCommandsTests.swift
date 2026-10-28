import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The main window's menu commands composed over the production composition (ES 1.8.8): each command is enabled when it
/// can act on what the window shows and carries out its effect through the shown account, whose commands reach the store
/// as intents the owner imported (read back from the store, never from a mock).
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct WindowCommandsTests {
    /// Go › Back and Forward retrace the rooms the window showed, in order, and are disabled at the ends of the history.
    @Test func backAndForwardRetraceTheRoomsTheWindowShowed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.session.open(open.rooms[1], origin: .keyboard)
        open.session.open(open.rooms[2], origin: .keyboard)
        let forwardAtEnd = open.window.canPerform(.forward)

        // Act
        open.window.perform(.back)
        let afterOneBack = open.session.shownRoom
        open.window.perform(.back)
        let afterTwoBacks = open.session.shownRoom
        let backAtStart = open.window.canPerform(.back)
        open.window.perform(.forward)
        let afterForward = open.session.shownRoom
        await open.close()

        // Assert
        #expect(forwardAtEnd == false)
        #expect(afterOneBack == open.rooms[1])
        #expect(afterTwoBacks == open.rooms[0])
        #expect(backAtStart == false)
        #expect(afterForward == open.rooms[1])
    }

    /// Go › Next Room and Previous Room move through the list as drawn, from no room starting at the top, and stop at the
    /// last room instead of wrapping.
    @Test func nextAndPreviousRoomFollowTheListWithoutWrapping() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3)
        let listed = open.session.list.displayed.map(\.id)

        // Act
        open.window.perform(.nextRoom)
        let first = open.session.shownRoom
        open.window.perform(.nextRoom)
        open.window.perform(.nextRoom)
        let last = open.session.shownRoom
        let nextAtEnd = open.window.canPerform(.nextRoom)
        open.window.perform(.previousRoom)
        let previous = open.session.shownRoom
        await open.close()

        // Assert
        #expect(first == listed.first)
        #expect(last == listed.last)
        #expect(nextAtEnd == false)
        #expect(previous == listed[1])
    }

    /// Go › Next Unread skips the rooms with nothing unread and lands on the one whose badge claims unread messages;
    /// from there no unread room lies further down.
    @Test func nextUnreadSkipsRoomsWithNothingUnread() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, unreadIn: [1])
        let unread = open.session.list.displayed.filter { $0.id == open.rooms[1] }.map(\.badge)

        // Act
        open.window.perform(.nextUnread)
        let landed = open.session.shownRoom
        let furtherDown = open.window.canPerform(.nextUnread)
        await open.close()

        // Assert
        #expect(unread.count == 1)
        #expect(landed == open.rooms[1])
        #expect(furtherDown == false)
    }

    /// Go › Next Unread stops at a room the user marked unread (`m.marked_unread` synced true) though it holds no
    /// message, whose row reads the marked badge, and from there no unread room lies further down.
    @Test func nextUnreadStopsAtAMarkedUnreadRoom() async throws {
        // Arrange
        let open = try await Self.launchMarkingSecondRoomUnread()
        let badge = { open.session.list.displayed.first { $0.id == open.rooms[1] }?.badge }
        await open.scene.settle { badge() == .markedUnread }
        let marked = badge()

        // Act
        open.window.perform(.nextUnread)
        let landed = open.session.shownRoom
        let furtherDown = open.window.canPerform(.nextUnread)
        await open.close()

        // Assert
        #expect(marked == .markedUnread)
        #expect(landed == open.rooms[1])
        #expect(furtherDown == false)
    }

    /// Opening a room the user marked unread resets the flag (`read_markers.md`, DC 11.3; InboxReceipts queues the
    /// reset), so its badge then reads nothing. The scene's window stays off screen, so the test reports it key and
    /// visible as AppKit would for the window in front of the user (the receipt gate resets the flag only for a room
    /// opened in front of the user, PN 1.11.3).
    @Test func openingAMarkedUnreadRoomResetsItsBadge() async throws {
        // Arrange
        let open = try await Self.launchMarkingSecondRoomUnread()
        let badge = { open.session.list.displayed.first { $0.id == open.rooms[1] }?.badge }
        await open.scene.settle { badge() == .markedUnread }
        open.window.publisher.windowChanged(.keyAndVisible)

        // Act
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { badge() == RoomBadge.none }
        let afterOpening = badge()
        let markers = try await RoomActionsCompositionTests.markerTargets(open)
        await open.close()

        // Assert
        #expect(afterOpening == RoomBadge.none)
        #expect(markers == ["\(open.rooms[1].rawValue)|markedUnread"])
    }

    /// Launches over three rooms with no message, the second one's `m.marked_unread` synced true.
    static func launchMarkingSecondRoomUnread() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 3, messages: 0) { scene, account in
            try await scene.syncRoomAccountData(try RoomId("!room1:fabric.test"), type: "m.marked_unread", content: #"{"unread":true}"#, in: account.key)
        }
    }

    /// Go › Space 1 filters the list to the rooms of the rail's first space; Space 2 is disabled while the rail has one.
    @Test func spaceOneFiltersTheListToTheFirstSpace() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0])
        await open.scene.settle { open.session.rail.displayed.count == 1 }
        let secondSlot = open.window.canPerform(.space(.two))

        // Act
        open.window.perform(.space(.one))
        await open.scene.settle { open.session.list.displayed.map(\.id) == [open.rooms[0]] }
        let filter = open.session.listModel.filter
        await open.close()

        // Assert
        #expect(secondSlot == false)
        #expect(filter == .space(try RoomId("!space:fabric.test")))
        #expect(open.session.list.displayed.map(\.id) == [open.rooms[0]])
    }

    /// Room › Mark as Read records the receipt of the shown room, which the owner imports as a marker to publish.
    @Test func markAsReadQueuesTheReceiptOfTheShownRoom() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let enabled = open.window.canPerform(.markAsRead)

        // Act
        open.window.perform(.markAsRead)
        try await open.scene.waitForIntent("sync.publishMarker", of: open.account.key, feed: open.session.surface.feed)
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(enabled)
        #expect(kinds.contains("sync.publishMarker"))
    }

    /// Room › Leave asks first: a cancelled question records nothing, a confirmed one sends exactly one leave and the
    /// window stops showing the room once the server took it (the succeeded intent is deleted at once, so the request the
    /// wire saw is what counts).
    @Test func leaveAsksFirstAndQueuesTheLeaveOnlyWhenConfirmed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        open.scene.transport.answer(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave", status: 200, body: "{}")
        open.session.open(open.rooms[0], origin: .keyboard)
        open.scene.prompts.confirmation = .cancelled
        open.window.perform(.leaveRoom)
        let shownAfterCancel = open.session.shownRoom
        let kindsAfterCancel = try await open.scene.intentKinds(of: open.account.key)

        // Act
        open.scene.prompts.confirmation = .confirmed
        open.window.perform(.leaveRoom)
        await open.scene.settle { open.session.shownRoom == nil }
        let leaves = open.scene.transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave")
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.count == 2)
        #expect(open.scene.prompts.confirmations.first?.confirmTitle == AppCopy.leaveConfirm)
        #expect(shownAfterCancel == open.rooms[0])
        #expect(kindsAfterCancel.contains("sync.membership") == false)
        #expect(leaves == 1)
    }

    /// A leave the server refuses (`server_notices.md`: 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`, the member event read
    /// back still `join`) keeps the account joined, the room listed and shown, and a sheet says why; the refused leave no
    /// longer holds the room's lane.
    @Test func refusedLeaveKeepsTheConversationAndExplains() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave", status: 403,
            body: #"{"errcode":"M_CANNOT_LEAVE_SERVER_NOTICE_ROOM","error":"You cannot leave this room"}"#)
        transport.answer(.get, "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.member/@me:fabric.test", status: 200, body: #"{"membership":"join"}"#)
        open.session.open(open.rooms[0], origin: .keyboard)
        let room = open.rooms[0]

        // Act
        open.window.perform(.leaveRoom)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let told = open.scene.prompts.informations
        let shown = open.session.shownRoom
        let listed = open.session.list.displayed.map(\.id)
        let membership = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try RoomFacts(account: AppScene.me).ownMembership(of: room, in: snapshot)
        }
        let leaves = transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave")
        let memberships = try await open.scene.intentStates("sync.membership", of: open.account.key)
        await open.close()

        // Assert
        #expect(told == [AppCopy.departureRefused(.serverNoticeRoom, of: .leave)])
        #expect(told == ["You can't leave this room. Your server uses this conversation for notices about your account."])
        #expect(shown == room)
        #expect(listed.contains(room))
        #expect(membership == .known(.joined))
        #expect(leaves == 1)
        #expect(memberships == [])
    }

    /// Declining an invite the server refuses (the server notices room: 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`, the
    /// member event read back still `invite`) keeps the invite and its bar, and a sheet says why; the refused decline no
    /// longer holds the room's lane.
    @Test func refusedDeclineKeepsTheInviteAndExplains() async throws {
        // Arrange
        let invited = try RoomId("!notices:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Server Notices", in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!notices:fabric.test/leave", status: 403,
            body: #"{"errcode":"M_CANNOT_LEAVE_SERVER_NOTICE_ROOM","error":"You cannot reject this invite"}"#)
        transport.answer(
            .get, "/_matrix/client/v3/rooms/!notices:fabric.test/state/m.room.member/@me:fabric.test", status: 200, body: #"{"membership":"invite"}"#)
        open.session.show(invited, anchor: .liveEnd, thread: .main)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons == [.accept, .decline] }

        // Act
        open.window.pane.standingBar?.decline(nil)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let told = open.scene.prompts.informations
        let bar = open.window.pane.standingBar?.shown
        let membership = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try RoomFacts(account: AppScene.me).ownMembership(of: invited, in: snapshot)
        }
        let memberships = try await open.scene.intentStates("sync.membership", of: open.account.key)
        await open.close()

        // Assert
        #expect(told == ["You can't decline this invitation. Your server uses this conversation for notices about your account."])
        #expect(bar?.buttons == [.accept, .decline])
        #expect(memberships == [])
        guard case .known(.invited) = membership else {
            Issue.record("the account is no longer invited: \(membership)")
            return
        }
    }

    /// Room › React is enabled only with a message selected in the timeline; the reaction chosen is sent as a room event.
    @Test func reactSendsTheChosenReactionToTheSelectedMessage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let enabledWithoutSelection = open.window.canPerform(.react)
        open.selectFirstMessage()
        open.scene.prompts.reaction = .chosen("🎉")

        // Act
        let enabledWithSelection = open.window.canPerform(.react)
        open.window.perform(.react)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(enabledWithoutSelection == false)
        #expect(enabledWithSelection)
        #expect(open.scene.prompts.reactionChoices == [MainWindowController.quickReactions])
    }

    /// Room › Reply starts the composer's reply to the selected message.
    @Test func replyStartsTheComposerReplyToTheSelectedMessage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.selectFirstMessage()

        // Act
        open.window.perform(.reply)
        let reply = open.window.pane.composer?.replyState
        await open.close()

        // Assert
        #expect(reply == .replyingOrEditing)
    }

    /// File › New Message asks for the person and queues a direct chat with them.
    @Test func newMessageQueuesADirectChatWithThePersonNamed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.person = .person(AppScene.alice)

        // Act
        open.window.perform(.newMessage)
        try await open.scene.waitForIntent("sync.openDM", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(open.scene.prompts.personPrompts == 1)
    }

    /// File › New Room shows the create-room form; submitting it queues the creation.
    @Test func newRoomFormQueuesTheCreation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.perform(.newRoom)
        guard case .createRoom(let model) = open.window.form?.kind else {
            Issue.record("the create-room form is not shown")
            return
        }

        // Act
        model.create(name: "Plans", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false)
        try await open.scene.waitForIntent("sync.createRoom", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(open.window.statistics.formsPresented == 1)
        #expect(model.state == .creating)
    }

    /// File › Join Room shows the directory; joining a room from it queues the join on the room's lane.
    @Test func joinRoomFormQueuesTheJoin() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.perform(.joinRoom)
        guard case .directory(let model) = open.window.form?.kind else {
            Issue.record("the directory is not shown")
            return
        }
        let room = PublicRoomSummary(id: try RoomId("!public:fabric.test"), name: nil, topic: nil, alias: nil, memberCount: 3, worldReadable: true, joinRule: nil)

        // Act
        model.join(room)
        try await open.scene.waitForIntent("sync.membership", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(open.window.statistics.formsPresented == 1)
    }

    /// Room › Room Info reads the shown room's settings from the store into the inspector, and a change made in the form
    /// queues the state event.
    @Test func roomInfoReadsTheRoomsSettingsAndQueuesAChange() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let forms = open.session.surface.forms

        // Act
        open.window.perform(.roomInfo)
        await open.scene.settle { open.window.inspector.content == .roomInfo(open.rooms[0]) }
        let reading = await forms.currentSettings(of: open.rooms[0])
        let outcome = await forms.settings.apply(.topic("Plans for the week"), in: open.rooms[0])
        try await open.scene.waitForIntent("sync.setState", of: open.account.key, feed: open.session.surface.feed)
        let collapsed = open.window.inspectorItem.isCollapsed
        await open.close()

        // Assert
        #expect(reading == .settings(RoomSettings(name: "Room 0", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)))
        #expect(outcome == .applied)
        #expect(collapsed == false)
    }

    /// View › Members and Threads fill the inspector with the shown room's members and threads and show it; Toggle
    /// Inspector hides it and shows it again.
    @Test func membersThreadsAndToggleDriveTheInspector() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)

        // Act
        open.window.perform(.members)
        let collapsedAfterMembers = open.window.inspectorItem.isCollapsed
        let members = open.window.inspector.shown as? MemberListViewController
        await open.scene.settle { members?.displayed.count == 2 }
        let membersContent = open.window.inspector.content
        open.window.perform(.threads)
        let threadsContent = open.window.inspector.content
        open.window.perform(.toggleInspector)
        let collapsedAfterToggle = open.window.inspectorItem.isCollapsed
        open.window.perform(.toggleInspector)
        let collapsedAfterSecondToggle = open.window.inspectorItem.isCollapsed
        await open.close()

        // Assert
        #expect(collapsedAfterMembers == false)
        #expect(membersContent == .members(open.rooms[0]))
        #expect(Set(members?.displayed.map(\.id) ?? []) == [AppScene.me, AppScene.alice])
        #expect(threadsContent == .threads(open.rooms[0]))
        #expect(collapsedAfterToggle)
        #expect(collapsedAfterSecondToggle == false)
    }

    /// View › Bigger, Smaller and Actual Size step the timeline's text size, keep it in the window's preferences, and
    /// disable themselves at the limits.
    @Test func textSizeCommandsStepTheSizeAndKeepIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let actualSizeAtLaunch = open.window.canPerform(.actualSize)

        // Act
        open.window.perform(.bigger)
        let bigger = open.scene.preferences.textSize.points
        open.window.perform(.actualSize)
        let actual = open.window.textLayout.style.textSize.points
        for _ in 0..<10 {
            open.window.perform(.smaller)
        }
        let smallest = open.window.textLayout.style.textSize.points
        let smallerAtLimit = open.window.canPerform(.smaller)
        await open.close()

        // Assert
        #expect(actualSizeAtLaunch == false)
        #expect(bigger == 14)
        #expect(actual == 13)
        #expect(smallest == 9)
        #expect(smallerAtLimit == false)
    }

    /// Go › Jump to First Unread shows the shown room's first event after the read position (no receipt: its first
    /// message).
    @Test func jumpToFirstUnreadShowsTheFirstEventAfterTheReadPosition() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        let first = try EventId("$m0-0:fabric.test")

        // Act
        open.window.perform(.jumpToFirstUnread)
        await open.scene.settle { open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], first))) }
        await open.close()

        // Assert
        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], first))))
    }

    /// Go › Quick Switcher offers the listed rooms for the empty query and opens the room chosen.
    @Test func quickSwitcherOffersTheListedRoomsAndOpensTheChosenOne() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3)
        open.window.perform(.quickSwitcher)
        let source = QuickSwitchRooms(readers: open.session.surface.readers, directory: open.session.surface.searches.directory, listed: open.session.list.displayed.map(\.id), locale: Locale(identifier: "en_US_POSIX"))
        let offered = await source.rooms(matching: "", limit: 50)

        // Act
        if let switcher = open.window.quickSwitcher, let chosen = offered.last {
            open.window.quickSwitcher(switcher, didChoose: chosen)
        }
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(offered.map(\.room) == open.session.list.displayed.map(\.id))
        #expect(Set(offered.map(\.title)) == ["Room 0", "Room 1", "Room 2"])
        #expect(shown == offered.last?.room)
    }

    /// Edit › Search All Rooms shows the search pane in the inspector; a query lists the local hit.
    @Test func searchAllRoomsListsTheLocalHit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.window.perform(.searchAllRooms)
        let pane = open.window.inspector.shown as? SearchPaneController

        // Act
        pane?.search(for: "message")
        await open.scene.settle { pane?.results.displayed.isEmpty == false }
        let hits = pane?.results.displayed.map(\.hit.event) ?? []
        await open.close()

        // Assert
        #expect(open.window.inspector.content == .search)
        #expect(hits == [try EventId("$m0-0:fabric.test")])
    }

    /// Help › Fabric Help lists the commands of the main menu with their shortcuts.
    @Test func helpListsTheShortcutsOfTheMainMenu() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        open.window.perform(.help)
        let lines = open.window.help?.lines ?? []
        await open.close()

        // Assert
        #expect(open.window.statistics.helpOpened == 1)
        #expect(lines.contains { $0.hasSuffix("⌘K") })
        #expect(lines.contains { $0.hasSuffix("⇧⌘F") })
    }

    /// Without an account (the sign-in shows) the commands that act on an account are disabled.
    @Test func accountCommandsAreDisabledWithoutAnAccount() async throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        let enabled = [MenuCommand.newMessage, .newRoom, .joinRoom, .searchAllRooms, .quickSwitcher, .members, .markAsRead, .back]
            .filter { composition.window?.canPerform($0) == true }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(enabled.isEmpty)
        #expect(end == .quit)
    }
}

/// A launched window over a signed-in account of seeded rooms, with the runtime started.
@MainActor
struct OpenWindow {
    /// The scene.
    let scene: AppScene
    /// The composition.
    let composition: AppComposition
    /// Its run.
    let run: Task<AppRunEnd, Never>
    /// The account.
    let account: RegisteredAccount
    /// The rooms, in seeding order.
    let rooms: [RoomId]

    /// The window.
    var window: MainWindowController {
        composition.window!
    }

    /// The shown account's session.
    var session: AccountSession {
        composition.window!.session!
    }

    /// Launches over `rooms` rooms named "Room n" joined by the account's user and Alice (and Carol in the rooms of
    /// `crowdedIn`), each with `messages` text messages from Alice (at least one in the rooms of `unreadIn`) and the
    /// `extra` events, plus the space `space` of the rooms at `spaceChildren` when named, then lets `prepare` write what else
    /// the store should hold, launches and waits until the runtime started. The account is a guest when `access` says so.
    static func launch(
        rooms count: Int, messages: Int = 0, unreadIn: Set<Int> = [], space: String? = nil, spaceChildren: [Int] = [], crowdedIn: Set<Int> = [],
        extra: [SceneMessage] = [], access: TokenAccess = .member, state: [Int: [SceneState]] = [:],
        prepare: (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> OpenWindow {
        let scene = try AppScene()
        let account = try await scene.signIn(access: access)
        let rooms = try (0..<count).map { try RoomId("!room\($0):fabric.test") }
        let carol = try UserId("@carol:fabric.test")
        var joined = rooms.enumerated().map {
            SceneRoom(room: $0.element, name: "Room \($0.offset)", others: crowdedIn.contains($0.offset) ? [carol] : [], state: state[$0.offset] ?? [])
        }
        if let space {
            joined.append(SceneRoom(room: try RoomId("!space:fabric.test"), name: space, children: spaceChildren.map { rooms[$0] }))
        }
        try await scene.join(joined, in: account.key)
        let texts = rooms.enumerated().flatMap { index, room in
            (0..<(unreadIn.contains(index) ? max(messages, 1) : messages)).map { message in
                SceneMessage.text("$m\(index)-\(message):fabric.test", in: room, body: "message \(message)", at: 1_700_000_100_000 + Int64(message) * 1_000)
            }
        }
        if !texts.isEmpty || !extra.isEmpty {
            try await scene.sync(texts + extra, in: account.key)
        }
        try await prepare(scene, account)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        return OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: rooms)
    }

    /// Returns once this process owns the account (the launch only waits for the runtime to start), so owner work the
    /// test drives (history, the thread list) is work this process does rather than a `notOwned` answer that depends on
    /// how fast the lease is acquired; the suite's time limit ends a wait for ownership that never comes.
    func waitUntilOwned() async {
        guard let coordinator = composition.process?.runtime.coordinator else {
            return
        }
        let changes = coordinator.stateChanges()
        guard await coordinator.runtime(of: account.key) == nil else {
            return
        }
        for await change in changes where change.account == account.key {
            if case .owning = change.state {
                return
            }
        }
    }

    /// Shows `room` and runs frames until its timeline shows rows.
    func showRoomWithRows(_ room: RoomId) async throws {
        session.open(room, origin: .keyboard)
        await scene.settle { !window.timeline.displayed.isEmpty && Self.powerRulesRead(window.timeline.shownRoomCapabilities) }
    }

    /// Whether the rows were configured with the room's power rules read (DC 9.7), which the actions they decide wait
    /// for; every scene room has complete state, so its rules are always known once read.
    private static func powerRulesRead(_ room: RowRoomCapabilities) -> Bool {
        guard case .read(let capabilities) = room, case .known(_) = capabilities.powerReading else {
            return false
        }
        return true
    }

    /// Selects the first message row of the timeline, as the keyboard does.
    func selectFirstMessage() {
        guard let row = window.timeline.displayed.firstIndex(where: { if case .message = $0.content { true } else { false } }) else {
            return
        }
        window.timeline.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    /// Quits the app and waits for its run to end.
    func close() async {
        _ = await scene.quit(composition, run: run)
    }
}
