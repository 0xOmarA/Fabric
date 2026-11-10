import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The menu rules of DESIGN.md 3.29 that W14.15 checks across the production window (3.29.11): items under a sheet,
/// separators around hidden items, the Go to Favourite items, the keys of hidden items, and what every surface offers
/// for the server and the room it acts on.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MenuRulesCompositionTests {
    /// `windowItemsDisableUnderASheet` (3.29.2): with the leave alert up as a sheet on the window, every Fabric item that
    /// acts on the window is disabled, the View and Conversation items and the Format items the composer answers among
    /// them, while Window › Fabric ⌘0 and the other app-wide items stay enabled. Once the alert is answered, the items are
    /// enabled again as they were. The sheet is the key window, so AppKit searches its responder chain first and then
    /// the window's; the sweep finds each item's target that way.
    @Test func windowItemsDisableUnderASheet() async throws {
        // Arrange
        let open = try await RichWindow.launch()
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let before = MenuSweep(window: open.window).entries(from: window.firstResponder)
        open.scene.prompts.holds = true
        open.scene.prompts.sheets = open.scene.sheets

        // Act
        open.window.perform(.leaveRoom)
        let sheet = try #require(open.scene.sheets.attachedSheet)
        let under = MenuSweep(window: open.window, sheet: sheet).entries(from: window.firstResponder)
        let prompt = try #require(open.scene.prompts.held.last)
        prompt.answer(.cancelled)
        let sheetsAfter = open.scene.sheets.sheets.count
        let after = MenuSweep(window: open.window).entries(from: window.firstResponder)
        await open.close()

        // Assert
        let enabledUnder = Self.enabledFabricItems(under)
        let appWide = Set(under.filter { $0.action.map(FabricMenuAction.appWide.contains) == true }.map(\.path))
        #expect(!enabledUnder.isEmpty)
        #expect(enabledUnder.isSubset(of: appWide), "\(enabledUnder.subtracting(appWide).sorted())")
        let windowItems = under.filter { entry in
            !entry.hidden && entry.action?.routing == .registered && ["File", "View", "Conversation"].contains(Self.menu(of: entry))
        }
        #expect(windowItems.count > 20)
        #expect(windowItems.allSatisfy { !$0.enabled }, "\(windowItems.filter(\.enabled))")
        let formatBefore = before.filter { Self.menu(of: $0) == "Format" && $0.target is ComposerTextView }
        let formatUnder = under.filter { Self.menu(of: $0) == "Format" && $0.target is ComposerTextView }
        #expect(formatBefore.count >= 8 && formatBefore.allSatisfy(\.enabled), "\(formatBefore)")
        #expect(formatUnder.count == formatBefore.count && formatUnder.allSatisfy { !$0.enabled }, "\(formatUnder)")
        #expect(under.first { $0.action == .showMainWindow }?.enabled == true)
        #expect(under.first { $0.action == .openSettings }?.enabled == true)
        #expect(sheetsAfter == 0)
        #expect(Self.enabledFabricItems(after) == Self.enabledFabricItems(before))
    }

    /// `hiddenItemsLeaveNoStraySeparators` (3.29.2): no menu-bar menu, no header ⋯ menu and no message row menu shows a
    /// separator first, last, or next to another, for a guest, over a held conversation, over an invite (a preview of a
    /// conversation the user may join) and over an upgraded room.
    @Test func hiddenItemsLeaveNoStraySeparators() async throws {
        // Arrange
        let tombstone = SceneState(
            type: "m.room.tombstone", content: #"{"body":"This room has moved","replacement_room":"!next:fabric.test"}"#)
        let member = try await OpenWindow.launch(rooms: 3, messages: 1, state: [2: [tombstone]]) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
            try await scene.invite(to: try RoomId("!invite:fabric.test"), name: "Invite", in: account.key)
        }
        var strays: [String] = []

        // Act
        try await member.show(member.rooms[1], expecting: .held)
        strays += Self.strays(of: member, state: "held")
        try await member.show(try RoomId("!invite:fabric.test"), expecting: .invited)
        strays += Self.strays(of: member, state: "invite")
        await Self.showJoined(member.rooms[2], in: member)
        strays += Self.strays(of: member, state: "upgraded")
        await member.close()
        let guest = try await OpenWindow.launch(rooms: 1, messages: 1, access: .guest)
        try await guest.showRoomWithRows(guest.rooms[0])
        strays += Self.strays(of: guest, state: "guest")
        await guest.close()

        // Assert
        #expect(strays.isEmpty, "\(strays)")
    }

    /// `goToFavouriteFollowsTheFavouritesSection` (3.29.3): eleven favourites give nine Go to Favourite items, titled with
    /// the first nine conversations of the Favourites section in its order, with ⌘1 to ⌘9; ⌘1 opens the first. With
    /// three favourites the items hold three, ⌘4 beeps and opens nothing, and ⌥⌘1 opens the first row after Favourites.
    @Test func goToFavouriteFollowsTheFavouritesSection() async throws {
        // Arrange
        let many = try await OpenWindow.launch(rooms: 12) { scene, account in
            for index in 1...11 {
                let order = Double(12 - index) / 100
                try await scene.syncRoomAccountData(
                    try RoomId("!room\(index):fabric.test"), type: "m.tag", content: #"{"tags":{"m.favourite":{"order":\#(order)}}}"#, in: account.key)
            }
        }
        await many.scene.settle { many.window.favouriteRows.count == 11 }
        let section = many.session.list.rows.compactMap { row -> String? in
            if case .room(let item, .favourites) = row { RoomListText.title(item.title, locale: Locale(identifier: "en_US_POSIX")) } else { nil }
        }
        let manyItems = try MenuItemsCompositionTests.entries(.goToPinned, in: many)

        // Act
        let first = try #require(manyItems.first { $0.item.tag == 1 })
        many.window.router.perform(.goToPinned, sender: first.item)
        let openedByFirst = many.session.shownRoom
        let firstFavourite = many.window.favouriteRows.first
        await many.close()
        let few = try await OpenWindow.launch(rooms: 5) { scene, account in
            for index in 1...3 {
                try await scene.tag(try RoomId("!room\(index):fabric.test"), ["m.favourite"], in: account.key)
            }
        }
        await few.scene.settle { few.window.favouriteRows.count == 3 }
        let window = try #require(few.window.window)
        let fewItems = try MenuItemsCompositionTests.entries(.goToPinned, in: few)
        let shownBefore = few.session.shownRoom
        let fourth = try #require(ConversationMenuTests.key("4", [.command], in: window))
        let afterFavourites = try #require(ConversationMenuTests.key("1", [.command, .option], in: window))
        let fourthAnswer = few.window.answerHiddenKey(fourth)
        let shownAfterFourth = few.session.shownRoom
        let beeps = few.scene.sounds.played
        let afterFavouritesAnswer = few.window.answerHiddenKey(afterFavourites)
        let unpinned = try MenuItemsCompositionTests.entry(.goToFirstUnpinned, in: few)
        few.window.router.perform(.goToFirstUnpinned, sender: unpinned.item)
        let openedAfterFavourites = few.session.shownRoom
        await few.close()

        // Assert
        let titles = manyItems.map(\.item.title)
        let keys = manyItems.map { MenuKeyEquivalent(of: $0.item) }
        let numbered = (1...9).map { MenuKeyEquivalent(String($0), [.command]) }
        let allEnabled = manyItems.allSatisfy(\.enabled)
        #expect(titles == Array(section.prefix(9)))
        #expect(keys == numbered)
        #expect(allEnabled)
        #expect(openedByFirst == firstFavourite)
        #expect(fewItems.count == 3)
        #expect(fourthAnswer == .handled)
        #expect(shownAfterFourth == shownBefore)
        #expect(beeps == [.beep])
        #expect(afterFavouritesAnswer == .notHandled)
        #expect(openedAfterFavourites == few.rooms[0])
    }

    /// `keyOfAHiddenItemBeepsOrExplains` (3.29.5) past its first case: ⌘R over a held conversation, ⌘T in an
    /// announcement room where the user may send no reaction, ⇧⌘T on a server below v1.6, and ⌥⌘M for a full account
    /// over a held conversation each beep and send nothing; ⌘R where Reply is shown and enabled is left to the menu.
    @Test func keysOfHiddenItemsBeepAndSendNothing() async throws {
        // Arrange
        let announcements = SceneState(
            type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events_default":50,"events":{}}"#)
        let open = try await OpenWindow.launch(rooms: 3, messages: 1, state: [2: [announcements]]) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        let window = try #require(open.window.window)
        let reply = try #require(ConversationMenuTests.key("r", [.command], in: window))
        let react = try #require(ConversationMenuTests.key("t", [.command], in: window))
        let jump = try #require(ConversationMenuTests.key("t", [.command, .shift], in: window))
        let alerts = try #require(ConversationMenuTests.key("m", [.command, .option], in: window))
        try await open.showRoomWithRows(open.rooms[0])
        open.selectFirstMessage()
        let before = try await open.scene.intentKinds(of: open.account.key)

        // Act
        let replyWhereShown = open.window.answerHiddenKey(reply)
        try await open.show(open.rooms[1], expecting: .held)
        let replyOverHeld = open.window.answerHiddenKey(reply)
        let alertsOverHeld = open.window.answerHiddenKey(alerts)
        let jumpOnAnOldServer = open.window.answerHiddenKey(jump)
        await Self.showJoined(open.rooms[2], in: open)
        open.selectFirstMessage()
        let reactInAnnouncements = open.window.answerHiddenKey(react)
        let after = try await open.scene.intentKinds(of: open.account.key)
        let played = open.scene.sounds.played
        let explained = open.window.statistics.fullAccountExplanations
        await open.close()

        // Assert
        #expect(replyWhereShown == .notHandled)
        #expect([replyOverHeld, alertsOverHeld, jumpOnAnOldServer, reactInAnnouncements] == [.handled, .handled, .handled, .handled])
        #expect(played == [.beep, .beep, .beep, .beep])
        #expect(explained == 0)
        #expect(after == before)
    }

    /// `everySurfaceOffersOnlyWhatTheServerAndRoomSupport` (CR-W14-15, owner decision 15), in process: the menu bar, the
    /// header's ⋯ menu and a message's menu read against three servers (one advertising only the spec's minimum, r0.6.1
    /// and v1.1 with no `/capabilities` answer read; one advertising v1.1 alone; a full one advertising v1.12) over rooms
    /// of versions 1, 7, 8, 10 and 12, each also with the user holding no power (from version 12 the creator holds power
    /// above every level and may not be listed in `users`, so there the power levels list no one). An item whose server
    /// fact is missing (Jump to Date… below v1.6) is hidden, never shown disabled; an item whose room fact fails (Reply,
    /// Add Reaction…, Edit Last Message and the call items for a member without power) is hidden; and every item a
    /// surface shows disabled is so for one of 3.29's temporary states (the composer's formatting items, disabled while
    /// no text field has focus, are the focused text's and not swept here). The fault proxy's older-server rule is the
    /// integration suite's; here the server's facts are recorded in the store as a refresh would record them.
    @Test func everySurfaceOffersOnlyWhatTheServerAndRoomSupport() async throws {
        // Arrange
        let versions = ["1", "7", "8", "10", "12"]
        let servers: [(name: String, versions: [String], capabilities: String?)] = [
            ("spec minimum", ["r0.6.1", "v1.1"], nil),
            ("v1.1 only", ["v1.1"], #"{"capabilities":{}}"#),
            ("full", (1...12).map { "v1.\($0)" }, #"{"capabilities":{"m.change_password":{"enabled":true},"m.set_displayname":{"enabled":true}}}"#),
        ]
        var findings: [String] = []
        var jumpShown: [String: Bool] = [:]

        // Act
        for server in servers {
            var state: [Int: [SceneState]] = [:]
            for (index, version) in versions.enumerated() {
                let create = SceneState(type: "m.room.create", content: #"{"room_version":"\#(version)","creator":"@alice:fabric.test"}"#)
                state[index * 2] = [create]
                let users = version == "12" ? "{}" : #"{"@alice:fabric.test":100}"#
                state[index * 2 + 1] = [
                    create,
                    SceneState(
                        type: "m.room.power_levels",
                        content: #"{"users":\#(users),"events_default":50,"state_default":50,"invite":50,"kick":50,"ban":50,"redact":50}"#),
                ]
            }
            let open = try await OpenWindow.launch(rooms: versions.count * 2, messages: 1, state: state) { scene, account in
                try await scene.recordFacts(versions: server.versions, capabilities: server.capabilities, of: account.key)
            }
            await open.waitUntilOwned()
            for (index, room) in open.rooms.enumerated() {
                let label = "\(server.name), room v\(versions[index / 2])\(index % 2 == 1 ? " without power" : "")"
                await Self.showJoined(room, in: open)
                let window = open.window
                open.selectFirstMessage()
                let shell = try #require(window.window)
                shell.makeFirstResponder(window.timeline.table)
                let entries = MenuSweep(window: window).entries(from: shell.firstResponder).filter { $0.action != nil && !$0.hidden }
                for entry in entries where !entry.enabled && entry.action?.routing == .registered && Self.temporaryReason(of: entry) == nil {
                    findings.append("\(label): \(entry.path) is shown disabled")
                }
                let shownTitles = Set(entries.map(\.item.title))
                let messageItems: Set<FabricMenuAction> = [.reply, .replyInThread, .tapback, .editLastMessage]
                if index % 2 == 1 {
                    for entry in entries where entry.action.map(messageItems.contains) == true {
                        findings.append("\(label): \(entry.path) is shown to a member without power")
                    }
                }
                jumpShown[label] = shownTitles.contains(L10n.menuJumpToDate())
                if let header = open.window.headerMenu() {
                    for item in header.items where !item.isHidden && !item.isSeparatorItem && !open.window.router.validateMenuItem(item)
                        && Self.temporaryReason(ofTitle: item.title) == nil
                    {
                        findings.append("\(label): the header menu's \(item.title) is shown disabled")
                    }
                }
            }
            await open.close()
        }

        // Assert
        #expect(findings.isEmpty, "\(findings)")
        #expect(jumpShown.filter { $0.key.hasPrefix("spec minimum") || $0.key.hasPrefix("v1.1 only") }.values.allSatisfy { !$0 }, "\(jumpShown)")
        #expect(jumpShown.count == 30)
    }

    /// Shows the joined `room` and waits until the window's facts, the transcript's rows and the room's power rules are
    /// all of that room, so nothing read for the room shown before it answers for it.
    static func showJoined(_ room: RoomId, in open: OpenWindow) async {
        await open.openRoom(room)
        let window = open.window
        await open.scene.settle {
            guard window.shownFacts?.room == room, window.timeline.model?.key.room == room, !window.timeline.displayed.isEmpty,
                case .read(let capabilities) = window.timeline.shownRoomCapabilities, case .known = capabilities.powerReading
            else {
                return false
            }
            if case .joined = window.conversation {
                return true
            }
            return false
        }
    }

    /// Why `entry` may be shown disabled in a joined conversation with its rows read: one of 3.29's temporary states, or
    /// a responder another package owes (3.29.10); nil when no such reason holds.
    static func temporaryReason(of entry: MenuSweep.Entry) -> String? {
        if let owed = MenuReachabilityTests.owedResponders[entry.item.title] {
            return owed
        }
        return temporaryReason(ofTitle: entry.item.title)
    }

    /// The temporary state a title may be disabled in here: nothing back or ahead in the history, no call, no favourite
    /// or conversation after them, no own message, nothing unread to jump to, Jump to Date… until its responder comes.
    static func temporaryReason(ofTitle title: String) -> String? {
        let reasons: [String: String] = [
            L10n.menuBack(): "nothing back in the history", L10n.menuForward(): "nothing ahead in the history",
            L10n.menuCallWindow(): "no call", L10n.menuFirstUnpinned(): "no favourites",
            L10n.menuEditLastMessage(): "no own message", L10n.menuJumpToFirstUnread(): "nothing unread",
            L10n.menuJumpToDate(): "its responder is W14.5's", L10n.menuPreviousConversation(): "the first conversation",
            L10n.menuNextConversation(): "the last conversation",
            L10n.menuNextUnread(): "nothing unread", L10n.menuPreviousUnread(): "nothing unread",
            L10n.menuJumpToLatest(): "at the latest", L10n.menuActualSize(): "at the standard size",
        ]
        return reasons[title]
    }

    /// The enabled Fabric items of `entries`, by path.
    static func enabledFabricItems(_ entries: [MenuSweep.Entry]) -> Set<String> {
        Set(entries.filter { !$0.hidden && $0.enabled && $0.action?.routing == .registered }.map(\.path))
    }

    /// The menu-bar menu `entry` is in.
    static func menu(of entry: MenuSweep.Entry) -> String {
        entry.path.components(separatedBy: " › ").first ?? ""
    }

    /// The stray separators of every menu-bar menu (after its update), the header's ⋯ menu and the first message row's
    /// menu, each named with `state`.
    static func strays(of open: OpenWindow, state: String) -> [String] {
        _ = MenuSweep(window: open.window).entries(from: open.window.window?.firstResponder)
        var found: [String] = []
        for top in open.window.menuBar.menu.items {
            if let menu = top.submenu {
                found += strays(in: menu, path: "\(state): \(menu.title)")
            }
        }
        if let header = open.window.headerMenu() {
            found += strays(in: header, path: "\(state): header menu")
        }
        let timeline = open.window.timeline
        if let row = timeline.displayed.first(where: { if case .message = $0.content { true } else { false } }), let menu = timeline.messageMenu(of: row.id) {
            menu.delegate?.menuNeedsUpdate?(menu)
            found += strays(in: menu, path: "\(state): message menu")
        }
        return found
    }

    /// The separators of `menu` and its submenus that show first, last or next to another shown separator.
    static func strays(in menu: NSMenu, path: String) -> [String] {
        let shown = menu.items.filter { !$0.isHidden }
        var found: [String] = []
        for (index, item) in shown.enumerated() where item.isSeparatorItem {
            if index == 0 || index == shown.count - 1 || shown[index - 1].isSeparatorItem {
                found.append("\(path): a separator at \(index) of \(shown.map { $0.isSeparatorItem ? "—" : $0.title })")
            }
        }
        for item in shown {
            if let submenu = item.submenu {
                found += strays(in: submenu, path: "\(path) › \(item.title)")
            }
        }
        return found
    }
}
