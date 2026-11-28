import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricUI

/// Browse Public Rooms and the space browser from the keyboard (DESIGN.md 3.16.6): each page is laid out in a window of
/// its own as the app opens it, and its key-view loop is the one the page links in reading order (`KeyViewLoop`), read
/// link by link as Tab follows it. Keys are handed to the first responder as the window would hand them; nothing is
/// posted, no menu pops up (the chip's menu is recorded), and no key reaches the window's end, where it would beep.
@MainActor
struct DirectoryKeyboardTests {
    /// The directory's loop runs Close, the search field, then each row followed by its buttons, then the address field
    /// and Open, and back to Close. ↓ in the search field puts focus on the first row, which shows the 2 pt
    /// `focusRing` ring inset 2 pt and turns its Join green; ↓ moves the ring and the green to the next row and drops
    /// them from the first; ↑ from the first row returns to the search field. Return on a row that offers only Join does
    /// nothing; on a world-readable row it shows the preview; on a joined row it opens the room. Return on the focused
    /// Join presses it, and the row the page draws anew for the join keeps keyboard focus. The server the page lists
    /// ("on example.org") is words, not a control: no keyboard stop, no menu, read as text, since the account's server is
    /// the only one it can list (C-151: a chevron opened a menu of that one server). A row's VoiceOver actions are its buttons. The page has
    /// no default button.
    @Test func directoryRowsTakeFocusMoveWithArrowsAndReturnNeverJoinsByItself() async throws {
        // Arrange
        let alpha = Self.room("alpha", worldReadable: false)
        let beta = Self.room("beta", worldReadable: true)
        let gamma = Self.room("gamma", worldReadable: false)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [alpha, beta, gamma], nextBatch: nil)) }
        script.standing = { _ in [gamma.id: .joined] }
        let gateway = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateway, time: ManualTimeSource().timeSource)
        var previews: [RoomId] = []
        var opened: [RoomLink] = []
        let page = DirectoryPageController(model: model, server: "example.org", placement: .window(CGSize(width: 820, height: 640)))
        page.openRoom = { opened.append($0) }
        page.openPreview = { previews.append($0.id) }
        let window = DirectoryPointerTests.window(for: page)
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let rows = { page.roomRows }
        let row = { (index: Int, step: String) throws -> RoomRowView in
            try #require(page.roomRows.indices.contains(index) ? page.roomRows[index] : nil, "row \(index) at \(step): \(page.roomRows.count) rows")
        }
        let search = try #require(page.searchBox?.field)
        let server = try #require(page.serverWords)
        let press = { (key: NSEvent.SpecialKey) in (window.firstResponder as? NSView)?.keyDown(with: Self.key(key, in: window)) }
        let focused = { (window.firstResponder as? RoomRowView)?.hoverElement }

        // Act
        let loop = Self.loop(from: search, names: Self.names(rows: rows(), search: search, address: page.addressBox.field, chip: server))
        window.makeFirstResponder(search)
        let down = page.searchBox?.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        let searchesAfterLeavingTheField = gateway.asked.filter { $0.hasPrefix("search") }.count
        let onFirst = (focused(), Self.ring(of: (try row(0, "1"))), (try row(0, "2")).litWithRow.first.flatMap(DirectoryPointerTests.look))
        press(.carriageReturn)
        await model.settled()
        let afterReturnOnJoinRow = (gateway.asked, previews, opened.count, focused())
        press(.downArrow)
        let first = (try row(0, "3"))
        let onSecond = (focused(), Self.ring(of: (try row(1, "4"))), first.focusRing.isHidden, first.litWithRow.first.flatMap(DirectoryPointerTests.look))
        press(.carriageReturn)
        press(.downArrow)
        press(.carriageReturn)
        let onThird = (focused(), previews, opened.map(\.room))
        window.makeFirstResponder((try row(0, "5")))
        press(.upArrow)
        let backInSearch = search.currentEditor() != nil && rows().allSatisfy(\.focusRing.isHidden)
        let actions = (try row(1, "6")).accessibilityCustomActions()?.map(\.name) ?? []
        _ = (try row(1, "7")).accessibilityCustomActions()?.first { $0.name == "View" }?.handler?()
        let presses = ((try row(0, "8")).accessibilityPerformPress(), (try row(2, "9")).accessibilityPerformPress())
        let serverReads = (words: server.stringValue, editable: server.isEditable || server.isSelectable, stop: server.acceptsFirstResponder, menu: server.menu)
        let defaults = (window.defaultButtonCell == nil, DirectoryPointerTests.views(of: NSButton.self, in: page.view).allSatisfy { $0.keyEquivalent.isEmpty })
        window.makeFirstResponder((try row(0, "10")).litWithRow.first)
        press(.carriageReturn)
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let joinedByItsButton = (gateway.asked, focused(), (try row(0, "11")).hasKeyFocus)
        window.close()

        // Assert
        let (a, b, c) = (RoomRowsHover.Element.room(alpha.id.rawValue), RoomRowsHover.Element.room(beta.id.rawValue), RoomRowsHover.Element.room(gamma.id.rawValue))
        #expect(loop == ["search", "row alpha", "Join", "row beta", "View", "Join", "row gamma", "address", "Open", "Close"], "\(loop)")
        #expect(down == true)
        #expect(searchesAfterLeavingTheField == 1, "\(gateway.asked)")
        #expect(onFirst.0 == a && onFirst.1 && onFirst.2 == .green(.rest), "\(onFirst)")
        #expect(!afterReturnOnJoinRow.0.contains { $0.hasPrefix("join") }, "\(afterReturnOnJoinRow.0)")
        #expect(afterReturnOnJoinRow.1.isEmpty && afterReturnOnJoinRow.2 == 0 && afterReturnOnJoinRow.3 == a)
        #expect(onSecond.0 == b && onSecond.1 && onSecond.2 && onSecond.3 == .outlined(.rest), "\(onSecond)")
        #expect(onThird.0 == c && onThird.1 == [beta.id] && onThird.2 == [.room(gamma.id)], "\(onThird)")
        #expect(backInSearch)
        #expect(actions == ["View", "Join"])
        #expect(previews == [beta.id, beta.id])
        #expect(!presses.0 && presses.1 && opened.count == 2)
        #expect(serverReads.words == "on example.org" && !serverReads.editable && !serverReads.stop && serverReads.menu == nil, "\(serverReads)")
        #expect(defaults.0 && defaults.1)
        #expect(joinedByItsButton.0.contains { $0.hasPrefix("join") && $0.contains("alpha") }, "\(joinedByItsButton.0)")
        #expect(joinedByItsButton.1 == a && joinedByItsButton.2, "\(joinedByItsButton)")
    }

    /// The search field stands in the results' column, its edges on the column's at a wide and at the narrowest window,
    /// as Slack's channel browser's does (`channel-management/042`; A113: the field started at the card's edge and
    /// stopped short of the centred 760 pt column, lining up with nothing). Fails if either edge leaves the column's.
    @Test(arguments: [CGSize(width: 1180, height: 700), CGSize(width: 760, height: 480)])
    func theSearchFieldStandsInTheResultsColumn(size: CGSize) async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [Self.room("alpha", worldReadable: false)], nextBatch: nil)) }
        let model = DirectoryModel(directory: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = DirectoryPageController(model: model, server: "example.org", placement: .window(size))
        let window = DirectoryPointerTests.window(for: page)
        await model.settled()

        // Act
        DirectoryPointerTests.apply(page, in: window)
        let search = try #require(page.searchBox)
        let field = search.convert(search.alignmentRect(forFrame: search.bounds), to: page.view)
        let column = page.resultsColumn.convert(page.resultsColumn.bounds, to: page.view)
        window.close()

        // Assert
        #expect(column.width > 0 && !page.roomRows.isEmpty)
        #expect(abs(field.minX - column.minX) <= 0.5 && abs(field.maxX - column.maxX) <= 0.5, "field \(field), column \(column)")
    }

    /// The space browser's loop runs Close, the group header, then each row followed by its buttons, then Join All. The
    /// header takes focus with its ring; ↓ moves to the first row and ↑ back; Return on the header collapses the group
    /// and keeps focus on the header, → expands it again; Return on a row that offers Join sends nothing, and on a
    /// joined row opens its conversation. Join All is no default button.
    @Test func spaceBrowserHeaderAndRowsFromTheKeyboard() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in
            .page(SpaceChildrenPage(children: [DirectoryPointerTests.child("alpha", joined: false), DirectoryPointerTests.child("beta", joined: true)], nextBatch: nil))
        }
        let gateway = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: try RoomId("!lobby:example.org"), browser: gateway, time: ManualTimeSource().timeSource)
        var opened: [RoomId] = []
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil, placement: .window(CGSize(width: 820, height: 640)))
        page.openJoined = { opened.append($0) }
        page.close = {}
        let window = DirectoryPointerTests.window(for: page)
        model.load()
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let header = try #require(page.groupHeaderView)
        let rows = page.roomRows
        let close = try #require(DirectoryPointerTests.views(of: FormButton.self, in: page.view).first { $0.accessibilityLabel() == "Close" })

        // Act
        let loop = Self.loop(from: close, names: Self.names(rows: rows, search: nil, address: nil, chip: nil, header: header))
        window.makeFirstResponder(header)
        let headerRing = header.showsKeyboardFocus
        header.keyDown(with: Self.key(.downArrow, in: window))
        let firstRow = try checked(0, of: rows, "the directory's rows")
        let onRow = (window.firstResponder === firstRow, Self.ring(of: firstRow), !header.showsKeyboardFocus)
        firstRow.keyDown(with: Self.key(.upArrow, in: window))
        let backOnHeader = window.firstResponder === header
        header.keyDown(with: Self.key(.carriageReturn, in: window))
        let collapsed = (page.roomRows.isEmpty, window.firstResponder === page.groupHeaderView, page.groupHeaderView.map(\.showsKeyboardFocus))
        page.groupHeaderView?.keyDown(with: Self.key(.rightArrow, in: window))
        DirectoryPointerTests.apply(page, in: window)
        let expanded = page.roomRows.count
        let newRows = page.roomRows
        window.makeFirstResponder(newRows[0])
        newRows[0].keyDown(with: Self.key(.carriageReturn, in: window))
        newRows[0].keyDown(with: Self.key(.downArrow, in: window))
        newRows[1].keyDown(with: Self.key(.carriageReturn, in: window))
        await model.settled()
        let defaults = (window.defaultButtonCell == nil, DirectoryPointerTests.views(of: NSButton.self, in: page.view).allSatisfy { $0.keyEquivalent.isEmpty })
        window.close()

        // Assert
        #expect(loop == ["Close", "header", "row alpha", "Join", "row beta", "Join All"], "\(loop)")
        #expect(headerRing)
        #expect(onRow.0 && onRow.1 && onRow.2, "\(onRow)")
        #expect(backOnHeader)
        #expect(collapsed.0 && collapsed.1 && collapsed.2 == true, "\(collapsed)")
        #expect(expanded == 2)
        #expect(opened == [try RoomId("!beta:example.org")])
        #expect(!gateway.asked.contains { $0.hasPrefix("join") }, "\(gateway.asked)")
        #expect(defaults.0 && defaults.1)
    }

    // MARK: Support

    /// A public room `name`, world-readable or not.
    nonisolated static func room(_ name: String, worldReadable: Bool) -> PublicRoomSummary {
        PublicRoomSummary(
            id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, alias: nil, memberCount: 2, worldReadable: worldReadable,
            joinRule: .public)
    }

    /// A key-down of `special` (or of `characters`) for `window`, handed to a view, never posted.
    static func key(_ special: NSEvent.SpecialKey?, characters: String? = nil, in window: NSWindow) -> NSEvent {
        let text = characters ?? special.flatMap { UnicodeScalar($0.rawValue).map { String(Character($0)) } } ?? ""
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
    }

    /// Whether `row` shows its keyboard ring as 3.16.6 draws it: 2 pt of `focusRing`, inset 2 pt, radius 6.
    static func ring(of row: RoomRowView) -> Bool {
        row.layoutSubtreeIfNeeded()
        let layer = row.focusRing.layer
        let colour = FabricColor.resolved(.focusRing, in: DesignAppearance(row.effectiveAppearance)).color.cgColor
        return !row.focusRing.isHidden && layer?.borderWidth == 2 && layer?.cornerRadius == 6 && layer?.borderColor == colour
            && row.focusRing.frame == row.bounds.insetBy(dx: 2, dy: 2)
    }

    /// Names for the stops the tests expect.
    static func names(rows: [RoomRowView], search: NSView?, address: NSView?, chip: NSView?, header: NSView? = nil) -> (NSView) -> String {
        { view in
            if view === search { return "search" }
            if view === address { return "address" }
            if view === chip { return "chip" }
            if view === header { return "header" }
            if let row = view as? RoomRowView, let index = rows.firstIndex(where: { $0 === row }) {
                return "row " + (rows[index].accessibilityLabel()?.components(separatedBy: ",").first ?? "")
            }
            if let button = view as? NSButton {
                return button.title.isEmpty ? button.accessibilityLabel() ?? "button" : button.title
            }
            return String(describing: type(of: view))
        }
    }

    /// The loop from `start` as its links run, until it comes back to `start` (at most 40 stops), leaving out the
    /// decorative glyphs `KeyViewLoop` links as controls, which Tab passes over since they never take focus.
    static func loop(from start: NSView, names: (NSView) -> String) -> [String] {
        var found = [names(start)]
        var view = KeyViewLoop.next(after: start)
        while let current = view, current !== start, found.count < 40 {
            if !(current is NSImageView) {
                found.append(names(current))
            }
            view = KeyViewLoop.next(after: current)
        }
        return found
    }
}
