import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The message menu as Slack's own card (DESIGN.md C65, `message-actions/015`, `018`, `026`): drawn in the window, not a
/// system menu; Slack's geometry and keys; the row keeps its hover look and the bar its pressed ⋮ while it shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageMenuCardTests {
    /// Every entry of the More menu is in Slack's sentence case: no word after the first starts with a capital, so no
    /// label looks borrowed from another menu (A111: "Report Message…" alone among "Copy message" and "View source").
    @Test func everyMessageMenuEntryIsInSentenceCase() {
        // Arrange
        let actions: [TimelineRowAction] = [
            .react, .viewReactions, .reply, .replyInThread, .edit, .copy, .copyLink, .forward, .pin, .unpin, .markUnreadFromHere, .viewSource,
            .delete, .report,
        ]

        // Act
        let titles = actions.map { MessageMenu.entry($0).title }
        let capitalised = titles.filter { title in
            title.split(separator: " ").dropFirst().contains { word in word.first.map { $0.isUppercase } ?? false }
        }
        let fromMenu = Set(MessageMenu.groups(of: actions).flatMap { $0 }.map(\.title))

        // Assert
        #expect(fromMenu.contains(MessageMenu.entry(.report).title))
        #expect(capitalised.isEmpty, "\(capitalised)")
    }

    /// The hover bar's More opens the message menu as a card in the window, clear of the bar as Slack's opens (the owner's
    /// decision of 2026-11-24): its trailing edge at the ⋮'s trailing edge, the usual 4 pt gap from the bar, the bar whole
    /// beside it; 300 pt wide, 28 pt rows, Slack's words, the bar's own actions left out. VoiceOver names the bar Message Actions and its ⋮ More Actions,
    /// not both More Actions. While it shows, the pointer leaving the row keeps the row's
    /// hover fill and the bar with More pressed (Slack keeps both, `message-actions/015`); once Escape closes the card,
    /// with the pointer gone, both go. Today is the message's day, so its delivery row reads the time alone and no title
    /// widens the card.
    @Test func moreOpensSlacksCardAndTheRowKeepsItsHoverWhileItShows() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!card:example.org")
        try await store.join(room, name: "Card", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000)])
        let window = TimelineWindow(store: store, today: SteppedDay(.known(try DayStamp(year: 2023, month: 11, day: 14))))
        _ = await window.show(room)
        let row = try #require(window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$m1"))) })
        row.mouseEntered(with: try Self.event(in: window.window, over: row))
        let more = try #require(window.timeline.hoverBar.cellButtons.last)

        // Act
        window.timeline.hoverCellChosen(.more, anchor: more)
        let card = try #require(MenuCard.showing(in: window.window))
        let titles = card.view.rows.compactMap { row -> String? in
            guard case .item(let index) = row.kind else {
                return nil
            }
            return MenuCardLayout.words(of: card.view.cardMenu.items[index]).title
        }
        row.mouseExited(with: try Self.event(in: window.window))
        let heldRow = row.hovering
        let heldBar = !window.timeline.hoverBar.isHidden && window.timeline.hoverBar.isMorePressed
        let inWindow = card.view.isDescendant(of: try #require(window.window.contentView))
        let moreFrame = more.convert(more.bounds, to: nil)
        let cardFrame = card.view.convert(card.view.bounds, to: nil)
        let bar = window.timeline.hoverBar
        let barFrame = bar.convert(bar.bounds, to: nil)
        let names = (bar: bar.accessibilityLabel(), more: more.accessibilityLabel())
        _ = card.view.key(try Self.key(53, "\u{1b}", in: window.window))
        await window.timeline.tasks.untilRunning(atMost: 0)

        // Assert
        #expect(inWindow)
        #expect(card.view.frame.width == 300, "\(card.view.frame.width)")
        #expect(card.view.rows.filter { if case .item = $0.kind { true } else { false } }.allSatisfy { $0.frame.height == 28 })
        #expect(titles.first == "Edit message", "\(titles)")
        #expect(abs(cardFrame.maxX - moreFrame.maxX) < 0.5, "card \(cardFrame), ⋮ \(moreFrame)")
        #expect(!cardFrame.intersects(barFrame), "card \(cardFrame), bar \(barFrame)")
        #expect(abs(barFrame.minY - cardFrame.maxY - 4) < 0.5 || abs(cardFrame.minY - barFrame.maxY - 4) < 0.5, "card \(cardFrame), bar \(barFrame)")
        #expect(names.bar == "Message Actions" && names.more == "More Actions", "\(names)")
        #expect(heldRow && heldBar)
        #expect(!card.isShown && MenuCard.showing(in: window.window) == nil)
        #expect(!row.hovering && window.timeline.hoverBar.isHidden && !window.timeline.hoverBar.isMorePressed)
        window.close()
        await store.release()
    }

    /// While the card shows, the pointer crosses other rows on its way to an item; the card covers them but their tracking
    /// areas still fire. A row the pointer enters then neither takes the hover nor moves the bar: the menu's row keeps its
    /// fill and the bar stays over it with More pressed, as Slack's do (`message-actions/015`). Once the card closes, the
    /// row under the pointer takes the hover and the bar.
    @Test func crossingAnotherRowWhileTheCardShowsKeepsTheMenusRowHovered() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!cross:example.org")
        try await store.join(room, name: "Cross", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([
            ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000),
            ListsMessage("$m2", in: room, from: ListsStore.alice, body: "theirs", at: 1_700_000_102_000),
        ])
        let window = TimelineWindow(store: store, today: SteppedDay(.known(try DayStamp(year: 2023, month: 11, day: 14))))
        _ = await window.show(room)
        let rows = window.rowViews().values
        let held = try #require(rows.first { $0.item?.id == .item(.event(try EventId("$m1"))) })
        let crossed = try #require(rows.first { $0.item?.id == .item(.event(try EventId("$m2"))) })
        held.mouseEntered(with: try Self.event(in: window.window, over: held))
        window.timeline.hoverCellChosen(.more, anchor: try #require(window.timeline.hoverBar.cellButtons.last))
        let card = try #require(MenuCard.showing(in: window.window))
        held.mouseExited(with: try Self.event(in: window.window, over: crossed))

        // Act
        crossed.mouseEntered(with: try Self.event(in: window.window, over: crossed))
        let whileShown = (held.hovering, crossed.hovering, window.timeline.hoveredItem, window.timeline.hoverBar.isHidden, window.timeline.hoverBar.isMorePressed)
        _ = card.view.key(try Self.key(53, "\u{1b}", in: window.window))
        await window.timeline.tasks.untilRunning(atMost: 0)

        // Assert
        #expect(whileShown.0 && !whileShown.1, "held \(whileShown.0), crossed \(whileShown.1)")
        #expect(whileShown.2 == held.item?.id && !whileShown.3 && whileShown.4)
        #expect(!held.hovering && crossed.hovering)
        #expect(window.timeline.hoveredItem == crossed.item?.id && !window.timeline.hoverBar.isHidden && !window.timeline.hoverBar.isMorePressed)
        window.close()
        await store.release()
    }

    /// In the minimum window the real cards fit under the toolbar at opening and after receipt growth.
    @Test func messageMenuAndSeenByStayBelowTheToolbar() throws {
        // Arrange
        let window = ShellWindow(size: CGSize(width: 760, height: 480), movementLog: nil)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 760, height: 480))
        window.contentView = host
        let toolbar = NSView(frame: CGRect(x: 207, y: 440, width: 420, height: 40))
        host.addSubview(toolbar)
        window.toolbarContent = toolbar
        let anchor = NSView(frame: CGRect(x: 695, y: 120, width: 24, height: 24))
        host.addSubview(anchor)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let seen = menu.addItem(withTitle: "Seen By", action: nil, keyEquivalent: "")
        let receipts = NSMenu()
        receipts.autoenablesItems = false
        for number in 1...21 {
            receipts.addItem(withTitle: "Reader \(number) · 09:00", action: nil, keyEquivalent: "")
        }
        receipts.addItem(.separator())
        let all = receipts.addItem(withTitle: "Show All 24", action: nil, keyEquivalent: "")
        all.identifier = MenuCard.pinnedAction
        seen.submenu = receipts
        for number in 1...18 {
            menu.addItem(withTitle: "Action \(number)", action: nil, keyEquivalent: "")
        }

        // Act
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .besideLeading))
        let opened = card.view.frame
        _ = card.view.key(try Self.key(125, "\u{f701}", in: window))
        _ = card.view.key(try Self.key(124, "\u{f703}", in: window))
        let submenu = try #require(card.view.submenuCard)
        let nested = submenu.frame
        menu.addItem(withTitle: "Later action", action: nil, keyEquivalent: "")
        card.menuChanged()

        // Assert
        let top = toolbar.frame.minY - 8
        #expect(opened.maxY <= top && card.view.frame.maxY <= top)
        #expect(nested.maxY <= top && submenu.frame.maxY <= top)
        #expect(opened.height <= 424 && nested.height <= 424)
        #expect(nested.minY >= 8 && submenu.frame.minY >= 8)
        #expect(submenu.cardMenu.items.last?.identifier == MenuCard.pinnedAction)
    }

    /// The card's keyboard is Slack's: an item's single key chooses it ("e" chooses Edit), ↓ and Return choose the next
    /// enabled item, a disabled one is skipped, and the card closes before the item's action runs; a submenu's row opens
    /// its own card beside it with →.
    @Test func cardKeysChooseItemsAsSlacksDo() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        let anchor = NSView(frame: NSRect(x: 600, y: 500, width: 32, height: 32))
        content.addSubview(anchor)
        let recorder = MenuRecorder()
        func menu() -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (title, key) in [("Edit message", "e"), ("Not now", ""), ("Copy link", "l")] {
                let item = NSMenuItem(title: title, action: #selector(MenuRecorder.chosen(_:)), keyEquivalent: key)
                item.keyEquivalentModifierMask = []
                item.target = recorder
                item.isEnabled = title != "Not now"
                menu.addItem(item)
            }
            let people = NSMenu()
            people.addItem(NSMenuItem(title: "Alice", action: nil, keyEquivalent: ""))
            let seen = NSMenuItem(title: "Seen by 1", action: nil, keyEquivalent: "")
            seen.submenu = people
            menu.addItem(.separator())
            menu.addItem(seen)
            return menu
        }

        // Act
        var reasons: [MenuCard.CloseReason] = []
        let first = try #require(MenuCard.show(menu(), from: anchor) { reasons.append($0) })
        _ = first.view.key(try Self.key(14, "e", in: window))
        let second = try #require(MenuCard.show(menu(), from: anchor) { reasons.append($0) })
        for (code, text) in [(UInt16(125), "\u{F701}"), (125, "\u{F701}"), (36, "\r")] {
            _ = second.view.key(try Self.key(code, text, in: window))
        }
        let third = try #require(MenuCard.show(menu(), from: anchor) { reasons.append($0) })
        for (code, text) in [(UInt16(126), "\u{F700}"), (124, "\u{F703}")] {
            _ = third.view.key(try Self.key(code, text, in: window))
        }
        let submenu = third.view.submenuCard
        third.close(.cancelled)
        let submenuAfterClose = third.view.submenuCard

        // Assert
        #expect(recorder.chosen == ["Edit message", "Copy link"])
        #expect(reasons == [.chosen, .chosen, .cancelled])
        #expect(submenu?.cardMenu.items.map(\.title) == ["Alice"])
        #expect(submenu != nil && submenuAfterClose == nil)
        window.close()
    }

    /// Up selects one menu row while the empty composer holds focus, then reaches the composer again after dismissal.
    @Test func openingMenuConsumesUpBeforeTheComposerCanEdit() throws {
        // Arrange
        let composer = ComposerKeyboard()
        defer { composer.close() }
        let window = composer.window
        let menu = NSMenu()
        menu.autoenablesItems = false
        let edit = menu.addItem(withTitle: "Edit message", action: nil, keyEquivalent: "")
        let delete = menu.addItem(withTitle: "Delete message", action: nil, keyEquivalent: "")
        let card = try #require(MenuCard.show(menu, from: composer.view))
        let up = try Self.key(126, "\u{F700}", in: window, modifiers: [.numericPad, .function])
        let escape = try Self.key(53, "\u{1b}", in: window)

        // Act
        let selected = MenuCard.routeLocalEvent(up, to: card)
        if let selected { composer.view.keyDown(with: selected) }
        let highlight = card.view.highlighted
        let requestsWhileShown = composer.actions.requests
        let dismissed = MenuCard.routeLocalEvent(escape, to: card)
        let resumed = MenuCard.routeLocalEvent(up, to: MenuCard.showing(in: window))
        if let resumed { composer.view.keyDown(with: resumed) }

        // Assert
        #expect(window.firstResponder === composer.view)
        #expect(selected == nil && dismissed == nil)
        #expect(highlight == menu.index(of: delete) && highlight != menu.index(of: edit))
        #expect(requestsWhileShown.isEmpty && !card.isShown)
        #expect(resumed === up && composer.actions.requests == ["editLast"])
    }

    /// In the 760 × 480 scene the main menu and its wide receipts list stay within the window, including after a menu
    /// update. The receipts list has no room beside the menu, so → opens it in the menu's place under a Back row, never
    /// over the menu (the owner's report of 2026-11-23); its readers scroll between the Back row pinned at the top and
    /// Show All pinned at the foot, and Back returns.
    @Test func crowdedMenusScrollInsideTheWindow() throws {
        // Arrange
        let frame = NSRect(x: 0, y: 0, width: 760, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame)
        window.contentView = content
        let anchor = NSView(frame: NSRect(x: 740, y: 20, width: 20, height: 20))
        content.addSubview(anchor)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let readers = NSMenu()
        readers.autoenablesItems = false
        readers.addItem(withTitle: String(repeating: "Reader ", count: 30), action: nil, keyEquivalent: "")
        for number in 2...20 {
            readers.addItem(withTitle: "Reader \(number)", action: nil, keyEquivalent: "")
        }
        readers.addItem(.separator())
        let showAll = readers.addItem(withTitle: "Show All 21", action: nil, keyEquivalent: "")
        showAll.identifier = MenuCard.pinnedAction
        for number in 1...12 {
            if number.isMultiple(of: 2) { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Action \(number)", action: nil, keyEquivalent: "")
        }
        let seen = menu.addItem(withTitle: "Seen by 21", action: nil, keyEquivalent: "")
        seen.submenu = readers

        // Act
        let card = try #require(MenuCard.show(menu, from: anchor))
        defer {
            card.close(.cancelled)
            window.close()
        }
        card.menuChanged()
        _ = card.view.key(try Self.key(126, "\u{F700}", in: window))
        let selected = card.view.drawnFrame(ofItem: menu.index(of: seen))
        _ = card.view.key(try Self.key(124, "\u{F703}", in: window))
        let inPlace = card.view.showsSubmenuInPlace
        let shownMenu = card.view.cardMenu
        let backTitle = card.view.cardMenu.items.first?.title
        let readersCard = card.view
        let allBefore = readersCard.drawnFrame(ofItem: readers.index(of: showAll))
        let backBefore = readersCard.drawnFrame(ofItem: 0)
        let scrolled = readersCard.scrollRows(by: -1_000)
        let backAfter = readersCard.drawnFrame(ofItem: 0)
        let lastReader = readersCard.drawnFrame(ofItem: readers.indexOfItem(withTitle: "Reader 20"))
        let showAllIndex = readers.index(of: showAll)
        let allAfter = readersCard.drawnFrame(ofItem: showAllIndex)
        let hitBeside = readersCard.item(at: NSPoint(x: -1, y: allAfter.midY))
        let hitShowAll = readersCard.item(at: NSPoint(x: allAfter.midX, y: allAfter.midY))
        _ = card.view.key(try Self.key(123, "\u{F702}", in: window))
        let backInMenu = card.view.cardMenu === menu && !card.view.showsSubmenuInPlace && readers.items.first?.title.hasPrefix("Reader Reader") == true

        // Assert
        #expect(card.view.frame.height <= 464)
        #expect(frame.insetBy(dx: 8, dy: 8).contains(card.view.frame))
        #expect(selected.height == 28)
        #expect(card.view.submenuCard == nil)
        #expect(inPlace && shownMenu === readers && backTitle == L10n.menuBack())
        #expect(backBefore.height == 28 && backAfter == backBefore)
        #expect(scrolled && lastReader.height == 28)
        #expect(allBefore == allAfter && allAfter.height == 28)
        #expect(hitBeside == nil)
        #expect(hitShowAll == showAllIndex)
        #expect(backInMenu)
    }

    /// The menu opens beside the control that opened it and flips up where it does not fit below: from a control near
    /// the window's top its top edge is the control's, from one near the bottom its bottom edge is the control's (the
    /// owner's report of 2026-11-23: it opened at one place for the first and the last message).
    @Test func theMenuOpensBesideItsControlAndFlipsUpNearTheBottom() throws {
        // Arrange
        let frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame)
        window.contentView = content
        let high = NSView(frame: NSRect(x: 900, y: 700, width: 28, height: 28))
        let low = NSView(frame: NSRect(x: 900, y: 60, width: 28, height: 28))
        content.addSubview(high)
        content.addSubview(low)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for number in 1...8 {
            menu.addItem(withTitle: "Action \(number)", action: nil, keyEquivalent: "")
        }

        // Act
        let fromHigh = try #require(MenuCard.show(menu, from: high, placement: .besideLeading)).view.frame
        let card = try #require(MenuCard.show(menu, from: low, placement: .besideLeading))
        let fromLow = card.view.frame
        card.close(.cancelled)
        window.close()

        // Assert
        #expect(fromHigh.maxY == high.frame.maxY && fromHigh.maxX == high.frame.minX, "\(fromHigh)")
        #expect(fromLow.minY == low.frame.minY && fromLow.maxX == low.frame.minX, "\(fromLow)")
        #expect(fromHigh.height == fromLow.height)
    }

    /// A card taller than the window scrolls and says so: its visible list ends between two rows (no row shows in part),
    /// the edge with more beyond it has its sign, and at the end of the list only the top edge has one, which also falls
    /// between two rows.
    @Test func aScrollingCardEndsBetweenRowsAndShowsWhereMoreIs() throws {
        // Arrange
        let frame = NSRect(x: 0, y: 0, width: 620, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame)
        window.contentView = content
        let anchor = NSView(frame: NSRect(x: 560, y: 300, width: 28, height: 28))
        content.addSubview(anchor)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for number in 1...30 {
            if number.isMultiple(of: 4) { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Action \(number)", action: nil, keyEquivalent: "")
        }

        // Act
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .besideLeading))
        let heights = menu.items.indices.filter { !menu.items[$0].isSeparatorItem }.map { card.view.drawnFrame(ofItem: $0).height }
        let atStart = card.view.scrollSigns
        _ = card.view.scrollRows(by: -10_000)
        let atEnd = card.view.scrollSigns
        let heightsAtEnd = menu.items.indices.filter { !menu.items[$0].isSeparatorItem }.map { card.view.drawnFrame(ofItem: $0).height }
        card.close(.cancelled)
        window.close()

        // Assert
        #expect(heights.allSatisfy { $0 == 0 || $0 == 28 }, "\(heights)")
        #expect(heights.contains(0))
        #expect(!atStart.above && atStart.below)
        #expect(atEnd.above && !atEnd.below)
        #expect(heightsAtEnd.allSatisfy { $0 == 0 || $0 == 28 }, "\(heightsAtEnd)")
        #expect(heightsAtEnd.last == 28)
    }

    /// Inserting an item above a highlighted item keeps the same item at the pointer when it can still fit.
    @Test func growingCardKeepsTheHighlightedItemUnderThePointer() throws {
        // Arrange
        let rect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: rect)
        window.contentView = content
        let menu = NSMenu()
        menu.autoenablesItems = false
        let recorder = MenuRecorder()
        for number in 1...12 {
            let item = menu.addItem(withTitle: "Action \(number)", action: #selector(MenuRecorder.chosen(_:)), keyEquivalent: "")
            item.target = recorder
        }
        let held = try #require(menu.item(withTitle: "Action 9"))
        let card = try #require(MenuCard.show(menu, from: content, placement: .at(NSPoint(x: 930, y: 425))))
        defer {
            card.close(.cancelled)
            window.close()
        }
        card.view.highlight(menu.index(of: held), opening: true)
        let before = card.view.convert(card.view.drawnFrame(ofItem: menu.index(of: held)), to: nil)

        // Act
        menu.insertItem(NSMenuItem(title: "New action", action: nil, keyEquivalent: ""), at: 0)
        let after = card.view.convert(card.view.drawnFrame(ofItem: menu.index(of: held)), to: nil)
        let selected = card.view.highlighted
        let contained = rect.insetBy(dx: 8, dy: 8).contains(card.view.frame)
        _ = card.view.key(try Self.key(36, "\r", in: window))
        let replacement = try #require(MenuCard.show(menu, from: content))
        replacement.view.highlight(menu.index(of: held), opening: true)
        menu.removeItem(held)
        _ = replacement.view.key(try Self.key(36, "\r", in: window))
        let cleared = replacement.view.highlighted == nil && replacement.isShown
        replacement.close(.cancelled)

        // Assert
        #expect(selected != nil)
        #expect(before == after)
        #expect(contained)
        #expect(recorder.chosen == ["Action 9"])
        #expect(cleared)
    }

    /// Pick the leading part of the actual row, clear of the menu and its action bar, or leave the window.
    static func event(in window: NSWindow, over row: TimelineRowView? = nil) throws -> NSEvent {
        let location = row.map { $0.convert(CGPoint(x: 30, y: $0.bounds.midY), to: nil) } ?? CGPoint(x: -20, y: -20)
        return try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0))
    }

    /// A key-down of `code` typing `text` in the fixture's window.
    static func key(_ code: UInt16, _ text: String, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }
}

/// Records the titles of the items chosen.
@MainActor
private final class MenuRecorder: NSObject {
    /// The titles, in order.
    var chosen: [String] = []

    /// An item was chosen.
    @objc func chosen(_ sender: NSMenuItem) {
        chosen.append(sender.title)
    }
}
