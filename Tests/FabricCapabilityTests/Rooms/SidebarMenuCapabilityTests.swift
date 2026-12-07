import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The sidebar's context menus through the app as it ships (DESIGN.md 3.4.5; the owner's report that right-clicking a
/// conversation does nothing): a right mouse down and a Control-click, routed as AppKit routes them (the main window's
/// hit test at the event's point, then `menu(for:)` up the responders), reach a room row's menu, a direct message row's,
/// a section header's and the rail's space menu; Mark as Read moves Alice's
/// receipt and read marker at tuwunel to the room's newest message, its thread included, and the badge stays cleared
/// after the next sync; Tags › tags the room at tuwunel, and Conversation › Tags › and the header's ⋯ copy list the same
/// tags from the same source.
///
/// Breakage (recorded 2026-11-13): the rows without a menu, as before these tests (a right-click opened nothing): no view
/// under the click answers a menu.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarMenuCapabilityTests {
    /// Bob's room has his message and a thread reply under it, both unread for Alice, who looks at another room. A
    /// right-click on the room's row opens its menu in Slack's order; Mark as Read puts Alice's unthreaded receipt and
    /// her read marker at tuwunel on Bob's newest event, tuwunel counts no unread notification, and the row's badge
    /// clears and stays cleared after another sync.
    @Test(arguments: HomeserverKind.allCases)
    func rightClickMarkAsReadReachesTheServer(_ homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await bob.sendText("Offsite agenda", to: room)
            let reply = try await bob.replyInThread(of: root, latest: root, with: "Room booked", in: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.settle("Plans unread in the list") { Self.unread(room, in: session) }

            // Act
            let menu = try await app.contextMenu(ofRoom: room)
            let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            try await app.choose("Mark as read", in: menu)
            try await app.settle("Alice's receipt at tuwunel", untilAsync: {
                (try? await scenario.server.served(room, as: alice))?.receipts.contains { $0.user == alice.userID } == true
            })
            try await app.settle("the badge cleared") { !Self.unread(room, in: session) }
            _ = try await bob.sendText("Elsewhere", to: quiet)
            try await app.settle("the next sync in") { (try? app.shownMessages().contains { $0.text == "Elsewhere" }) == true }

            // Assert
            let served = try await scenario.server.served(room, as: alice)
            let fullyRead = try await AccountStateCapabilityTests.roomData("m.fully_read", of: alice, in: room, through: app)
            #expect(Array(titles.prefix(5)) == ["Room details", "Copy", "Star room", "Mark as read", "Tags"])
            #expect(titles.last == "Leave room")
            #expect(served.receipts.filter { $0.user == alice.userID } == [CapabilityReceipt(user: alice.userID, event: reply, thread: nil)])
            #expect(served.notifications == 0)
            #expect(fullyRead["event_id"] as? String == reply.rawValue)
            #expect(!Self.unread(room, in: session))
        }
    }

    /// Alice turned Send Read Receipts off for Plans (the details' switch, kept on this Mac): Mark as Read from the row's
    /// menu still reads the room at tuwunel, through a private receipt and the read marker, and Bob sees no receipt of
    /// hers there.
    ///
    /// Breakage (recorded 2026-11-13): Mark as Read read only the account's receipt choice, so it sent Bob a public
    /// receipt in a conversation whose switch was off.
    @Test func markAsReadSendsNoPublicReceiptWhereTheConversationsSwitchIsOff() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Offsite agenda", to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.settle("Plans unread in the list") { Self.unread(room, in: session) }
            try app.window.parts.conversations.set(.readReceipts, of: room, account: session.surface.key, to: false)

            // Act
            let menu = try await app.contextMenu(ofRoom: room)
            try await app.choose("Mark as read", in: menu)
            try await app.settle("Plans read at tuwunel", untilAsync: {
                let served = try? await scenario.server.served(room, as: alice)
                let fullyRead = try? await AccountStateCapabilityTests.roomData("m.fully_read", of: alice, in: room, through: app)
                return served?.notifications == 0 && fullyRead?["event_id"] as? String == message.rawValue
            })

            // Assert
            let seenByBob = try await scenario.server.served(room, as: bob.account)
            let seenByAlice = try await scenario.server.served(room, as: alice)
            #expect(!seenByBob.receipts.contains { $0.user == alice.userID })
            #expect(!seenByAlice.receipts.contains { $0.user == alice.userID })
            #expect(seenByAlice.notifications == 0)
            #expect(!Self.unread(room, in: session))
        }
    }

    /// A Control-click opens the same menu on a room row; a direct message row has its menu; the Direct messages
    /// header's menu offers its heading and Start direct message, then Mark All as Read while one of its conversations is unread, which reads
    /// both at tuwunel; a right-click on a space in the rail opens the space's menu.
    @Test func controlClickHeaderAndRailMenusOpenAndAct() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let space = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Team", isSpace: true))
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let withBob = try await app.startDirectMessage(with: bob.user)
            let withCarol = try await app.startDirectMessage(with: carol.user)
            try await app.open(room)
            _ = try await bob.join(withBob.rawValue)
            _ = try await carol.join(withCarol.rawValue)
            _ = try await bob.sendText("Hi", to: withBob)
            _ = try await carol.sendText("Hello", to: withCarol)
            try await app.settle("both direct messages unread") { Self.unread(withBob, in: session) && Self.unread(withCarol, in: session) }

            // Act
            let controlMenu = try await app.contextMenu(ofRoom: room, control: true)
            let directMenu = try await app.contextMenu(ofRoom: withBob)
            let headerMenu = try await app.contextMenu(ofHeader: .directMessages)
            let headerTitles = headerMenu.items.map(\.title)
            try await app.choose("Mark all as read", in: headerMenu)
            try await app.settle("both direct messages read") { !Self.unread(withBob, in: session) && !Self.unread(withCarol, in: session) }
            try await app.settle("Alice's receipts in both at tuwunel", untilAsync: {
                let bobs = (try? await scenario.server.served(withBob, as: alice))?.receipts.contains { $0.user == alice.userID } == true
                let carols = (try? await scenario.server.served(withCarol, as: alice))?.receipts.contains { $0.user == alice.userID } == true
                return bobs && carols
            })
            let railMenu = try await app.contextMenu(ofSpace: space)

            // Assert
            #expect(controlMenu.items.contains { $0.title == "Mark as unread" })
            #expect(directMenu.items.contains { $0.title == "Mark as read" })
            #expect(headerTitles == ["Direct messages", "Start direct message", "", "Mark all as read"])
            #expect(try await scenario.server.served(withBob, as: alice).notifications == 0)
            #expect(try await scenario.server.served(withCarol, as: alice).notifications == 0)
            #expect(!railMenu.items.isEmpty)
        }
    }

    /// Tags › New Tag… on a room row opens its own sheet, whose Name typed and confirmed tags the room "u.Work" at
    /// tuwunel (C-270); Conversation › Tags › and the header's ⋯ copy
    /// then list Work checked for the shown room; choosing it in Conversation › Tags › takes the tag off at tuwunel, and
    /// the row's Tags › lists it unchecked after the next sync.
    @Test func tagsFromTheRowMenuBarAndHeaderReachTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window

            // Act
            let menu = try await app.contextMenu(ofRoom: room)
            let tags = try #require(menu.items.first { $0.title == "Tags" }?.submenu)
            try await app.choose("New tag…", in: tags)
            try await app.settle("the New Tag sheet") { if let form = window.form, case .newTag = form.kind { true } else { false } }
            let sheet = try #require(window.form?.window)
            sheet.contentView?.layoutSubtreeIfNeeded()
            let name = try #require(firstEditableField(in: sheet.contentView))
            await app.act { name.setAccessibilityValue("Work") }
            await app.act { _ = name.accessibilityPerformConfirm() }
            try await app.settle("u.Work at tuwunel", untilAsync: { (try? await Self.tags(of: room, alice, app))?.contains("u.Work") == true })
            try await app.settle("Work in Conversation › Tags") { Self.barTags(window).contains { $0.title == "Work" && $0.state == .on } }
            let headerTags = window.headerMenu()?.items.first { $0.title == "Tags" }?.submenu?.items.map { ($0.title, $0.state) } ?? []
            let barWork = try #require(Self.barTags(window).first { $0.title == "Work" })
            let bar = window.menuBar.tagsMenu
            await app.act { bar.performActionForItem(at: bar.index(of: barWork)) }
            try await app.settle("u.Work gone at tuwunel", untilAsync: { (try? await Self.tags(of: room, alice, app))?.contains("u.Work") == false })
            try await app.settle("Work unchecked in the row's Tags") {
                let rowTags = (try? Self.rowTags(of: room, in: app)) ?? []
                return rowTags.contains { $0.title == "Work" && $0.state == .off } || !rowTags.contains { $0.title == "Work" }
            }

            // Assert
            #expect(headerTags.contains { $0.0 == "Work" && $0.1 == .on })
            #expect(try await !Self.tags(of: room, alice, app).contains("u.Work"))
        }
    }

    /// VoiceOver's actions on a room row are its menu's items, a submenu's by "Copy: …", never its headings; its Mark as Read puts Alice's receipt
    /// at tuwunel on Bob's message and clears the badge.
    @Test func voiceOverActionsOfARowActAsItsMenu() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Offsite agenda", to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.settle("Plans unread in the list") { Self.unread(room, in: session) }
            let menu = try await app.contextMenu(ofRoom: room)

            // Act
            let actions = try Self.voiceOverActions(of: room, in: app)
            let markAsRead = try #require(actions.first { $0.name == "Mark as read" })
            await app.act { _ = markAsRead.handler?() }
            try await app.settle("Alice's receipt at tuwunel", untilAsync: {
                (try? await scenario.server.served(room, as: alice))?.receipts.contains { $0.user == alice.userID && $0.event == message } == true
            })

            // Assert
            let names = actions.map(\.name)
            #expect(
                Array(names.prefix(6)) == [
                    "Room details: View room details", "Room details: Search in room", "Copy: Copy name", "Copy: Copy link", "Star room", "Mark as read",
                ])
            #expect(names.contains("More options: Move to low priority"))
            #expect(names.last == menu.items.last?.title)
            #expect(!names.contains("Notify you about…"))
            #expect(names.contains("Tags: New tag…"))
            #expect(!Self.unread(room, in: session))
        }
    }

    /// The first click on Fabric's window while it is not the key window acts: the view AppKit hit-tests under a room
    /// row, a direct message row, a section header and a rail tile is that row, header or tile itself and accepts the
    /// first mouse; the table lets a row or header take the mouse-down, and that mouse-down, sent to it as the window
    /// sends it, opens the row's conversation or collapses the section. A rail tile is a button, which takes its own
    /// click. No click goes through the window: the table's mouse tracking never returns in a test.
    @Test func firstClickOnARowActsWhileTheWindowIsInactive() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let space = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Team", isSpace: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(quiet)
            let withBob = try await app.startDirectMessage(with: bob.user)
            try await app.open(quiet)

            let session = try app.session
            let main = try app.window.window
            #expect(main?.isKeyWindow == false)

            // Act
            let roomAccepts = try await app.firstMouse(ofRoom: room)
            try await app.settle("Plans opened by its first click") { session.shownRoom == room }
            let directAccepts = try await app.firstMouse(ofRoom: withBob)
            try await app.settle("Bob's conversation opened by its first click") { session.shownRoom == withBob }
            let headerAccepts = try await app.firstMouse(ofHeader: .directMessages)
            let collapsed = session.list.collapsed.contains(.directMessages)
            let railAccepts = try await app.firstMouse(ofSpace: space)

            // Assert
            #expect(roomAccepts)
            #expect(directAccepts)
            #expect(headerAccepts)
            #expect(collapsed)
            #expect(railAccepts)
        }
    }

    /// The VoiceOver actions of `room`'s row as the row's accessibility element answers them.
    static func voiceOverActions(of room: RoomId, in app: CapabilityApp) throws -> [NSAccessibilityCustomAction] {
        let session = try app.session
        guard let index = session.list.rows.firstIndex(where: { if case .room(let item, _) = $0 { item.id == room } else { false } }),
            let row = session.list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView
        else {
            return []
        }
        return row.pressTarget.accessibilityCustomActions() ?? []
    }

    /// Whether the list draws `room` with an unread badge.
    static func unread(_ room: RoomId, in session: AccountSession) -> Bool {
        switch session.listModel.content.items.first(where: { $0.id == room })?.badge {
        case .highlight?, .notify?, .quiet?, .markedUnread?: true
        default: false
        }
    }

    /// The tags of `room` in `account`'s account data at tuwunel.
    static func tags(of room: RoomId, _ account: TestAccount, _ app: CapabilityApp) async throws -> Set<String> {
        let data = try await AccountStateCapabilityTests.roomData("m.tag", of: account, in: room, through: app)
        return Set((data["tags"] as? [String: Any])?.keys.map { $0 } ?? [])
    }

    /// Conversation › Tags › as it opens.
    static func barTags(_ window: MainWindowController) -> [NSMenuItem] {
        let menu = window.menuBar.tagsMenu
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items
    }

    /// The row's Tags › as its menu builds it now.
    static func rowTags(of room: RoomId, in app: CapabilityApp) throws -> [NSMenuItem] {
        let session = try app.session
        guard let row = session.list.rows.first(where: { if case .room(let item, _) = $0 { item.id == room } else { false } }) else {
            return []
        }
        return session.list.rowMenu(row)?.items.first { $0.title == "Tags" }?.submenu?.items ?? []
    }
}

extension CapabilityApp {
    /// The menu a right-click (or, with `control`, a Control-click) at the middle of `room`'s row in the sidebar opens;
    /// fails when no view under the click answers one.
    func contextMenu(ofRoom room: RoomId, control: Bool = false) async throws -> NSMenu {
        let session = try session
        try await settle("\(room.rawValue)'s row") { session.list.rows.contains { if case .room(let item, _) = $0 { item.id == room } else { false } } }
        guard let index = session.list.rows.firstIndex(where: { if case .room(let item, _) = $0 { item.id == room } else { false } }) else {
            throw CapabilityFailure.noForm("\(room.rawValue)'s row")
        }
        return try await contextMenu(atRow: index, of: session.list.table, control: control)
    }

    /// Right-clicks the header of `section` with real mouse events; its menu.
    func contextMenu(ofHeader section: SidebarSectionID) async throws -> NSMenu {
        let session = try session
        guard let index = session.list.rows.firstIndex(where: { if case .header(let header) = $0 { header.section == section } else { false } }) else {
            throw CapabilityFailure.noForm("the \(section) header")
        }
        return try await contextMenu(atRow: index, of: session.list.table, control: false)
    }

    /// Right-clicks `space`'s tile in the rail with real mouse events; its menu.
    func contextMenu(ofSpace space: RoomId) async throws -> NSMenu {
        let session = try session
        try await settle("the space's tile") { session.rail.displayed.contains { $0.id == space } }
        let content = try self.window.window?.contentView
        content?.layoutSubtreeIfNeeded()
        guard let tile = content?.descendants(of: NSView.self).first(where: { $0.menu != nil && $0.accessibilityLabel()?.contains("Team") == true }) else {
            throw CapabilityFailure.noForm("the space's tile")
        }
        return try await contextMenu(at: NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), in: tile, control: false)
    }

    /// Opens the menu of the table's row `index` with real mouse events.
    private func contextMenu(atRow index: Int, of table: NSTableView, control: Bool) async throws -> NSMenu {
        try self.window.window?.contentView?.layoutSubtreeIfNeeded()
        table.scrollRowToVisible(index)
        let rect = table.rect(ofRow: index)
        return try await contextMenu(at: NSPoint(x: rect.midX, y: rect.midY), in: table, control: control)
    }

    /// The menu AppKit opens for a right mouse down (or, with `control`, a Control-click) at `point` of `view`, found
    /// the way AppKit routes the event: the main window's content view hit-tests the event's point, and the view hit,
    /// then each next responder, is asked `menu(for:)` until one answers, as `NSView.rightMouseDown(with:)` passes the
    /// event up, or the card a view opened in its place. The menu is not popped: AppKit's tracking loop never returns in a test.
    private func contextMenu(at point: NSPoint, in view: NSView, control: Bool) async throws -> NSMenu {
        guard let window = try self.window.window, let content = window.contentView else {
            throw CapabilityFailure.noForm("the main window")
        }
        let location = view.convert(point, to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: control ? .leftMouseDown : .rightMouseDown, location: location, modifierFlags: control ? [.control] : [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1)
        else {
            throw CapabilityFailure.noForm("a mouse event")
        }
        // The content view fills the window from its origin, so the event's window point is in its superview's
        // coordinates, which `hitTest(_:)` takes.
        guard let hit = content.hitTest(location) else {
            throw CapabilityFailure.notShown("anything under the click")
        }
        // The views the event passes up through, the hit view first: its ancestors, each deeper one before the one
        // holding it, as `rightMouseDown(with:)` hands the event to the next responder.
        let chain = ([content] + content.descendants(of: NSView.self)).filter { hit.isDescendant(of: $0) }
            .sorted { $0.isDescendant(of: $1) && $0 !== $1 }
        // A sidebar row opens Slack's card in the window and answers nil; its menu is the card's, closed again here.
        MenuCard.showing(in: window)?.close(.cancelled)
        for viewHit in chain {
            if let menu = viewHit.menu(for: event) {
                return menu
            }
            if let card = MenuCard.showing(in: window) {
                card.close(.cancelled)
                return card.view.cardMenu
            }
        }
        throw CapabilityFailure.notShown("a context menu for a \(control ? "Control-click" : "right-click") on \(String(describing: Swift.type(of: hit)))")
    }

    /// Whether the view AppKit hit-tests under the middle of `room`'s row accepts the first mouse of an inactive window.
    func firstMouse(ofRoom room: RoomId) async throws -> Bool {
        let session = try session
        try await settle("\(room.rawValue)'s row") { session.list.rows.contains { $0.item?.id == room } }
        guard let index = session.list.rows.firstIndex(where: { $0.item?.id == room }) else {
            throw CapabilityFailure.noForm("\(room.rawValue)'s row")
        }
        return try firstMouse(atRow: index, of: session.list.table)
    }

    /// Whether the view AppKit hit-tests under `section`'s header accepts the first mouse.
    func firstMouse(ofHeader section: SidebarSectionID) async throws -> Bool {
        let session = try session
        guard let index = session.list.rows.firstIndex(where: { if case .header(let header) = $0 { header.section == section } else { false } }) else {
            throw CapabilityFailure.noForm("the \(section) header")
        }
        return try firstMouse(atRow: index, of: session.list.table)
    }

    /// Whether the view AppKit hit-tests under `space`'s rail tile accepts the first mouse.
    func firstMouse(ofSpace space: RoomId) async throws -> Bool {
        let session = try session
        try await settle("the space's tile") { session.rail.displayed.contains { $0.id == space } }
        let content = try self.window.window?.contentView
        content?.layoutSubtreeIfNeeded()
        guard let tile = content?.descendants(of: RailTileButton.self).first(where: { $0.accessibilityLabel()?.contains("Team") == true }) else {
            throw CapabilityFailure.noForm("the space's tile")
        }
        return try firstMouse(at: NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), in: tile)
    }

    /// Whether the view hit-tested under the table's row `index` accepts the first mouse.
    private func firstMouse(atRow index: Int, of table: NSTableView) throws -> Bool {
        try self.window.window?.contentView?.layoutSubtreeIfNeeded()
        table.scrollRowToVisible(index)
        let rect = table.rect(ofRow: index)
        return try firstMouse(at: NSPoint(x: rect.midX, y: rect.midY), in: table)
    }

    /// Whether the view the main window's content view hit-tests at `point` of `view` is a row, a section header or a
    /// rail tile itself and accepts the first mouse of a left mouse down there, as AppKit asks it before passing the click
    /// of an inactive window on; in a table, whether the table lets that view take the mouse-down, which is then sent to
    /// it.
    private func firstMouse(at point: NSPoint, in view: NSView) throws -> Bool {
        guard let window = try self.window.window, let content = window.contentView else {
            throw CapabilityFailure.noForm("the main window")
        }
        let location = view.convert(point, to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            let hit = content.hitTest(location)
        else {
            throw CapabilityFailure.notShown("anything under the click")
        }
        let itself = hit is RoomListRowView || hit is SidebarSectionHeaderView || hit is RailTileButton
        guard itself, hit.acceptsFirstMouse(for: event) else {
            return false
        }
        if let table = view as? NSTableView {
            guard table.validateProposedFirstResponder(hit, for: event) else {
                return false
            }
            hit.mouseDown(with: event)
        }
        return true
    }

    /// Chooses the item titled `title` of `menu`, as a click on it does.
    func choose(_ title: String, in menu: NSMenu) async throws {
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            throw CapabilityFailure.noForm("\(title) in \(menu.items.map(\.title))")
        }
        await act { menu.performActionForItem(at: index) }
    }
}

/// The first editable text field under `view`: the New Tag sheet's Name.
@MainActor
private func firstEditableField(in view: NSView?) -> NSTextField? {
    guard let view else {
        return nil
    }
    if let field = view as? NSTextField, field.isEditable {
        return field
    }
    return view.subviews.lazy.compactMap { firstEditableField(in: $0) }.first
}
