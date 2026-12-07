import AppKit
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// A secondary click on a message opens its context menu (owner, 2026-11-13), in the main window's own flipped content
/// view (`FieldView`): a real right mouse down goes through the window's hit test, and the view it reaches, then each one
/// above it as AppKit's chain goes (the message's row, the table), is asked for `menu(for:)`; nothing is popped. The
/// items are the message menu's, led by the link's own on a link, with Edit and Delete only on one's own message and
/// Save to File… on a picture, and they act.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageContextMenuTests {
    /// The room.
    static let room = try! RoomId("!context:example.org")

    /// The row of `event`.
    static func row(_ event: String) -> TimelineRowID {
        .item(.event(try! EventId(event)))
    }

    /// A text with a link and a reaction, a picture, and one of the account's own messages.
    static func events() -> [ListsMessage] {
        let base: Int64 = 1_700_000_100_000
        return [
            ListsMessage(
                "$linked", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"see site","format":"org.matrix.custom.html","formatted_body":"see <a href='https:\/\/example.org\/x'>site</a> now"}"#,
                at: base + 1_000),
            ListsMessage(
                "$like", in: room, from: ListsStore.me, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$linked","key":"👍"}}"#,
                at: base + 2_000),
            ListsMessage(
                "$picture", in: room, from: ListsStore.bob, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"cat.png","url":"mxc:\/\/example.org\/cat","info":{"w":400,"h":300,"mimetype":"image/png","size":9}}"#,
                at: base + 120_000),
            ListsMessage("$mine", in: room, from: ListsStore.me, body: "my own words", at: base + 240_000),
        ]
    }

    /// `window`'s timeline in the main window's own content view, a flipped `FieldView`, under a 52 pt band where the
    /// real window has its header; the window stays off screen.
    static func hostInTheMainWindowsField(_ window: TimelineWindow) -> FieldView {
        let size = TimelineWindow.size
        let field = FieldView(state: FieldState(options: .shared), frame: CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height + 52)))
        window.window.contentViewController = nil
        window.window.setContentSize(field.frame.size)
        window.window.contentView = field
        window.timeline.view.frame = CGRect(x: 0, y: 52, width: size.width, height: size.height)
        window.timeline.view.autoresizingMask = [.width, .height]
        field.addSubview(window.timeline.view)
        window.layout()
        return field
    }

    /// The menu a secondary click at `point` (window coordinates) opens: the window's hit test finds the view, which is
    /// asked for its menu, then the message's row view above it and the table, as AppKit goes up the chain; nil when
    /// none answers one.
    static func contextMenu(at point: NSPoint, in window: TimelineWindow, modifiers: NSEvent.ModifierFlags = []) -> (hit: String, menu: NSMenu?) {
        let type: NSEvent.EventType = modifiers.contains(.control) ? .leftMouseDown : .rightMouseDown
        guard let content = window.window.contentView,
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1),
            let hit = content.hitTest(point)
        else {
            return ("nothing", nil)
        }
        let table = window.timeline.table
        let row = window.rowViews().values.first { hit.isDescendant(of: $0) }
        var chain: [NSView] = [hit]
        if let row, row !== hit {
            chain.append(row)
        }
        if hit !== table {
            chain.append(table)
        }
        return (String(describing: Swift.type(of: hit)), chain.lazy.compactMap { ($0 as? TimelineRowView)?.contextMenu(for: event) ?? $0.menu(for: event) }.first)
    }

    /// A secondary click on a message's text, its empty area, its avatar, its link, on a picture and on one's own message
    /// opens that message's context menu with its actions, and on a reaction pill none, as Slack's opens none there; on
    /// the link the menu leads with Open Link and Copy Link Address; Edit and Delete only on one's own; Save to File… on
    /// the picture; a control-click the table keeps opens the same menu; Reply chosen in it replies to that message, and
    /// Copy Link Address copies the link's address.
    /// The linked message reads "see site now" with "site" the link, so its text is clicked on "see", at the line's start.
    /// Delete on one's own message shows only once the room's rules were read (`RoomCapabilitiesModel`), a read of its own
    /// that lands after the rows: the wait covers the read, never what it allows, so the items stay the assertions' to check.
    @Test func aSecondaryClickAnywhereOnAMessageOpensItsContextMenu() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Context", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused && window.timeline.roomRulesRead }
        let field = Self.hostInTheMainWindowsField(window)
        let table = window.timeline.table
        let rowView = { (id: String) -> TimelineRowView? in
            window.timeline.displayed.firstIndex { $0.id == Self.row(id) }.flatMap { table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView }
        }
        let linked = try #require(rowView("$linked"))
        let picture = try #require(rowView("$picture"))
        let mine = try #require(rowView("$mine"))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("context-menu-\(UUID().uuidString)"))
        linked.linkPasteboard = pasteboard
        let middle = { (rect: NSRect?, view: NSView) -> NSPoint? in rect.map { view.convert(NSPoint(x: $0.midX, y: $0.midY), to: nil) } }
        let link = try #require(linked.textView.regionElements(parent: linked).first)
        let linkFrame = window.window.convertFromScreen(link.accessibilityFrame())
        let places: [(String, NSPoint?, TimelineRowView)] = [
            ("text", linked.textFrames.last.map { linked.convert(NSPoint(x: $0.minX + 6, y: $0.midY), to: nil) }, linked),
            ("empty area", linked.convert(NSPoint(x: linked.bounds.maxX - 24, y: linked.bounds.midY), to: nil), linked),
            ("avatar", middle(linked.avatarFrame, linked), linked),
            ("link", NSPoint(x: linkFrame.midX, y: linkFrame.midY), linked),
            ("picture", middle(picture.mediaFrame, picture), picture),
            ("own message", middle(mine.textFrames.last, mine), mine),
        ]

        // Act
        var menus: [String: (hit: String, titles: [String])] = [:]
        var linkMenu: NSMenu?
        var linkedMenu: NSMenu?
        for (name, point, _) in places {
            let point = try #require(point, "no point for the \(name)")
            let found = Self.contextMenu(at: point, in: window)
            menus[name] = (found.hit, (found.menu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title))
            if name == "link" {
                linkMenu = found.menu
            } else if name == "text" {
                linkedMenu = found.menu
            }
        }
        let onReaction = Self.contextMenu(at: try #require(middle(linked.firstPillFrame, linked)), in: window)
        let control = Self.contextMenu(at: try #require(places[1].1), in: window, modifiers: .control)
        let reply = try #require(linkedMenu?.items.firstIndex { $0.title == L10n.actionReply() })
        linkedMenu?.performActionForItem(at: reply)
        let copyAddress = try #require(linkMenu?.items.firstIndex { $0.title == L10n.actionCopyLinkAddress() })
        linkMenu?.performActionForItem(at: copyAddress)
        let copied = pasteboard.string(forType: .string)
        let performed = window.actions.performed
        pasteboard.releaseGlobally()
        window.close()
        await store.release()

        // Assert
        let others = [L10n.actionReply(), L10n.messageMenuReplyInThread(), L10n.actionsMenuAddReaction(), L10n.messageMenuCopyLink(), L10n.messageMenuViewSource()]
        for (name, _, _) in places {
            let titles = menus[name]?.titles ?? []
            #expect(Set(others).isSubset(of: Set(titles)), "the \(name) (hit \(menus[name]?.hit ?? "-")): \(titles)")
        }
        #expect(onReaction.menu == nil, "the reaction (hit \(onReaction.hit)): \((onReaction.menu?.items ?? []).map(\.title))")
        for name in ["text", "empty area", "avatar", "link"] {
            let titles = menus[name]?.titles ?? []
            #expect(titles.contains(L10n.messageMenuCopy()) && !titles.contains(L10n.actionsMenuEditMessage()) && !titles.contains(L10n.messageMenuDelete()), "the \(name): \(titles)")
        }
        #expect(Array((menus["link"]?.titles ?? []).prefix(2)) == [L10n.actionOpenLink(), L10n.actionCopyLinkAddress()], "\(menus["link"]?.titles ?? [])")
        #expect(menus["text"]?.titles.contains(L10n.actionOpenLink()) == false)
        #expect(menus["picture"]?.titles.contains(L10n.messageMenuSaveToFile()) == true, "\(menus["picture"]?.titles ?? [])")
        #expect(
            menus["own message"].map { $0.titles.contains(L10n.actionsMenuEditMessage()) && $0.titles.contains(L10n.messageMenuDelete()) } == true,
            "\(menus["own message"]?.titles ?? [])")
        #expect(control.menu.map { Set(others).isSubset(of: Set($0.items.map(\.title))) } == true, "control-click (hit \(control.hit))")
        #expect(performed == [PerformedAction(action: .reply, row: Self.row("$linked"))])
        #expect(copied == "https://example.org/x")
        #expect(field.isFlipped && window.window.contentView === field)
    }
}
