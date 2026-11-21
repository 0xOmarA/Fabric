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
    /// the window's; the sweep finds each item's target that way. The same holds on the sign-in page while its form leads
    /// back somewhere: with a sheet up over it (Help › Export Logs… puts one there), Conversation › Back ⌘[, which the
    /// page's container answers before the window's router, is disabled and goes nowhere, and every other window item
    /// is disabled too; once the sheet ends, Back is enabled again.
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
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signedOut = try #require(composition.window)
        let signInWindow = try #require(signedOut.window)
        let page = try #require(signedOut.signInPage as? SignInContainer)
        let (form, field) = Self.formWithAField()
        let backs = BackCount()
        page.show(form, back: { backs.count += 1 })
        signInWindow.makeFirstResponder(field)
        let signInBefore = MenuSweep(window: signedOut).entries(from: signInWindow.firstResponder)
        let exportSheet = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        scene.sheets.begin(exportSheet, on: signInWindow)
        let signInUnder = MenuSweep(window: signedOut, sheet: exportSheet).entries(from: signInWindow.firstResponder)
        let backUnder = try #require(signInUnder.first { $0.action == .goBack })
        if let target = backUnder.target, backUnder.enabled {
            NSApplication.shared.sendAction(FabricMenuAction.goBack.selector, to: target, from: backUnder.item)
        }
        let backsUnder = backs.count
        scene.sheets.endSheet(exportSheet, returnCode: .cancel)
        let signInAfter = MenuSweep(window: signedOut).entries(from: signInWindow.firstResponder)
        _ = await scene.quit(composition, run: run)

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
        #expect(signInBefore.first { $0.action == .goBack }?.enabled == true)
        #expect(backUnder.target is SignInContainer && !backUnder.enabled, "\(backUnder)")
        #expect(backsUnder == 0)
        let signInAppWide = Set(signInUnder.filter { $0.action.map(FabricMenuAction.appWide.contains) == true }.map(\.path))
        let signInEnabledUnder = Self.enabledFabricItems(signInUnder)
        #expect(signInEnabledUnder.isSubset(of: signInAppWide), "\(signInEnabledUnder.subtracting(signInAppWide).sorted())")
        #expect(signInAfter.first { $0.action == .goBack }?.enabled == true)
    }

    /// `hideDetailsStaysEnabledUnderTheDetailsSheet` (3.29.2, 3.13.1): with the shown room's details sheet attached to
    /// the window, as AppKit attaches it on screen, View › Hide Details ⌥⌘I is the one File, View or Conversation item
    /// still enabled, its target found as AppKit finds it from the sheet; chosen, it closes the details.
    @Test func hideDetailsStaysEnabledUnderTheDetailsSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = try #require(open.window.window)
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.headerFacts != nil }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheetWindow)
        open.scene.sheets.begin(sheet, on: window)

        // Act
        let under = MenuSweep(window: open.window, sheet: sheet).entries(from: window.firstResponder)
        let hide = try #require(under.first { $0.action == .toggleDetails })
        let target = try #require(hide.target)
        NSApplication.shared.sendAction(FabricMenuAction.toggleDetails.selector, to: target, from: hide.item)
        let form = open.window.details.form
        await open.close()

        // Assert
        let windowItems = under.filter { entry in
            !entry.hidden && entry.action?.routing == .registered && ["File", "View", "Conversation"].contains(Self.menu(of: entry))
        }
        #expect(windowItems.count > 20)
        #expect(windowItems.filter(\.enabled).map(\.path) == ["View › \(L10n.menuHideDetails())"], "\(windowItems.filter(\.enabled))")
        #expect(target is FabricMenuRouter)
        #expect(form == DetailsForm.none)
    }

    /// `lockedAccountMenusNameNoConversation` (3.20.6, 3.29.3): with two favourites and the one-to-one conversation with
    /// Alice shown, the Go to Favourite items are titled with the favourites and Verify Alice… is offered. Once the
    /// account is locked, whose page draws no row and no name, no item of the menu bar is titled with a favourite or names
    /// Alice, though the list keeps its rows under the page: Go to Favourite holds no conversation and Verify… is not
    /// offered.
    @Test func lockedAccountMenusNameNoConversation() async throws {
        // Arrange
        let direct = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"\#(AppScene.alice.rawValue)":["\#(direct.rawValue)"]}"#, in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: direct, of: account.key)
            for index in 1...2 {
                try await scene.tag(try RoomId("!room\(index):fabric.test"), ["m.favourite"], in: account.key)
            }
        }
        try await open.show(direct)
        await open.scene.settle { open.window.favouriteRows.count == 2 && open.window.verifiablePerson != nil }
        let window = try #require(open.window.window)
        let before = MenuSweep(window: open.window).entries(from: window.firstResponder).filter { !$0.hidden }
        let favourites = before.filter { $0.action == .goToPinned }.map(\.item.title)

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: open.scene.transport)
        await open.scene.settle { open.window.lockedSlots.state == LockedAccountState.locked }
        let under = MenuSweep(window: open.window).entries(from: window.firstResponder).filter { !$0.hidden }
        let rowsUnderThePage = open.window.favouriteRows.count
        await open.close()

        // Assert
        #expect(favourites.count == 2 && !favourites.contains { $0.isEmpty }, "\(favourites)")
        #expect(before.contains { $0.action == .verifyPerson && $0.item.title.contains("Alice") })
        #expect(rowsUnderThePage == 2)
        let named = under.filter { entry in favourites.contains(entry.item.title) || entry.item.title.contains("Alice") }.map(\.path)
        #expect(named.isEmpty, "\(named)")
        #expect(!under.contains { $0.action == .goToPinned || $0.action == .verifyPerson })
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

    /// `keyOfAHiddenItemBeepsOrExplains` (3.29.5) past its first case: assigned keys for Reply over a held conversation
    /// and React in a room where reactions are forbidden, ⇧⌘T on a server below v1.6, and ⌥⌘M over a held conversation
    /// each beep and send nothing. Where Reply is shown and enabled its key is left to the menu.
    /// "Nothing sent" is read against the store once sign-in's own work (the identity gate's confirmation, the key
    /// upload, the backup version's read) has ended or parked, so only what the keys start can differ.
    @Test func keysOfHiddenItemsBeepAndSendNothing() async throws {
        // Arrange
        let announcements = SceneState(
            type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events_default":50,"events":{}}"#)
        let open = try await OpenWindow.launch(rooms: 3, messages: 1, state: [2: [announcements]]) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        let window = try #require(open.window.window)
        let reply = try #require(ConversationMenuTests.key("r", [.command, .option], in: window))
        let react = try #require(ConversationMenuTests.key("t", [.command, .option], in: window))
        let jump = try #require(ConversationMenuTests.key("t", [.command, .shift], in: window))
        let alerts = try #require(ConversationMenuTests.key("m", [.command, .option], in: window))
        await open.waitUntilOwned()
        let settled = await open.scene.rest()
        try await open.showRoomWithRows(open.rooms[0])
        open.selectFirstMessage()
        let conversation = try #require(open.window.menuBar.menu(.conversation))
        let replyItem = try #require(conversation.items.first { $0.action == FabricMenuAction.reply.selector })
        let reactItem = try #require(conversation.items.first { $0.action == FabricMenuAction.tapback.selector })
        replyItem.keyEquivalent = "r"
        replyItem.keyEquivalentModifierMask = [.command, .option]
        reactItem.keyEquivalent = "t"
        reactItem.keyEquivalentModifierMask = [.command, .option]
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
        #expect(settled == .resting)
        #expect(after == before)
    }

    /// `keyOfAHiddenItemBeepsOrExplains` where another responder answers the item before the router (3.29.5): on the
    /// sign-in page the page's container answers Conversation › Back ⌘[. While its form leads back somewhere, ⌘[ is left
    /// to the menu, whose item reaches the container, enabled, and goes back, with no beep; on a form with nowhere to go
    /// back to it beeps and goes nowhere.
    @Test func keyOfAnItemAnotherResponderAnswersFollowsThatResponder() async throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let controller = try #require(composition.window)
        let window = try #require(controller.window)
        let page = try #require(controller.signInPage as? SignInContainer)
        let (form, field) = Self.formWithAField()
        let backs = BackCount()
        page.show(form, back: { backs.count += 1 })
        window.makeFirstResponder(field)
        let back = try #require(ConversationMenuTests.key("[", [.command], in: window))

        // Act
        let withAWayBack = controller.answerHiddenKey(back)
        let item = try #require(MenuSweep(window: controller).entries(from: window.firstResponder).first { $0.action == .goBack })
        if let target = item.target {
            NSApplication.shared.sendAction(FabricMenuAction.goBack.selector, to: target, from: item.item)
        }
        let beepsWithAWayBack = scene.sounds.played
        page.show(form, back: nil)
        window.makeFirstResponder(field)
        let withNoWayBack = controller.answerHiddenKey(back)
        let beeps = scene.sounds.played
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(withAWayBack == .notHandled)
        #expect(item.target is SignInContainer && item.enabled, "\(item)")
        #expect(backs.count == 1)
        #expect(beepsWithAWayBack.isEmpty)
        #expect(withNoWayBack == .handled)
        #expect(beeps == [.beep])
    }

    /// `everySurfaceOffersOnlyWhatTheServerAndRoomSupport` (CR-W14-15, owner decision 15), in process: the menu bar, the
    /// header's ⋯ menu and the first message's menu, read against three servers (an older one advertising r0.6.1 and
    /// v1.1 whose `/capabilities` answer was never read; an older one as the fault proxy's `older-server` profile shows
    /// it, v1.1 alone with only the capabilities v1.1 defined; a full one advertising v1.12) over rooms of versions 1, 7,
    /// 8, 10 and 12, each also with the user holding no power (from version 12 the creator holds power above every level
    /// and may not be listed in `users`, so there the power levels list no one).
    /// The server's facts: Jump to Date… (v1.6) is hidden in every room of the first two servers, never shown disabled,
    /// and the full server shows it, Hide Alerts and the tag items in every room. The room's facts: where the user may
    /// send, the menu bar shows Reply, Reply in Thread, Add Reaction…, Edit Last Message and the call items, and the
    /// message's menu Reply, Reply in Thread and Add Reaction…, on every server; for the member without power each of
    /// them is hidden from both menus. Every item a surface shows disabled is so for one of 3.29's temporary states (the
    /// composer's formatting items, disabled while no text field has focus, are the focused text's and not swept here).
    /// Here the server's facts are recorded in the store as a refresh records them; the pass through the proxy, where the
    /// runtime reads tuwunel's `/versions` and `/capabilities` as it is, under `spec-minimum` and under `older-server` and
    /// the menus gate on what it recorded, is `ServerSupportCapabilityTests`; the five room versions and the member
    /// without power are swept here.
    @Test func everySurfaceOffersOnlyWhatTheServerAndRoomSupport() async throws {
        // Arrange
        let versions = ["1", "7", "8", "10", "12"]
        let servers: [(name: String, versions: [String], capabilities: String?)] = [
            ("older, capabilities unread", ["r0.6.1", "v1.1"], nil),
            ("older server", ["v1.1"], #"{"capabilities":{"m.change_password":{"enabled":true},"m.room_versions":{"default":"10","available":{"10":"stable"}}}}"#),
            ("full", (1...12).map { "v1.\($0)" }, #"{"capabilities":{"m.change_password":{"enabled":true},"m.set_displayname":{"enabled":true}}}"#),
        ]
        let messageActions = Set(MessageMenu.groups(of: [.react, .reply, .replyInThread, .edit, .copy, .copyLink, .forward, .pin, .unpin, .viewSource, .delete]).joined().map(\.title))
        var findings: [String] = []
        var readings: [String: SurfaceReading] = [:]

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
                if let header = window.headerMenu() {
                    for item in header.items where !item.isHidden && !item.isSeparatorItem && !window.router.validateMenuItem(item)
                        && Self.temporaryReason(ofTitle: item.title) == nil
                    {
                        findings.append("\(label): the header menu's \(item.title) is shown disabled")
                    }
                }
                let timeline = window.timeline
                let row = timeline.displayed.first { if case .message = $0.content { true } else { false } }
                let message = row.flatMap { timeline.messageMenu(of: $0.id) }
                if let message {
                    message.delegate?.menuNeedsUpdate?(message)
                }
                let messageItems = (message?.items ?? []).filter { !$0.isHidden && messageActions.contains($0.title) }
                for item in messageItems where !(item.isEnabled && (item.target.map { MenuSweep.enables($0, item) } ?? true)) {
                    findings.append("\(label): the message menu's \(item.title) is shown disabled")
                }
                readings[label] = SurfaceReading(menuBar: Set(entries.compactMap(\.action)), message: Set(messageItems.map(\.title)), hasMessageMenu: message != nil)
            }
            await open.close()
        }

        // Assert
        #expect(findings.isEmpty, "\(findings)")
        #expect(readings.count == 30)
        let fullServerItems: Set<FabricMenuAction> = [.jumpToDate, .toggleAlerts, .togglePin, .toggleLowPriority]
        let roomItems: Set<FabricMenuAction> = [.reply, .replyInThread, .tapback, .editLastMessage, .startVoiceCall, .startVideoCall, .shareMyScreen]
        let messageRoomItems = Set(MessageMenu.groups(of: [.react, .reply, .replyInThread]).joined().map(\.title))
        #expect(messageRoomItems.count == 3)
        for (label, reading) in readings.sorted(by: { $0.key < $1.key }) {
            #expect(reading.hasMessageMenu, "\(label): no message menu")
            if label.hasPrefix("full") {
                #expect(fullServerItems.isSubset(of: reading.menuBar), "\(label): \(fullServerItems.subtracting(reading.menuBar))")
            } else {
                #expect(!reading.menuBar.contains(.jumpToDate), "\(label): Jump to Date… is shown")
            }
            if label.hasSuffix("without power") {
                #expect(reading.menuBar.isDisjoint(with: roomItems), "\(label): \(reading.menuBar.intersection(roomItems))")
                #expect(reading.message.isDisjoint(with: messageRoomItems), "\(label): \(reading.message.intersection(messageRoomItems))")
            } else {
                #expect(roomItems.isSubset(of: reading.menuBar), "\(label): \(roomItems.subtracting(reading.menuBar))")
                #expect(messageRoomItems.isSubset(of: reading.message), "\(label): \(messageRoomItems.subtracting(reading.message))")
            }
        }
    }

    /// Shows the joined `room` and waits until the window's facts, the transcript's rows, the room's power rules and who a
    /// call there would go to are all of that room, so nothing read for the room shown before it answers for it. The call
    /// items read the last one (`canPerformCall`), which the window reads after the room opens: a sweep before it lands
    /// reads them disabled for that moment (found under load, older server, a version 7 room).
    static func showJoined(_ room: RoomId, in open: OpenWindow) async {
        await open.openRoom(room)
        let window = open.window
        let session = open.session
        await open.scene.settle {
            guard window.shownFacts?.room == room, window.timeline.model?.key.room == room, !window.timeline.displayed.isEmpty,
                case .read(let capabilities) = window.timeline.shownRoomCapabilities, case .known = capabilities.powerReading,
                case .known(room, _) = session.callPeer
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
    /// one of the two controls open until their branches land (`MenuReachabilityTests.openUntilTheirBranchesLand`); nil
    /// when no such reason holds.
    static func temporaryReason(of entry: MenuSweep.Entry) -> String? {
        if let open = MenuReachabilityTests.openUntilTheirBranchesLand[entry.item.title] {
            return open
        }
        return temporaryReason(ofTitle: entry.item.title)
    }

    /// The temporary state a title may be disabled in here: nothing back or ahead in the history, no call, no favourite
    /// or conversation after them, no own message, nothing unread to jump to, Jump to Date… until its responder comes.
    static func temporaryReason(ofTitle title: String) -> String? {
        let reasons: [String: String] = [
            L10n.menuBack(): "nothing back in the history", L10n.menuForward(): "nothing ahead in the history",
            L10n.menuCallWindow(): "no call", L10n.menuAnswerCall(): "no call ringing", L10n.menuDeclineCall(): "no call ringing",
            L10n.menuFirstUnpinned(): "no favourites",
            L10n.menuEditLastMessage(): "no own message", L10n.menuJumpToFirstUnread(): "nothing unread",
            L10n.menuJumpToDate(): "its responder is W14.5's", L10n.menuPreviousConversation(): "the first conversation",
            L10n.menuNextConversation(): "the last conversation",
            L10n.menuNextUnread(): "nothing unread", L10n.menuPreviousUnread(): "nothing unread",
            L10n.menuJumpToLatest(): "at the latest", L10n.menuActualSize(): "at the standard size",
        ]
        return reasons[title]
    }

    /// A sign-in form holding one text field, and that field, for the sign-in page's container to show.
    static func formWithAField() -> (NSViewController, NSTextField) {
        let form = NSViewController()
        form.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        form.view.addSubview(field)
        return (form, field)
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

/// What `everySurfaceOffersOnlyWhatTheServerAndRoomSupport` read in one room: the Fabric actions the menu bar shows, the
/// titles of the first message's menu items and whether that message had a menu.
private struct SurfaceReading {
    /// The menu bar's shown Fabric actions.
    let menuBar: Set<FabricMenuAction>
    /// The message menu's shown action titles.
    let message: Set<String>
    /// Whether the first message had a menu.
    let hasMessageMenu: Bool
}

/// How many times a sign-in form's way back was taken.
@MainActor
private final class BackCount {
    /// The count.
    var count = 0
}
