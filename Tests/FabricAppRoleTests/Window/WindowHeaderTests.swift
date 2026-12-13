import AppKit
import CoreImage
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// The conversation header, the toolbar's search, the rail and the window's title in the production window (DESIGN.md
/// 3.3, 3.7, 3.19, 3.29): every control of the header acts, the header names the conversation from its own summary and
/// changes only once the new conversation's facts are read, the rail's tabs follow the list's view, the menus mirror
/// their menu-bar counterparts, and a locked account disables the shell.
///
/// The store is seeded through DC's writers and edits are read back as the intents the owner imported.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowHeaderTests {
    /// The kind glyph follows the join rule, never encryption: `public` and `restricted` give `number`; `invite`,
    /// `knock`, `knock_restricted` and a room with no join rule give the padlock, encrypted or not.
    @Test func headerGlyphFollowsTheJoinRuleNotEncryption() async throws {
        // Arrange
        let rules = ["public", "restricted", "invite", "knock", "knock_restricted"]
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        var state: [Int: [SceneState]] = [:]
        for (index, rule) in rules.enumerated() {
            state[index] = [SceneState(type: "m.room.join_rules", content: #"{"join_rule":"\#(rule)"}"#)]
            state[index + rules.count] = [SceneState(type: "m.room.join_rules", content: #"{"join_rule":"\#(rule)"}"#), encryption]
        }
        let open = try await OpenWindow.launch(rooms: rules.count * 2 + 1, crowdedIn: Set(0...(rules.count * 2)), state: state)

        // Act
        var kinds: [HeaderKind] = []
        for room in open.rooms {
            try await open.showHeader(of: room)
            kinds.append(try #require(open.window.header.content).kind)
        }
        await open.close()

        // Assert
        let plain: [HeaderKind] = [.publicRoom, .publicRoom, .privateRoom, .privateRoom, .privateRoom]
        #expect(kinds == plain + plain + [.privateRoom])
    }

    /// The "Not encrypted" badge shows only where the room has no encryption: an encrypted room shows nothing there,
    /// encrypted or not whatever its join rule.
    @Test func notEncryptedBadgeShowsOnlyWithoutEncryption() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let anyone = SceneState(type: "m.room.join_rules", content: #"{"join_rule":"public"}"#)
        let open = try await OpenWindow.launch(rooms: 4, crowdedIn: [0, 1, 2, 3], state: [1: [encryption], 2: [anyone], 3: [anyone, encryption]])

        // Act
        var badges: [Bool] = []
        for room in open.rooms {
            try await open.showHeader(of: room)
            badges.append(try #require(open.window.header.content).notEncrypted)
        }
        await open.close()

        // Assert
        #expect(badges == [true, false, true, false])
    }

    /// The window's title and the header's name are the conversation's name, read from its own summary, so a room the
    /// list does not show (the list shows DMs only) is named, not shown by its ID; with no conversation, "Fabric".
    @Test func windowTitleIsTheConversationName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        try await open.showHeader(of: open.rooms[0])
        let first = (title: open.window.window?.title, header: open.window.header.content?.name)

        // Act
        open.session.chooseFilter(.people)
        await open.scene.settle { open.session.listModel.filter == .people && !open.session.list.displayed.contains { $0.id == open.rooms[1] } }
        try await open.showHeader(of: open.rooms[1])
        let hidden = (title: open.window.window?.title, header: open.window.header.content?.name)
        open.session.showNoRoom()
        let none = open.window.window?.title
        await open.close()

        // Assert
        #expect(first.title == "Room 0")
        #expect(first.header == "Room 0")
        #expect(hidden.title == "Room 1")
        #expect(hidden.header == "Room 1")
        #expect(none == "Fabric")
    }

    /// Switching conversations never leaves a header naming the conversation shown before above the new one's messages
    /// and message box: the new conversation's header comes at once, whole, its name and kind from its list row, the
    /// window's title and the message box's placeholder with it, no part its facts decide (no star, no bell, no
    /// details), the star's and the bell's places held; the menu's facts are cleared at once, so no item acts on the
    /// room before with its facts; once the facts are read the header shows the star and all four tabs.
    @Test func headerChangesToTheShownConversationAtOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 8)
        try await open.showHeader(of: open.rooms[0])

        // Act
        open.session.open(open.rooms[7], origin: .keyboard)
        let meanwhile = open.window.header.content
        let titleMeanwhile = open.window.window?.title
        let menuMeanwhile = open.window.conversation
        let placeholderMeanwhile = open.window.pane.composerSurface.subject.name
        try await open.showHeader(of: open.rooms[7])
        let after = open.window.header.content
        await open.close()

        // Assert
        #expect(meanwhile?.conversation == open.rooms[7].rawValue)
        #expect(meanwhile?.name == "Room 7")
        #expect(meanwhile?.star == .absent)
        #expect(meanwhile?.alerts == .absent)
        #expect(meanwhile?.details == HeaderDetails.none)
        #expect(meanwhile?.held == HeaderHeldPlaces(star: true, bell: true))
        #expect(meanwhile?.tabs == .all)
        #expect(titleMeanwhile == "Room 7")
        #expect(placeholderMeanwhile == "Room 7")
        #expect(menuMeanwhile == .none)
        #expect(after?.conversation == open.rooms[7].rawValue)
        #expect(after?.name == "Room 7")
        #expect(after?.star == .off)
        #expect(after?.held == HeaderHeldPlaces.none)
        #expect(after?.tabs == .all)
    }

    /// The buttons and the editor's subject are complete at the first draw when we already read this room.
    /// Receiving a change before opening it invalidates those facts even without a live watcher for that room.
    @Test func preparedHeaderIsCompleteOnArrivalAndInvalidatedBeforeReuse() async throws {
        let open = try await OpenWindow.launch(rooms: 8, messages: 5)
        await open.waitUntilOwned()
        try await open.showHeader(of: open.rooms[0])
        _ = await open.scene.rest()
        let room = open.rooms[1]
        let opening = await open.session.prepareOpening(of: room, at: .liveEnd, speculative: true)
        open.session.open(room, origin: .pointer, prepared: opening)
        let first = open.window.header.content
        let subject = open.window.pane.composerSurface.subject.name
        #expect(first?.conversation == room.rawValue)
        #expect(first?.star == .off)
        #expect(first?.notEncrypted == true)
        #expect(first?.held == HeaderHeldPlaces.none)
        #expect(subject == "Room 1")

        let other = open.rooms[7]
        _ = await open.session.prepareOpening(of: other, at: .liveEnd, speculative: true)
        #expect(open.session.preparedHeader(for: other) != nil)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let rename = try AppScene.event(
            #"{"event_id":"$newname:fabric.test","type":"m.room.name","state_key":"","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1800000000000,"content":{"name":"New name"}}"#,
            in: other)
        let delta = RoomDelta(
            room: other, section: .join, state: .after(StateBlock(events: [rename]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)),
            receipts: [], accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: AppScene.me)
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(other)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        // The runtime sends the commit to the window's feed after the writer returns.
        await open.scene.settle { open.session.preparedHeader(for: other) == nil }
        #expect(open.session.preparedHeader(for: other) == nil)
        try await open.showHeader(of: other)
        #expect(open.window.header.content?.name == "New name")
        await open.close()
    }

    /// The parts a header's facts decide arrive without moving anything, frame by frame through a switch whose facts are
    /// held back (every store reader busy, so no read of them can end before the hold is let go): the frame the switch
    /// draws and every frame while the facts arrive name the new conversation; the kind, the name, Find and More stand in
    /// one place in every frame; while the facts are held only Find and More can be pressed; once they are read the
    /// star, the bell and the title's details button can be.
    @Test func headerPartsArriveWithoutMovingAnything() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 8)
        try await open.showHeader(of: open.rooms[0])
        let window = open.window
        // Exercise a cold destination outside the nearby rooms already prepared by the sidebar.
        let room = open.rooms[7]
        var frames: [HeaderFrame] = []
        func take() {
            let frame = HeaderFrame(of: window)
            if frames.last != frame {
                frames.append(frame)
            }
        }
        let held = try #require(await HeldReaders.hold(open.session.surface.readers, in: open.scene))

        // Act
        open.session.open(room, origin: .keyboard)
        take()
        let whileHeld = frames
        await held.release()
        await open.scene.settle {
            take()
            return window.headerFacts != nil && window.header.content?.held == HeaderHeldPlaces.none
        }
        take()
        await open.close()

        // Assert
        let arrived = try #require(frames.last)
        #expect(whileHeld.allSatisfy { !$0.factsRead })
        #expect(arrived.factsRead)
        #expect(frames.allSatisfy { $0.conversation == room.rawValue && $0.name == "Room 7" })
        #expect(frames.allSatisfy { $0.titleStart == arrived.titleStart && $0.nameStart == arrived.nameStart })
        #expect(frames.allSatisfy { $0.find == arrived.find && $0.more == arrived.more })
        #expect(whileHeld.allSatisfy { $0.pressable == ["find", "more"] })
        #expect(arrived.pressable.isSuperset(of: ["star", "bell", "title", "find", "more"]))
    }

    /// The header's star adds the favourite as the list row's item does, after every stored favourite, the ones the
    /// list's view hides included: with favourites at 0.2 and 0.6 hidden by the DMs view, the owner's `PUT` of the new
    /// tag orders it after 0.6.
    @Test func headerStarAddsTheFavouriteAfterEveryStoredOne() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3) { scene, account in
            try await scene.tag(try RoomId("!room1:fabric.test"), tags: #"{"m.favourite":{"order":0.2}}"#, in: account.key)
            try await scene.tag(try RoomId("!room2:fabric.test"), tags: #"{"m.favourite":{"order":0.6}}"#, in: account.key)
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-tags"}"#)
            scene.transport.answer(.get, "/_matrix/client/v3/user/@me:fabric.test/rooms/!room0:fabric.test/tags", status: 200, body: #"{"tags":{}}"#)
            scene.transport.answer(.put, Self.favouritePath, status: 200, body: "{}")
        }
        await open.waitUntilOwned()
        open.session.chooseFilter(.people)
        try await open.showHeader(of: open.rooms[0])

        // Act
        let enabled = open.window.canPerform(.togglePin)
        open.window.header.star.performClick(nil)
        let write = await open.scene.transport.firstWrite(under: Self.favouritePath)
        let informed = open.scene.prompts.informations
        await open.close()

        // Assert
        let order = try #require(write.flatMap { try? JSONDocument.parse($0.seen.body).root["order"]?.number().double() })
        #expect(enabled)
        #expect(informed.isEmpty)
        #expect(write?.method == .put)
        #expect(open.window.statistics.pinsRecorded == 1)
        #expect(order > 0.6)
        #expect(order < 1)
    }

    /// The path of the shown room's `m.favourite` tag.
    static let favouritePath = "/_matrix/client/v3/user/@me:fabric.test/rooms/!room0:fabric.test/tags/m.favourite"

    /// The facepile opens the details sheet on its Members tab, the one member list of the conversation (DESIGN.md 3.7.2,
    /// 3.13.1), never the right card's; with the sheet open on another tab it turns it to Members and never closes it.
    /// Its count is the room's joined count and its faces leave the user out once three others are joined.
    @Test func headerFacepileOpensTheMembers() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0])
        try await open.showHeader(of: open.rooms[0])
        let members = open.window.header.content?.members
        let window = open.window

        // Act
        window.header.facepileButton.performClick(nil)
        await open.commandsSettled()
        let first = (form: window.details.form, tab: window.details.sheet?.selectedTab, inspector: window.inspector.content)
        window.details.sheet?.select(.about)
        window.header.facepileButton.performClick(nil)
        await open.commandsSettled()
        let second = (form: window.details.form, tab: window.details.sheet?.selectedTab, room: window.details.room)
        await open.close()

        // Assert
        #expect(members?.count == 3)
        #expect(members?.faces.count == 3)
        #expect(first.form == .sheet)
        #expect(first.tab == .members)
        #expect(first.inspector != .members(open.rooms[0]))
        #expect(second.form == .sheet)
        #expect(second.tab == .members)
        #expect(second.room == open.rooms[0])
    }

    /// The header's ⋯ card holds the Conversation menu's row items, Copy link (under Copy ›), Jump to date…, Verify… and
    /// the leave or held item, each shown exactly when the menu bar shows it with its key and action, for a member and a guest,
    /// over a joined and a held conversation; it adds exactly Room details and Find in conversation, in sentence case.
    @Test(arguments: [TokenAccess.member, .guest])
    func headerMenuMatchesTheConversationMenu(_ access: TokenAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, access: access) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        let subset = [
            FabricMenuAction.togglePin, .toggleRead, .toggleLowPriority, .copyConversationLink, .jumpToDate, .verifyPerson, .leaveConversation,
            .forgetConversation, .removeFromList,
        ].map(\.selector)
        func describe(_ items: [NSMenuItem]) -> [String] {
            // The card words its items in sentence case and the menu bar in Title Case, so the commands are compared.
            items.filter { !$0.isHidden && $0.action.map(subset.contains) == true }.map { "\($0.keyEquivalent) \($0.action.map(NSStringFromSelector) ?? "")" }
                .sorted()
        }

        // Act
        var readings: [(header: [String], bar: [String], extras: [String], tags: Bool, barTags: Bool)] = []
        for (room, expecting) in [(open.rooms[0], ShownExpectation.joined), (open.rooms[1], .held)] {
            try await open.show(room, expecting: expecting)
            let header = try #require(open.window.headerMenu())
            let bar = try open.conversationMenu().items
            let shown = header.items.filter { !$0.isHidden && !$0.isSeparatorItem }
            let extras = shown.filter { $0.submenu == nil && $0.action.map(subset.contains) != true }.map(\.title)
            let copy = shown.first { $0.title == "Copy" }?.submenu?.items ?? []
            readings.append(
                (describe(header.items + copy), describe(bar), extras, shown.contains { $0.submenu != nil && $0.title != "Copy" },
                 bar.contains { $0.identifier == FabricMenuBar.tagsIdentifier && !$0.isHidden }))
        }
        await open.close()

        // Assert
        for reading in readings {
            #expect(reading.header == reading.bar)
            #expect(reading.extras == ["Room details", "Find in conversation"])
            #expect(reading.tags == reading.barTags)
        }
        #expect(readings.first?.header.isEmpty == false)
    }

    /// The pending header hides the call split button. Once the two-member conversation's facts arrive, the same
    /// header shows it with Video Call, Voice Call, a separator and Share My Screen…, with the Conversation menu's
    /// enablement. A conversation with three members hides it again.
    /// Lay out the header before sampling visibility because the call state can update before AppKit updates the box.
    @Test func callButtonOnlyWhereACallCanBePlaced() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, crowdedIn: [1])
        await open.commandsSettled()
        open.session.showNoRoom()
        let bar = try open.conversationMenu()
        let header = open.window.header
        let room = open.rooms[0]
        let held = try #require(await HeldReaders.hold(open.session.surface.readers, in: open.scene))

        // Act
        open.session.open(room, origin: .keyboard)
        header.layoutSubtreeIfNeeded()
        let pending = header.content
        let pendingFacts = open.window.headerFacts
        let pendingHidden = header.callBox.isHidden
        await held.release()
        await open.scene.settle { open.window.headerFacts != nil && header.content?.call == .menu(.enabled) }
        header.layoutSubtreeIfNeeded()
        let pair = header.content?.call
        let pairHidden = header.callBox.isHidden
        let menu = open.window.callMenu()
        let reading = open.items(of: bar)
        let enabled = menu.items.filter { !$0.isSeparatorItem }.map { open.window.router.validateMenuItem($0) }
        let barEnabled = ["Start Video Call", "Start Voice Call", "Share My Screen…"].map { reading.enabled($0) }
        try await open.showHeader(of: open.rooms[1])
        let three = header.content?.call
        header.layoutSubtreeIfNeeded()
        let threeHidden = header.callBox.isHidden
        await open.close()

        // Assert
        #expect(pending?.conversation == room.rawValue)
        #expect(pendingFacts == nil)
        #expect(pending?.call == .hidden)
        #expect(pendingHidden)
        #expect(pair == .menu(.enabled))
        #expect(pairHidden == false)
        #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Video Call", "Voice Call", "-", "Share My Screen…"])
        #expect(enabled == barEnabled)
        #expect(three == .hidden)
        #expect(threeHidden)
    }

    /// Back and Forward walk the history: the toolbar capsule's items are enabled by where the history can go, its Back
    /// returns to the conversation before and Forward to the one after, and the Conversation menu holds them on ⌘[ and ⌘].
    @Test func backAndForwardWalkTheHistory() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3)
        for room in open.rooms {
            try await open.showHeader(of: room)
        }
        let atEnd = open.toolbarNavigation()

        // Act
        open.window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: open.rooms[1])
        let middle = open.toolbarNavigation()
        open.window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: open.rooms[0])
        let atStart = open.toolbarNavigation()
        open.window.router.perform(.goForward, sender: nil)
        try await open.showHeader(of: open.rooms[1])
        let keys = try open.conversationMenu().items.filter { [FabricMenuAction.goBack.selector, FabricMenuAction.goForward.selector].contains($0.action) }
            .map(\.keyEquivalent)
        await open.close()

        // Assert
        #expect(atEnd == (back: true, forward: false))
        #expect(middle == (back: true, forward: true))
        #expect(atStart == (back: false, forward: true))
        #expect(open.session.shownRoom == open.rooms[1])
        #expect(keys == ["[", "]"])
    }

    /// Both toolbar and conversation-header search controls use the query field and results page.
    @Test func toolbarSearchFieldShowsResults() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showHeader(of: try #require(open.rooms.first))
        let field = open.window.searchField
        let search = try #require(open.window.search)
        let page = search.page

        // Act
        open.window.perform(.search)
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        await open.scene.settle { !page.cards.isEmpty }
        let hits = page.cards.map(\.result.record.event)
        open.window.header.find.performClick(nil)
        let scoped = field.field.stringValue
        let isOpen = search.isOpen
        await open.close()

        // Assert
        #expect(isOpen)
        #expect(hits == [try EventId("$m0-0:fabric.test")])
        #expect(scoped.hasPrefix("in:") && scoped.contains("Room 0"))
    }

    /// The rail's + menu is Slack's Create menu: the Create heading, Message, Group or room and Space with their lines, a
    /// separator and Browse public rooms, each row sending its File menu item's action (New Message, New Group or Room…,
    /// Create Space…, Browse Public Rooms…) with that item's keys and visibility and enabled exactly as it is, for a
    /// member and for a guest.
    @Test(arguments: [TokenAccess.member, .guest])
    func createMenuMirrorsTheFileMenu(_ access: TokenAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access)
        let file = try #require(open.window.menuBar.menu(.file))
        open.window.menuBar.menuNeedsUpdate(file)
        let actions = [FabricMenuAction.newMessage, .newGroupOrRoom, .createSpace, .browsePublicRooms].map(\.selector)

        // Act
        let create = open.window.createMenu()
        let rows = create.items.filter { $0.action != nil }
        let fileItems = file.items.filter { item in item.action.map(actions.contains) ?? false }
        let router = open.window.router
        await open.close()

        // Assert
        let mirrored = rows.map { item in "\(item.keyEquivalent) \(item.keyEquivalentModifierMask.rawValue) \(item.isHidden)" }
        let filed = fileItems.map { item in "\(item.keyEquivalent) \(item.keyEquivalentModifierMask.rawValue) \(item.isHidden)" }
        #expect(create.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Create", "Message", "Group or room", "Space", "-", "Browse public rooms"])
        #expect(rows.map(\.subtitle) == ["Start a conversation in a DM", "Start a conversation around a topic", "Gather groups and rooms around a team", nil])
        #expect(mirrored == filed)
        #expect(rows.map { $0.action } == actions.map { Optional($0) })
        #expect(rows.map { router.validateMenuItem($0) } == fileItems.map { router.validateMenuItem($0) })
        #expect(rows.allSatisfy { $0.image != nil } && create.identifier == MenuCard.tiles)
    }

    /// The own avatar's menu: the user's header, with no separator under it as Slack's, Update your status (a member's
    /// only: a guest has no Status field), Profile, Preferences, and Sign out… for a member or Remove guest
    /// account… for a guest; Profile shows the user's own profile.
    @Test(arguments: [TokenAccess.member, .guest])
    func profileMenuMirrorsAccountSettings(_ access: TokenAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access)
        let menu = open.window.profileMenu()
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }

        // Act
        let viewProfile = try #require(menu.items.first { $0.title == "Profile" })
        let action = try #require(viewProfile.action)
        await open.scene.settled { _ = NSApplication.shared.sendAction(action, to: viewProfile.target, from: viewProfile) }
        await open.commandsSettled()
        let shown = open.window.inspector.content
        await open.close()

        // Assert
        let leave = access == .guest ? "Remove guest account…" : "Sign out…"
        #expect(titles.first == AppScene.me.rawValue)
        #expect(titles.contains("Update your status") == (access != .guest))
        #expect(Array(titles.suffix(4)) == ["Profile", "Preferences", "-", leave])
        #expect(menu.items.first?.isEnabled == false)
        #expect(shown == .profile(AppScene.me))
    }

    /// The account tile's menu is Slack's workspace menu: the server's head, Preferences, then the signed-in account,
    /// checked, Add account… and Sign out…; an account no member event names is titled with its user ID and has no
    /// subtitle, so the ID is never shown twice.
    @Test func accountMenuListsTheAccountsWithTheWindowsChecked() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        let menu = open.window.accountMenu()
        await open.close()

        // Assert
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == ["fabric.test", "-", "Preferences", "-", AppScene.me.rawValue, "Add account…", "Sign out…"])
        #expect(menu.items.first?.identifier == MenuCard.workspace && menu.items.first?.isEnabled == false)
        let account = try checked(4, of: menu.items, "active account in the window menu")
        #expect(account.state == NSControl.StateValue.on)
        #expect(account.subtitle == nil)
    }

    /// When no order fits after the last stored favourite (one at order 1), the header's star gives the favourites fresh
    /// orders spread over the range in their order, the new one last: 0.25 and 0.5 for the two stored, 0.75 for the
    /// shown room.
    @Test func headerStarRenumbersTheFavouritesWhenNoOrderFitsAfterThem() async throws {
        // Arrange
        let paths = (0..<3).map { "/_matrix/client/v3/user/@me:fabric.test/rooms/!room\($0):fabric.test/tags/m.favourite" }
        let open = try await OpenWindow.launch(rooms: 3) { scene, account in
            try await scene.tag(try RoomId("!room1:fabric.test"), tags: #"{"m.favourite":{"order":0.2}}"#, in: account.key)
            try await scene.tag(try RoomId("!room2:fabric.test"), tags: #"{"m.favourite":{"order":1}}"#, in: account.key)
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-tags"}"#)
            for room in 0..<3 {
                scene.transport.answer(.get, "/_matrix/client/v3/user/@me:fabric.test/rooms/!room\(room):fabric.test/tags", status: 200, body: #"{"tags":{}}"#)
            }
            for path in paths {
                scene.transport.answer(.put, path, status: 200, body: "{}")
            }
        }
        await open.waitUntilOwned()
        try await open.showHeader(of: open.rooms[0])

        // Act
        open.window.header.star.performClick(nil)
        var orders: [Double?] = []
        for path in [paths[1], paths[2], paths[0]] {
            let write = await open.scene.transport.firstWrite(under: path)
            orders.append(write.flatMap { try? JSONDocument.parse($0.seen.body).root["order"]?.number().double() })
        }
        await open.commandsSettled()
        let recorded = open.window.statistics.pinsRecorded
        await open.close()

        // Assert
        #expect(orders == [0.25, 0.5, 0.75])
        #expect(recorded == 1)
    }

    /// The header's call split button and the menu bar never disagree (3.29.6): where the menu bar's Start Voice Call is
    /// enabled the button is ready, and its main segment places a voice call, not a video one; once the call runs, the
    /// button shows the call and the menu bar offers no new call but Call Window.
    @Test func callSplitButtonAndMenuBarNeverDisagree() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let bar = try open.conversationMenu()
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle {
            open.session.callPeer == .known(open.rooms[0], .user(AppScene.alice)) && window.header.content?.call == .menu(.enabled)
        }
        let ready = (window.header.content?.call, open.items(of: bar).enabled("Start Voice Call"), window.header.callButton.isEnabled)

        // Act
        window.header.callButton.performClick(nil)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle { open.session.calls.live[open.rooms[0]] != nil && window.header.content?.call != .menu(.enabled) }
        let plans = open.scene.callMedia.engine.plans
        let running = (window.header.content?.call, open.items(of: bar).enabled("Start Voice Call"), window.canPerform(.showCallWindow))
        await open.close()

        // Assert
        #expect(ready.0 == .menu(.enabled))
        #expect(ready.1)
        #expect(ready.2)
        #expect(plans == [CapturePlan(audio: .microphone, video: .none)])
        guard case .join(let join) = running.0 else {
            Issue.record("the header's call button does not show the running call: \(String(describing: running.0))")
            return
        }
        #expect(join.purpose == .showCall)
        #expect(running.1 == false)
        #expect(running.2)
    }

    /// An empty `/sync` lets the running stream observe a receipt before the next poll brings the invite. While the
    /// live invite rings, the header's Join button prepares the test microphone and sends the answer.
    @Test func headerJoinAnswersTheRingingCall() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.syncGlobalAccountData(type: "org.fabric.test.position", content: "{}", in: account.key)
        }
        await open.waitUntilOwned()
        let window = open.window
        try await open.showHeader(of: room)
        let transport = open.scene.transport
        let syncPath = "/_matrix/client/v3/sync"
        transport.answerOnce(.get, syncPath, status: 200, body: #"{"next_batch":"before-ring"}"#)
        await open.scene.settle { transport.requests(.get, syncPath).contains { $0.query("since") == "before-ring" } }
        let invite = SceneMessage.callInvite("$ring:fabric.test", call: "ringing-call", in: room, at: 1_700_000_100_000).json()
        transport.answerOnce(
            .get, syncPath, status: 200,
            body: #"{"next_batch":"ring1","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(invite)],"limited":false}}}}}"#)
        await open.scene.settle {
            if case .join(let join) = window.header.content?.call { join.purpose == .answer && join.enablement == .enabled } else { false }
        }

        // Act
        window.header.callButton.performClick(nil)
        await open.scene.settle { !open.scene.callMedia.engine.prepared.isEmpty }
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        let prepared = open.scene.callMedia.engine.prepared.count
        await open.close()

        // Assert
        #expect(prepared == 1)
    }

    /// A custom key for a hidden command beeps or explains. The Alerts key explains the guest limit in a
    /// conversation and beeps with none shown. Jump to Date also beeps over a held conversation.
    @Test func keyOfAHiddenItemBeepsOrExplains() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, access: .guest) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        try await open.show(open.rooms[0])

        // Act
        let explained = try MenuRulesCompositionTests.answerHiddenCommand(WindowShortcuts.hideAlerts, key: "ꜽ", in: open.window)
        let explanations = open.window.statistics.fullAccountExplanations
        let beepsAfterExplaining = open.scene.sounds.played
        try await open.show(open.rooms[1], expecting: .held)
        let held = try MenuRulesCompositionTests.answerHiddenCommand(WindowShortcuts.jumpToDate, key: "ꜹ", in: open.window)
        open.session.showNoRoom()
        let silent = try MenuRulesCompositionTests.answerHiddenCommand(WindowShortcuts.hideAlerts, key: "ꜽ", in: open.window)
        let informed = open.scene.prompts.informations
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(explained == .handled)
        #expect(explanations == 1)
        #expect(beepsAfterExplaining.isEmpty)
        #expect(informed == ["Guest accounts can't change alerts."])
        #expect(held == .handled)
        #expect(silent == .handled)
        #expect(open.scene.sounds.played == [.beep, .beep])
        #expect(open.window.statistics.fullAccountExplanations == 1)
        #expect(intents.contains("sync.sharedDocumentEdit") == false)
    }

    /// A locked account ([S20]) disables the shell: the search field, Back and Forward, the rail's tabs and +, the
    /// space tiles, and New Message, Search and Home; the account tile still opens the account menu.
    @Test func lockedAccountDisablesShellActions() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        await open.waitUntilOwned()

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: open.scene.transport)
        await open.scene.settle { open.window.lockedSlots.state == LockedAccountState.locked }
        let rail = open.window.shell.rail
        let commands = [MenuCommand.newMessage, .search, .home, .findInConversation].map { open.window.canPerform($0) }
        let created = open.window.createMenu().items.filter { $0.action != nil }.map { open.window.router.validateMenuItem($0) }
        let field = open.window.toolbar.searchField.isEnabled
        await open.close()

        // Assert
        #expect(field == false)
        #expect(open.window.toolbar.isLocked)
        #expect(rail.tabTiles.allSatisfy { !$0.isEnabled })
        #expect(rail.createTile.isEnabled == false)
        #expect(rail.accountTile.isEnabled)
        #expect(open.session.rail.isEnabled == false)
        #expect(commands == [false, false, false, false])
        #expect(created.allSatisfy { !$0 })
    }

    /// The header's parts follow the membership (3.7.4): a joined room shows the star, the bell, the details, Find and
    /// all four tabs, its facepile leaving the user out once three others are joined and counting the room's joined
    /// count; a held room keeps the facepile, Find and the tabs without star or bell; an invite shows plain text and
    /// Messages alone; a guest has no star.
    @Test func headerContentFollowsTheMembership() throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let others = try ["@a:fabric.test", "@b:fabric.test", "@c:fabric.test"].map { try UserId($0) }
        let header = StoredHeaderFacts(topic: "t", access: .restricted, joinedMembers: [AppScene.me] + others, joinedCount: 120, encryption: .encrypted)
        let joined = MenuConversation.joined(JoinedConversationFacts(tags: StoredRoomTags(names: []), placing: .refused(.notTwoMembers), alerts: .read(.alerting)))
        func content(_ menu: MenuConversation, _ capabilities: AccountCapabilities = .member) -> ConversationHeaderContent {
            MainWindowController.headerContent(
                name: "Room", room: room, me: AppScene.me,
                facts: ShownConversationFacts(room: room, menu: menu, header: header, name: nil, directness: .notDirect), capabilities: capabilities,
                call: .hidden)
        }

        // Act
        let member = content(joined)
        let reading = content(.joined(JoinedConversationFacts(
            tags: StoredRoomTags(names: []), placing: .refused(.notTwoMembers), alerts: .loading)))
        let held = content(.held)
        let invite = content(.invited)
        let guest = content(joined, AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))

        // Assert
        #expect(member.star == .off)
        #expect(member.alerts == .alerting)
        #expect(reading.alerts == .loading)
        #expect(member.members?.count == 120)
        #expect(member.members?.faces == others.map { AvatarContent.defaultAvatar(userID: $0) })
        #expect(member.tabs == .all && member.details == .offered && member.find)
        #expect(held.star == .absent && held.alerts == .absent)
        #expect(held.members?.count == 120)
        #expect(held.tabs == .all && held.find)
        #expect(invite.tabs == .messagesOnly && invite.details == .none && !invite.find && invite.members == nil)
        #expect(guest.star == .absent)
    }

    /// The bell is the one Slack's header gives the level (3.13.4): it rings where every message alerts, by the room's
    /// default or by its own rule over a mentions-only default, and is plain where only mentions and keywords alert, or
    /// before the level is read.
    @Test func theBellRingsWhileEveryMessageAlerts() throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let header = StoredHeaderFacts(topic: nil, access: .restricted, joinedMembers: [AppScene.me], joinedCount: 1, encryption: .encrypted)
        func state(_ setting: RoomNotificationSetting, _ level: RoomDefaultLevel) -> RoomNotificationState {
            RoomNotificationState(room: room, setting: setting, defaultLevel: level)
        }

        // Act
        let bells = [state(.defaultSetting, .everyMessage), state(.allMessages, .mentionsAndKeywordsOnly), state(.defaultSetting, .mentionsAndKeywordsOnly)]
            .map(MainWindowController.alertingBell)
        let unread = MainWindowController.alertingBell(nil)
        let joined = JoinedConversationFacts(
            tags: StoredRoomTags(names: []), placing: .refused(.notTwoMembers), alerts: .read(.alerting), notifications: state(.defaultSetting, .everyMessage))
        let content = MainWindowController.headerContent(
            name: "Room", room: room, me: AppScene.me,
            facts: ShownConversationFacts(room: room, menu: .joined(joined), header: header, name: nil, directness: .notDirect), capabilities: .member,
            call: .hidden)

        // Assert
        #expect(bells == [.ringing, .ringing, .alerting])
        #expect(unread == .alerting)
        #expect(content.alerts == .ringing)
    }
}

extension OpenWindow {
    /// Shows `room` and waits until the header shows it, read whole.
    func showHeader(of room: RoomId) async throws {
        session.open(room, origin: .keyboard)
        await scene.settle { window.header.content?.conversation == room.rawValue && window.conversation != .none }
    }

    /// Whether the toolbar's Back and Forward are enabled.
    func toolbarNavigation() -> (back: Bool, forward: Bool) {
        (window.toolbar.band.back.isEnabled, window.toolbar.band.forward.isEnabled)
    }
}

extension SceneMessage {
    /// The event as a `/sync` timeline carries it.
    func json() -> String {
        let key = stateKey.map { #","state_key":"\#($0)""# } ?? ""
        return #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)\#(key)}"#
    }
}

extension AppScene {
    /// Stores `room`'s `m.tag` room account data with the tags object `tags` (JSON text), as a sync delivers it.
    func tag(_ room: RoomId, tags: String, in account: AccountKey) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"m.tag","content":{"tags":\#(tags)}}"#.utf8)).root)
        let me = Self.me
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: me, in: &txn)
            }
        }
    }

}

/// One laid-out frame of the window's conversation header: what it names, whether the shown conversation's facts are
/// read, where its kind, name, Find and More stand, and which of its parts a person can press.
@MainActor
private struct HeaderFrame: Equatable {
    /// The conversation the header shows.
    let conversation: String
    /// Its name.
    let name: String
    /// Whether the window holds the shown conversation's facts.
    let factsRead: Bool
    /// Where the kind starts (the title's button starts 4 pt before it).
    let titleStart: CGFloat
    /// Where the name starts.
    let nameStart: CGFloat
    /// Find's frame.
    let find: CGRect
    /// More's frame.
    let more: CGRect
    /// The parts that show and take a press.
    let pressable: Set<String>

    /// The header of `window`, laid out now.
    init(of window: MainWindowController) {
        let header = window.header
        header.layoutSubtreeIfNeeded()
        conversation = header.content?.conversation ?? ""
        name = header.content?.name ?? ""
        factsRead = window.headerFacts != nil
        titleStart = header.titleButton.frame.minX
        nameStart = header.nameFrame.frame.minX
        find = header.find.frame
        more = header.more.frame
        let parts: [(String, NSView)] = [
            ("star", header.star), ("bell", header.bell), ("title", header.titleButton), ("members", header.facepileBox),
            ("call", header.callBox), ("find", header.find), ("more", header.more),
        ]
        pressable = Set(parts.filter { !$0.1.isHiddenOrHasHiddenAncestor }.map(\.0))
    }
}
