import AppKit
import FabricComponents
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

/// Keyboard focus through the production window (DESIGN.md 3.0, 3.3.6, 3.29.8): F6 and ⇧F6 move between the rail, the
/// list, the conversation card, the right card and the composer, passing over a region that is not drawn; Tab and ⇧Tab
/// walk one closed key-view loop through the regions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowFocusOrderTests {
    /// Region commands reach the account tile, list, sidebar divider, transcript, right card and composer.
    /// The backward command reverses the order and a closed right card is skipped.
    @Test func focusShortcutsCycleTheVisibleRegions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.members)
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let rightCardOpen = open.window.split.isRightCardShown
        window.makeFirstResponder(composer)

        // Act
        let forward = try Self.press(.forward, times: 6, in: window, reading: open.window)
        let backward = try Self.press(.backward, times: 6, in: window, reading: open.window)
        let railFocus = try Self.press(.forward, times: 1, in: window, reading: open.window)
        let railResponder = window.firstResponder
        let listFocus = try Self.press(.forward, times: 1, in: window, reading: open.window)
        let listResponder = window.firstResponder
        let listOwner = open.window.focus.current
        open.window.split.showRightCard(false)
        window.makeFirstResponder(composer)
        let withoutRightCard = try Self.press(.forward, times: 5, in: window, reading: open.window)
        await open.close()

        // Assert
        #expect(rightCardOpen)
        #expect(forward == [.rail, .list, .sidebarDivider, .conversation, .rightCard, .composer])
        #expect(backward == [.rightCard, .conversation, .sidebarDivider, .list, .rail, .composer])
        #expect(railFocus == [.rail])
        #expect(railResponder === open.window.shell.rail.accountTile)
        #expect(listFocus == [.list])
        #expect(listResponder === open.session.list.table)
        #expect(listOwner == .roomList)
        #expect(withoutRightCard == [.rail, .list, .sidebarDivider, .conversation, .composer])
    }

    /// With Mentions in the list pane's place, F6 from the rail lands on the Mentions list's own target, never on the
    /// Home list it replaced, and the window's region targets name that same view (C-229).
    @Test func f6LandsOnTheMentionsListWhenItReplacedHome() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.mentions)
        await open.scene.settle { open.window.mentionsList != nil }
        let window = try #require(open.window.window)
        let mentions = try #require(open.window.mentionsList)
        window.makeFirstResponder(open.window.shell.rail.accountTile)

        // Act
        let regions = try Self.press(.forward, times: 1, in: window, reading: open.window)
        let responder = window.firstResponder
        let target = open.window.regionTargets()[.list]
        await open.close()

        // Assert
        #expect(regions == [.list])
        #expect(responder === mentions.keyboardTarget)
        #expect(target === mentions.keyboardTarget)
        #expect(responder !== open.session.list.table)
    }

    /// With no conversation shown, F6 from the list passes over the conversation card and the composer, which draw no
    /// transcript or field, and comes back to the list through the rail.
    @Test func f6PassesOverRegionsThatAreNotDrawn() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.commandsSettled()
        open.session.showNoRoom()
        let window = try #require(open.window.window)
        window.makeFirstResponder(open.session.list.table)

        // Act
        let visited = try Self.press(.forward, times: 3, in: window, reading: open.window, functionKey: true)
        await open.close()

        // Assert
        #expect(visited == [.sidebarDivider, .rail, .list])
    }

    /// While an input method has marked text in the composer, F6 and ⇧F6 are the input method's (the Japanese one
    /// converts to hiragana with F6), so focus stays in the composer and the composition stays as it is (3.29.8, C103);
    /// once the composition is committed, F6 moves focus again. No input method runs in a test process, so the two keys
    /// reach AppKit's key bindings, whose `noop:` no responder takes: AppKit's beep for each, which the beep guard
    /// records instead of playing, as the Mac beeps when an input method leaves F6 alone.
    @Test func f6LeavesAComposingComposerAlone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        composer.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        let ((forward, backward), beeps) = try AppKitBeeps.expecting {
            (try Self.press(.forward, times: 1, in: window, reading: open.window, functionKey: true), try Self.press(.backward, times: 1, in: window, reading: open.window, functionKey: true))
        }
        let responder = window.firstResponder
        let marked = composer.hasMarkedText() ? composer.markedRange() : nil
        let text = composer.string
        composer.unmarkText()
        let committed = try Self.press(.forward, times: 1, in: window, reading: open.window, functionKey: false)
        await open.close()

        // Assert
        #expect(forward == [.composer])
        #expect(backward == [.composer])
        #expect(beeps == Array(repeating: "AppKit beeped: a noop: command nobody handled at FabricAppRole.MainWindowController, the end of the responder chain", count: 2))
        #expect(responder === composer)
        #expect(marked == NSRange(location: 0, length: 4))
        #expect(text == "にほんご")
        #expect(committed == [.rail])
    }

    /// With Keyboard Navigation off, the key-view loop is closed and in reading order: from the stop after the composer,
    /// Tab walks the toolbar's search field, the list (its header's scope button, then its rows), the transcript and the
    /// composer again; ⇧Tab from the composer walks it back. Tab typed in the composer stays there, as Slack's message box
    /// keeps it (A140: the rest of a sentence went into search); ⇧Tab is the way out. Neither walk stops at the scope
    /// button, a custom control that passes Tab on, nor at any button, which take focus only with Keyboard Navigation on:
    /// the setting is the window's (`ShellWindow.keyboardNavigation`), so the walk is the same on every Mac. Each Tab is a
    /// key-down sent to the window, so each view answers it as it does for the person: a table selects the next key view,
    /// the toolbar's search field ends its editing.
    @Test func tabWalksAClosedLoopThroughTheRegions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { false }
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let tab = try #require(Self.tab(backward: false, in: window))
        let backtab = try #require(Self.tab(backward: true, in: window))

        // Act
        window.sendEvent(tab)
        let tabInTheComposer = window.firstResponder
        window.selectKeyView(following: composer)
        var responders: [String] = [window.firstResponder.map { "\(type(of: $0))" } ?? "none"]
        let forward = [open.window.focusedRegion] + Self.walk(in: window, from: composer, reading: open.window) { window in
            window.sendEvent(tab)
            responders.append(window.firstResponder.map { "\(type(of: $0))" } ?? "none")
        }
        window.makeFirstResponder(composer)
        var backResponders: [String] = []
        let backward = Self.walk(in: window, from: composer, reading: open.window) { window in
            window.sendEvent(backtab)
            backResponders.append(window.firstResponder.map { "\(type(of: $0))" } ?? "none")
        }
        await open.close()

        // Assert
        #expect(tabInTheComposer === composer, "Tab in the composer moved the keyboard to \(String(describing: tabInTheComposer))")
        #expect(forward.last == .composer, "\(responders)")
        #expect(Self.regions(forward.dropLast()) == [nil, .list, .conversation], "\(responders)")
        #expect(backward.last == .composer, "\(backResponders)")
        #expect(Self.regions(forward.dropLast()) == Array(Self.regions(backward.dropLast()).reversed()), "\(forward) \(backward)")
    }

    /// With Keyboard Navigation on, every control takes focus (3.0, 3.32.5): Tab from the stop after the composer stops at every
    /// enabled button the window draws (the rail's tiles, the toolbar band's Help, the list header's Filter and New
    /// Message, the conversation header's star, name, facepile, capsules and selected tab, the composer's own buttons) on
    /// its way round the loop back to the composer, and ⇧Tab walks the same stops in reverse. The header's tabs are one
    /// stop (3.7.3): Tab stops at the selected tab alone, and ← → reach the others. Turned off, the same window stops at
    /// none of them.
    @Test func tabWithKeyboardNavigationStopsAtEveryControl() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window as? ShellWindow)
        let content = try #require(window.contentView)
        let composer = try #require(open.window.pane.composer?.textView)
        let tab = try #require(Self.tab(backward: false, in: window))
        let backtab = try #require(Self.tab(backward: true, in: window))
        window.keyboardNavigation = { true }
        let buttons = Self.buttons(under: content) + Self.buttons(under: open.window.toolbar.band)

        // Act
        let forward = Self.stops(in: window, after: composer, sending: tab)
        let backward = Self.stops(in: window, from: composer, sending: backtab)
        window.keyboardNavigation = { false }
        let withoutNavigation = Self.stops(in: window, after: composer, sending: tab)
        await open.close()

        // Assert
        let header = open.window.header
        let shownTabs = header.tabs.filter { !$0.isHidden }
        let chosenTab = shownTabs.filter { ($0 as? HeaderTabButton)?.isChosenTab == true }
        let otherTabs = shownTabs.filter { tab in !chosenTab.contains { $0 === tab } }
        let named: [NSView] = [
            open.window.shell.rail.accountTile, open.window.toolbar.band.help, open.session.list.header.filter, open.session.list.header.newMessage,
            header.star, header.titleButton, header.facepileButton,
        ] + chosenTab
        #expect(forward.last === composer, "\(forward.map { type(of: $0) })")
        #expect(named.allSatisfy { view in forward.contains { $0 === view } }, "\(forward.map { type(of: $0) })")
        let missed = buttons.filter { button in !forward.contains { $0 === button } && !otherTabs.contains { $0 === button } }
        #expect(chosenTab.count == 1)
        #expect(shownTabs.count == 4, "\(shownTabs.map { $0.accessibilityLabel() ?? "" })")
        #expect(!otherTabs.isEmpty && otherTabs.count == shownTabs.count - 1, "\(shownTabs.count) tabs shown")
        #expect(otherTabs.allSatisfy { tab in !forward.contains { $0 === tab } })
        #expect(buttons.count > 20)
        #expect(missed.isEmpty, "\(missed.map { "\(type(of: $0)) \($0.toolTip ?? "")" })")
        #expect(
            forward.dropLast().map(ObjectIdentifier.init) == backward.dropLast().reversed().map(ObjectIdentifier.init),
            "\(forward.map { type(of: $0) }) vs \(backward.map { type(of: $0) })"
        )
        #expect(withoutNavigation.last === composer)
        #expect(withoutNavigation.allSatisfy { !($0 is NSButton) }, "\(withoutNavigation.map { type(of: $0) })")
    }

    /// With Keyboard Navigation on, F6 lands on each region's first stop (3.32.5): the rail's account tile, the list's
    /// Filter, the conversation header's star, the right card's header capsule and the composer's field. The right card
    /// takes focus as a focus owner, so Escape there closes the card and gives focus back to the composer it came from.
    @Test func f6WithKeyboardNavigationLandsOnEachRegionsFirstStop() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.members)
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let composer = try #require(open.window.pane.composer?.textView)
        let rightHeader = open.window.sideCard.slots.controller(in: .header)?.view ?? open.window.sideCard.header
        open.window.focus.focus(.mainComposer(open.rooms[0]))

        // Act
        var stops: [NSResponder?] = []
        for _ in 0..<6 {
            _ = try Self.press(.forward, times: 1, in: window, reading: open.window)
            stops.append(window.firstResponder)
        }
        let backToCard = try Self.press(.backward, times: 1, in: window, reading: open.window)
        let cardOwner = open.window.focus.current
        let cardStop = window.firstResponder
        let escape = try #require(Self.escape(in: window))
        window.sendEvent(escape)
        let closed = !open.window.split.isRightCardShown
        let afterEscape = window.firstResponder
        let ownerAfterEscape = open.window.focus.current
        await open.close()

        // Assert
        #expect(stops.count == 6)
        #expect((stops.first ?? nil) === open.window.shell.rail.accountTile)
        #expect((stops.dropFirst().first ?? nil) === open.session.list.header.filter)
        #expect((stops.dropFirst(2).first ?? nil) === open.window.shell.sidebarDivider)
        #expect((stops.dropFirst(3).first ?? nil) === open.window.header.star)
        let rightStop = stops.dropLast().last ?? nil
        #expect((rightStop as? NSView).map { $0 is KeyStopButton && $0.isDescendant(of: rightHeader) } == true)
        #expect((stops.last ?? nil) === composer)
        #expect(backToCard == [.rightCard])
        #expect(cardOwner == .rightCard)
        #expect(cardStop === rightStop)
        #expect(closed)
        #expect(afterEscape === composer)
        #expect(ownerAfterEscape == .mainComposer(open.rooms[0]))
    }

    /// The thread card in the right card (3.32.5, 3.3.6): ⇧F6 from the conversation's composer lands on the thread's
    /// transcript with Keyboard Navigation off and on a button of the thread's header with it on, the card taking focus
    /// as the right card's owner. Escape there closes the thread as the card's own close does (the card hidden, its
    /// header out of the slot, its transcript and composer let go of the thread, the conversation's transcript no longer
    /// marking the thread's root) and gives focus back to the composer it came from, which is the window's focus owner
    /// again.
    @Test(arguments: [false, true])
    func escapeInTheThreadCardClosesItAndReturnsFocusToItsOwner(keyboardNavigation: Bool) async throws {
        // Arrange
        let open = try await ThreadCardEntryCompositionTests.launch(reply: ThreadCardEntryCompositionTests.textReply)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) }
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { keyboardNavigation }
        let composer = try #require(open.window.pane.composer?.textView)
        let threadHeader = open.window.threadCard.headerSlot.view
        let threadTranscript = open.window.threadCard.timeline.table
        open.window.focus.focus(.mainComposer(open.rooms[0]))
        let escape = try #require(Self.escape(in: window))

        // Act
        let regions = try Self.press(.backward, times: 1, in: window, reading: open.window)
        let cardStop = window.firstResponder
        let cardOwner = open.window.focus.current
        threadTranscript.deselectAll(nil)
        window.sendEvent(escape)
        let gone = ThreadCardCompositionTests.cardIsGone(open)
        let rootMarked = open.window.timeline.openThreadRoot
        let afterEscape = window.firstResponder
        let ownerAfterEscape = open.window.focus.current
        await open.close()

        // Assert
        #expect(regions == [.rightCard])
        if keyboardNavigation {
            #expect((cardStop as? NSView).map { $0 is KeyStopButton && $0.isDescendant(of: threadHeader) } == true, "\(String(describing: cardStop))")
        } else {
            #expect(cardStop === threadTranscript, "\(String(describing: cardStop))")
        }
        #expect(cardOwner == .rightCard)
        #expect(gone)
        #expect(rootMarked == nil)
        #expect(afterEscape === composer, "\(String(describing: afterEscape))")
        #expect(ownerAfterEscape == .mainComposer(open.rooms[0]))
    }

    /// The profile panel in the right card (3.13.3, 3.32.5, 3.3.6): with Keyboard Navigation on, the panel header's close
    /// and back buttons are stops of the key-view loop (and with it off they are not), and ⇧F6 from the one-to-one
    /// conversation's composer lands on the close, the card taking focus as the right card's owner. Escape there ends the
    /// panel as its close does: the details close (no panel, the header slot empty, the card hidden), focus returns to the
    /// composer it came from, View › Show Details is titled so again, and one ⌥⌘I opens the panel anew.
    @Test func escapeInTheProfilePanelClosesItsDetailsAndReturnsFocusToItsOwner() async throws {
        // Arrange
        let direct = DetailsActionsCompositionTests.direct
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        try await open.show(direct)
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = try #require(open.window.details.panel)
        let composer = try #require(open.window.pane.composer?.textView)
        let view = try #require(open.window.menuBar.menu(.view))
        let detailsItem = try #require(view.items.first { $0.action == FabricMenuAction.toggleDetails.selector })
        panel.header.back.isHidden = false
        let stopsWithNavigation = [panel.header.back.canBecomeKeyView, panel.header.close.canBecomeKeyView]
        window.keyboardNavigation = { false }
        let stopsWithoutNavigation = [panel.header.back.canBecomeKeyView, panel.header.close.canBecomeKeyView]
        window.keyboardNavigation = { true }
        panel.header.back.isHidden = true
        open.window.focus.focus(.mainComposer(direct))
        let escape = try #require(Self.escape(in: window))

        // Act
        let regions = try Self.press(.backward, times: 1, in: window, reading: open.window)
        let cardStop = window.firstResponder
        let cardOwner = open.window.focus.current
        window.sendEvent(escape)
        let closed = (
            form: open.window.details.form, panel: open.window.details.panel, slot: open.window.sideCard.slots.controller(in: .header),
            card: open.window.split.isRightCardShown
        )
        let afterEscape = window.firstResponder
        let ownerAfterEscape = open.window.focus.current
        view.delegate?.menuNeedsUpdate?(view)
        let title = detailsItem.title
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let reopened = (form: open.window.details.form, card: open.window.split.isRightCardShown)
        await open.close()

        // Assert
        #expect(stopsWithNavigation == [true, true])
        #expect(stopsWithoutNavigation == [false, false])
        #expect(regions == [.rightCard])
        #expect(cardStop === panel.header.close, "\(String(describing: cardStop))")
        #expect(cardOwner == .rightCard)
        #expect(closed.form == DetailsForm.none)
        #expect(closed.panel == nil)
        #expect(closed.slot == nil)
        #expect(!closed.card)
        #expect(afterEscape === composer, "\(String(describing: afterEscape))")
        #expect(ownerAfterEscape == .mainComposer(direct))
        #expect(title == L10n.menuShowDetails())
        #expect(reopened.form == .panel)
        #expect(reopened.card)
    }

    /// F6 passes over every region the window does not draw (3.0's list): with the list pane collapsed it goes rail,
    /// conversation, composer; over an invite, whose standing bar replaces the composer, F6 from the list goes conversation,
    /// rail, list with no composer to reach; under a locked account's page only the rail
    /// is left, its account tile still working; on the sign-in page no region is drawn, so F6 is left to the page and
    /// focus stays where it was.
    @Test func f6PassesOverTheRegionsAStateHides() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2) { scene, account in
            try await scene.invite(to: try RoomId("!invite:fabric.test"), name: "Invite", in: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { false }
        let composer = try #require(open.window.pane.composer?.textView)

        // Act
        open.window.perform(.toggleSidebar)
        window.makeFirstResponder(composer)
        let collapsed = try Self.press(.forward, times: 3, in: window, reading: open.window)
        open.window.perform(.toggleSidebar)
        try await open.show(try RoomId("!invite:fabric.test"), expecting: .invited)
        await open.scene.settle { open.window.pane.standing != .composer && !open.window.paneCurtainShows }
        window.makeFirstResponder(open.session.list.table)
        let invite = try Self.press(.forward, times: 4, in: window, reading: open.window)
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: open.scene.transport)
        await open.scene.settle { open.window.lockedSlots.state == LockedAccountState.locked }
        let locked = try Self.press(.forward, times: 2, in: window, reading: open.window)
        await open.close()

        // Assert
        #expect(collapsed == [.rail, .conversation, .composer])
        #expect(invite == [.sidebarDivider, .conversation, .rail, .list])
        #expect(locked == [.rail, .rail])
    }

    /// On the sign-in page, which covers the window, no region is drawn: F6 moves nothing and is left to the page.
    @Test func f6OnTheSignInPageMovesNothing() async throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let controller = try #require(composition.window)
        let window = try #require(controller.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let page = try #require(controller.signInPage)
        let before = window.firstResponder

        // Act
        let answer = controller.cycleRegions(.forward)
        let backward = controller.cycleRegions(.backward)
        let targets = controller.regionTargets()
        let after = window.firstResponder
        let region = controller.focusedRegion
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(page.view.isHiddenOrHasHiddenAncestor == false)
        #expect(answer == .notHandled)
        #expect(backward == .notHandled)
        #expect(targets.isEmpty, "\(Array(targets.keys))")
        #expect(after === before)
        #expect(region == nil)
    }

    /// The keys of 3.29.8 that are not menu items, on the production window: in the list ↓ moves to the next
    /// conversation and opens it with focus kept in the list, ← collapses the selected row's section and → expands it,
    /// ↑ reaches the section's header, where Return collapses and expands the section; in the transcript ↓ moves the
    /// selection, Escape clears it, and Return on a thread root opens its thread in the thread card.
    @Test func listAndTranscriptKeysActOnTheProductionWindow() async throws {
        // Arrange
        let open = try await ThreadCardEntryCompositionTests.launch(reply: ThreadCardEntryCompositionTests.textReply)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let list = open.session.list
        let down = try #require(Self.key(.downArrow, in: window))
        let up = try #require(Self.key(.upArrow, in: window))
        let left = try #require(Self.key(.leftArrow, in: window))
        let right = try #require(Self.key(.rightArrow, in: window))
        let enter = try #require(Self.key(.carriageReturn, in: window))
        let escape = try #require(Self.escape(in: window))
        open.window.focus.focus(.roomList)
        let first = try #require(list.rows.firstIndex { $0.item?.id == open.rooms[0] })
        list.table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }

        // Act
        window.sendEvent(down)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let listFocusAfterDown = window.firstResponder === list.table
        let section = try #require(Self.section(of: list.table.selectedRow, in: list))
        window.sendEvent(left)
        let collapsedAfterLeft = list.collapsed.contains(section)
        window.sendEvent(right)
        let collapsedAfterRight = list.collapsed.contains(section)
        let headerAbove = list.rows[..<list.table.selectedRow].filter { if case .header = $0 { true } else { false } }.count
        for _ in 0..<(list.table.selectedRow - first + 1) {
            window.sendEvent(up)
        }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        window.sendEvent(enter)
        let collapsedAfterReturn = list.collapsed.contains(section)
        window.sendEvent(enter)
        let expandedAfterReturn = !list.collapsed.contains(section)
        let listFocusAfterReturn = window.firstResponder === list.table
        await open.scene.settle {
            open.window.timeline.displayed.contains { $0.id == .item(.event(ThreadCardEntryCompositionTests.root)) } && !open.window.paneCurtainShows
        }
        let timeline = open.window.timeline
        let root = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(ThreadCardEntryCompositionTests.root)) })
        open.window.focus.focus(.timeline(open.rooms[0]))
        timeline.table.selectRowIndexes(IndexSet(integer: max(root - 1, 0)), byExtendingSelection: false)
        let beforeDown = timeline.table.selectedRow
        window.sendEvent(down)
        let afterDown = timeline.table.selectedRow
        timeline.table.selectRowIndexes(IndexSet(integer: root), byExtendingSelection: false)
        window.sendEvent(escape)
        let afterEscape = timeline.table.selectedRow
        timeline.table.selectRowIndexes(IndexSet(integer: root), byExtendingSelection: false)
        await open.scene.settled { window.sendEvent(enter) }
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) }
        let threadOpened = ThreadCardCompositionTests.cardIsOpen(open)
        await open.close()

        // Assert
        #expect(listFocusAfterDown)
        #expect(collapsedAfterLeft)
        #expect(!collapsedAfterRight)
        #expect(headerAbove >= 1)
        #expect(collapsedAfterReturn)
        #expect(expandedAfterReturn)
        #expect(listFocusAfterReturn)
        #expect(beforeDown >= 0 && afterDown == beforeDown + 1, "\(beforeDown) \(afterDown)")
        #expect(afterEscape == -1)
        #expect(threadOpened)
    }

    /// Space on a selected media message opens it in its viewer, as a double click does (3.8.5); Space on a text
    /// message types into the composer instead.
    @Test func spaceOnASelectedMediaMessageOpensIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [MediaCompositionTests.image("$beach:fabric.test", media: "beach")])
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/media/download/fabric.test/beach", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let timeline = open.window.timeline
        let media = try #require(timeline.displayed.firstIndex { if case .media = $0.content { true } else { false } })
        let space = try #require(Self.character(" ", in: window))
        open.window.focus.focus(.timeline(open.rooms[0]))

        // Act
        timeline.table.selectRowIndexes(IndexSet(integer: media), byExtendingSelection: false)
        window.sendEvent(space)
        await open.scene.settle { open.window.statistics.mediaOpenFailures + open.window.statistics.mediaFilesOpened == 1 }
        let opened = open.window.statistics.mediaOpenFailures + open.window.statistics.mediaFilesOpened
        await open.close()

        // Assert
        #expect(opened == 1)
    }

    /// The section of the list's row `row`, when it is a conversation's.
    static func section(of row: Int, in list: RoomListViewController) -> SidebarSectionID? {
        guard list.rows.indices.contains(row), case .room(_, let section) = list.rows[row] else {
            return nil
        }
        return section
    }

    /// The enabled buttons the window draws under `root`, outside any control that is one stop of the loop.
    static func buttons(under root: NSView) -> [NSButton] {
        root.subviews.flatMap { view -> [NSButton] in
            guard !view.isHidden else {
                return []
            }
            let own: [NSButton] = (view as? NSButton).map { $0.isEnabled && $0.frame.width > 0 && $0.frame.height > 0 ? [$0] : [] } ?? []
            // A control other than a button (the transcript's table) is one stop with everything in it, as the loop
            // takes it (`KeyViewLeaf`, 3.32.5): what it holds is reached by its own keys, not by Tab.
            guard view is NSButton || !(view is NSControl) else {
                return own
            }
            return own + buttons(under: view)
        }
    }

    /// The views Tab or ⇧Tab (`key`) gives focus to from `start`, until focus is back on `start` (at most 200 keys).
    static func stops(in window: NSWindow, from start: NSView, sending key: NSEvent) -> [NSResponder] {
        window.makeFirstResponder(start)
        var stops: [NSResponder] = []
        for _ in 0..<200 {
            window.sendEvent(key)
            guard let responder = window.firstResponder else {
                break
            }
            if stops.last !== responder {
                stops.append(responder)
            }
            if responder === start {
                break
            }
        }
        return stops
    }

    /// The stops `key` reaches from the key view after `start` (the composer keeps Tab, A140) until `start` has the
    /// keyboard again, the first of them included.
    static func stops(in window: NSWindow, after start: NSView, sending key: NSEvent) -> [NSResponder] {
        window.makeFirstResponder(start)
        window.selectKeyView(following: start)
        guard let first = window.firstResponder, first !== start else {
            return []
        }
        var stops: [NSResponder] = [first]
        for _ in 0..<200 {
            window.sendEvent(key)
            guard let responder = window.firstResponder else {
                break
            }
            if stops.last !== responder {
                stops.append(responder)
            }
            if responder === start {
                break
            }
        }
        return stops
    }

    /// A key-down of `key` with no modifier, addressed to `window`.
    static func key(_ key: NSEvent.SpecialKey, in window: NSWindow) -> NSEvent? {
        let codes: [NSEvent.SpecialKey: UInt16] = [.downArrow: 125, .upArrow: 126, .leftArrow: 123, .rightArrow: 124, .carriageReturn: 36]
        let character = String(Character(UnicodeScalar(UInt32(key.rawValue)) ?? " "))
        let arrows: NSEvent.ModifierFlags = key == .carriageReturn ? [] : [.function, .numericPad]
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: arrows, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: codes[key] ?? 0)
    }

    /// A key-down of the character `character` with no modifier, addressed to `window`.
    static func character(_ character: String, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 49)
    }

    /// A key-down of Escape addressed to `window`.
    static func escape(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
    }

    /// A key-down of Tab, or of ⇧Tab when `backward`, addressed to `window`.
    static func tab(backward: Bool, in window: NSWindow) -> NSEvent? {
        let character = backward ? "\u{19}" : "\t"
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: backward ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 48)
    }

    /// Presses a region command `times` times and reads the region after each. F6 exercises input method handling.
    static func press(
        _ direction: FocusDirection, times: Int, in window: NSWindow, reading controller: MainWindowController, functionKey: Bool = false
    ) throws -> [FocusRegion?] {
        let forward = direction == .forward
        let modifiers: NSEvent.ModifierFlags = functionKey ? (forward ? [.function] : [.function, .shift]) : [.command, .control, .function, .numericPad]
        let code = functionKey ? NSF6FunctionKey : (forward ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)
        let character = String(UnicodeScalar(UInt32(code)).map(Character.init) ?? " ")
        let keyCode: UInt16 = functionKey ? 97 : (forward ? 124 : 123)
        var visited: [FocusRegion?] = []
        for _ in 0..<times {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
            window.sendEvent(event)
            visited.append(controller.focusedRegion)
        }
        return visited
    }

    /// The regions focus passes through as `step` moves it from `start` until it is back on `start`, at most 60 steps.
    static func walk(in window: NSWindow, from start: NSView, reading controller: MainWindowController, step: (NSWindow) -> Void) -> [FocusRegion?] {
        var visited: [FocusRegion?] = []
        for _ in 0..<60 {
            step(window)
            if visited.last != .some(controller.focusedRegion) {
                visited.append(controller.focusedRegion)
            }
            if window.firstResponder === start {
                break
            }
        }
        return visited
    }

    /// `visited` with consecutive repeats folded.
    static func regions(_ visited: ArraySlice<FocusRegion?>) -> [FocusRegion?] {
        visited.reduce(into: []) { folded, region in
            if folded.last != .some(region) {
                folded.append(region)
            }
        }
    }
}
