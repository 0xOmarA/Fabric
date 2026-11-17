import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What is left of the sidebar's row actions after the row menu (DESIGN.md 3.4.5 to 3.4.7, C70), through the app as it
/// ships against tuwunel: Copy Link to Conversation shows the "Link copied" toast; a row dragged into Favourites lands
/// between its neighbours with the order tuwunel stores, with the drop look over the section that takes it and the
/// refusing sections at 50 percent, and a favourite dragged onto Rooms loses `m.favourite`; a row's swipes are its
/// menu's items, and none shows while the window is not the key window; a removed row's menu offers Forget, and where
/// the server forgets with the removal it offers Remove from List…, which takes the row out of the list after its
/// alert.
///
/// Drags are played through the list's own table delegate with a scripted dragging info whose pasteboard holds what
/// the list wrote for the lifted row: no drag session runs and nothing is drawn on screen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarRowActionsCapabilityTests {
    /// Copy Link to Conversation from a row's menu puts the room's link on the window's pasteboard and shows the "Link
    /// copied" toast over the conversation card (C70).
    ///
    /// Breakage (recorded 2026-11-15): the copy showed nothing, so the person could not tell it had happened.
    @Test func copyLinkToConversationShowsTheLinkCopiedToast() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            let pasteboard = NSPasteboard.withUniqueName()
            window.pane.pasteboard = pasteboard
            defer { pasteboard.releaseGlobally() }

            // Act
            let menu = try await app.contextMenu(ofRoom: room)
            try await app.choose("Copy Link to Conversation", in: menu)
            try await app.settle("the link copied") { pasteboard.string(forType: .string) != nil }
            try await app.settle("the toast shown") { window.toasts.showing != nil }

            // Assert
            #expect(pasteboard.string(forType: .string)?.hasPrefix("https://matrix.to/#/") == true)
            #expect(window.toasts.showing?.toast == .linkCopied)
            #expect(window.toasts.showing?.label.stringValue == "Link copied")
        }
    }

    /// Alice adds Alpha, then Beta, to Favourites from their rows' menus (orders 0.5 and 0.75 at tuwunel); Gamma stays in
    /// Rooms. Lifting Gamma dims its row and the Rooms section, which refuses it; over Beta's row the Favourites section
    /// takes the `listDropTarget` fill with the insertion line at Beta's top, and the fill goes when the drag leaves the
    /// list; dropped there, tuwunel stores Gamma's `m.favourite` at 0.625, between the two. A drop of Quiet (in Rooms)
    /// back onto Rooms is refused with no look. Alpha dragged onto the Rooms header loses `m.favourite` at tuwunel. Once
    /// the drag ends every row is at full strength again. The list may keep the favourites in their arrival order while
    /// it holds keyboard focus (3.4's frozen order); the drop's order comes from the stored orders, whatever the rows
    /// show.
    @Test func dragBetweenSectionsWritesTagsAtTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let first = try await bob.createRoom(named: "Alpha", members: [alice])
            let second = try await bob.createRoom(named: "Beta", members: [alice])
            let moved = try await bob.createRoom(named: "Gamma", members: [alice])
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.choose("Add to Favourites", in: try await app.contextMenu(ofRoom: first))
            try await app.settle("Alpha's favourite order at tuwunel", untilAsync: {
                (try? await Self.order(of: first, under: "m.favourite", alice, app)) == 0.5
            })
            try await app.choose("Add to Favourites", in: try await app.contextMenu(ofRoom: second))
            try await app.settle("Beta's favourite order at tuwunel", untilAsync: {
                (try? await Self.order(of: second, under: "m.favourite", alice, app)) == 0.75
            })
            let list = session.list
            try await app.settle("both favourites listed") {
                Self.index(of: first, in: .favourites, list) != nil && Self.index(of: second, in: .favourites, list) != nil
                    && Self.index(of: moved, in: .rooms, list) != nil
            }
            try app.window.window?.contentView?.layoutSubtreeIfNeeded()

            // Act
            let lift = try #require(Self.index(of: moved, in: .rooms, list))
            let drag = try Self.lift(lift, of: list)
            let roomsHeader = try #require(Self.header(.rooms, list))
            let liftedAlpha = list.table.rowView(atRow: lift, makeIfNecessary: false)?.alphaValue
            let refusingAlpha = list.table.rowView(atRow: roomsHeader, makeIfNecessary: false)?.alphaValue
            let beta = try #require(Self.index(of: second, in: .favourites, list))
            let overBeta = list.tableView(list.table, validateDrop: drag, proposedRow: beta, proposedDropOperation: .above)
            let fill = list.dropFeedback.target
            let line = list.dropFeedback.line
            let lastFavourite = try #require(list.rows.lastIndex { if case .room(_, .favourites) = $0 { true } else { false } })
            let favouritesRect = list.table.rect(ofRow: try #require(Self.header(.favourites, list))).union(list.table.rect(ofRow: lastFavourite))
            let shownFill = (hidden: fill.isHidden, frame: fill.frame, colour: fill.layer?.backgroundColor)
            let shownLine = (hidden: line.isHidden, midY: line.frame.midY, height: line.frame.height)
            let betaTop = list.table.rect(ofRow: beta).minY
            list.table.draggingExited(drag)
            let fillAfterExit = fill.isHidden
            _ = list.tableView(list.table, validateDrop: drag, proposedRow: beta, proposedDropOperation: .above)
            let dropped = list.tableView(list.table, acceptDrop: drag, row: beta, dropOperation: .above)
            list.endDrag()
            drag.release()
            try await app.settle("Gamma's favourite order at tuwunel", untilAsync: {
                (try? await Self.order(of: moved, under: "m.favourite", alice, app)) == 0.625
            })
            let restored = (0..<list.table.numberOfRows).compactMap { list.table.rowView(atRow: $0, makeIfNecessary: false)?.alphaValue }
            let quietRow = try #require(Self.index(of: quiet, in: .rooms, list))
            let refusedDrag = try Self.lift(quietRow, of: list)
            let refused = list.tableView(
                list.table, validateDrop: refusedDrag, proposedRow: try #require(Self.header(.rooms, list)), proposedDropOperation: .on)
            let refusedFill = fill.isHidden
            list.endDrag()
            refusedDrag.release()
            let alpha = try #require(Self.index(of: first, in: .favourites, list))
            let outDrag = try Self.lift(alpha, of: list)
            let roomsAgain = try #require(Self.header(.rooms, list))
            let out = list.tableView(list.table, validateDrop: outDrag, proposedRow: roomsAgain, proposedDropOperation: .on)
            let outDropped = list.tableView(list.table, acceptDrop: outDrag, row: roomsAgain, dropOperation: .on)
            list.endDrag()
            outDrag.release()
            try await app.settle("Alpha's favourite gone at tuwunel", untilAsync: {
                (try? await SidebarMenuCapabilityTests.tags(of: first, alice, app))?.contains("m.favourite") == false
            })

            // Assert
            #expect(liftedAlpha == 0.5)
            #expect(refusingAlpha == 0.5)
            #expect(overBeta == .move)
            #expect(!shownFill.hidden)
            #expect(shownFill.frame == favouritesRect)
            #expect(shownFill.colour != nil)
            #expect(!shownLine.hidden)
            #expect(shownLine.midY == betaTop)
            #expect(shownLine.height == 2)
            #expect(fillAfterExit)
            #expect(dropped)
            #expect(try await Self.order(of: moved, under: "m.favourite", alice, app) == 0.625)
            #expect(restored.allSatisfy { $0 == 1 })
            #expect(refused == [])
            #expect(refusedFill)
            #expect(out == .move)
            #expect(outDropped)
            #expect(try await !SidebarMenuCapabilityTests.tags(of: first, alice, app).contains("m.favourite"))
        }
    }

    /// An unread room's swipes are its menu's: Mark as Read on the leading edge, Hide Alerts and Leave on the trailing
    /// one, Leave destructive, Mark as Read in `systemBlue`; the list offers none of them while its window is not the
    /// key window (a swipe over Fabric while another app is active does nothing); Mark as Read from the swipe puts
    /// Alice's receipt at tuwunel on Bob's message.
    @Test func swipesAreTheMenusItemsAndNeedTheKeyWindow() async throws {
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
            try await app.settle("Plans unread in the list") { SidebarMenuCapabilityTests.unread(room, in: session) }
            let list = session.list
            let index = try #require(Self.index(of: room, in: .rooms, list))
            let row = list.rows[index]

            // Act
            let keyWindow = try app.window.window?.isKeyWindow
            let shownLeading = list.swipeActions(forRow: index, edge: .leading)
            let shownTrailing = list.tableView(list.table, rowActionsForRow: index, edge: .trailing)
            let swipes = list.rowSwipes(row)
            let actions = swipes.map { $0.rowAction() }
            let markRead = try #require(swipes.first { $0.kind == .markRead })
            await app.act { markRead.perform() }
            try await app.settle("Alice's receipt at tuwunel", untilAsync: {
                (try? await scenario.server.served(room, as: alice))?.receipts.contains { $0.user == alice.userID && $0.event == message } == true
            })

            // Assert
            #expect(keyWindow == false)
            #expect(shownLeading.isEmpty)
            #expect(shownTrailing.isEmpty)
            #expect(swipes.map(\.kind) == [.markRead, .hideAlerts, .leave])
            #expect(swipes.map(\.kind.edge) == [.leading, .trailing, .trailing])
            #expect(actions.map(\.title) == ["Mark as Read", "Hide Alerts", "Leave"])
            #expect(actions.map(\.style) == [.regular, .regular, .destructive])
            #expect(actions.first?.backgroundColor == .systemBlue)
            #expect(actions.dropFirst().first?.backgroundColor == .systemIndigo)
            #expect(actions.first?.image != nil)
        }
    }

    /// Bob removes Alice from Plans: her row is held, with Copy Link to Conversation and Forget Conversation…, since
    /// tuwunel does not forget a room with a removal.
    @Test func removedRowOffersForgetWhereTheServerKeepsTheRoom() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.settle("Plans listed") { session.list.rows.contains { $0.item?.id == room } }

            // Act
            try await bob.remove(alice.userID, from: room)
            try await app.settle("Plans held") { Self.held(room, in: session) }
            let menu = try await app.contextMenu(ofRoom: room)

            // Assert
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Copy Link to Conversation", "Forget Conversation…"])
        }
    }

    /// The same removal where the server's `/capabilities` says it forgets with the leave, kick or ban
    /// (`m.forget_forced_upon_leave` enabled, put in tuwunel's answer by the listener): the held row offers Remove from
    /// List… in Forget's place; its alert asks "Remove “Plans” from the List?", and Remove takes the row out of the list,
    /// where it stays after the next sync.
    @Test func removedRowOffersRemoveFromListWhereTheServerForgets() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(
                .exactPath("/_matrix/client/v3/capabilities"), .rewrite([.insert(path: "capabilities/m.forget_forced_upon_leave", value: ["enabled": true])]))
            let session = try await app.signIn(alice)
            try await app.open(quiet)
            try await app.settle("Plans listed") { session.list.rows.contains { $0.item?.id == room } }
            try await bob.remove(alice.userID, from: room)
            try await app.settle("Plans held") { Self.held(room, in: session) }

            // Act
            let menu = try await app.contextMenu(ofRoom: room)
            try await app.choose("Remove from List…", in: menu)
            try await app.settle("Plans gone from the list") { !session.list.rows.contains { $0.item?.id == room } }
            _ = try await bob.sendText("Elsewhere", to: quiet)
            try await app.settle("the next sync in") { (try? app.shownMessages().contains { $0.text == "Elsewhere" }) == true }

            // Assert
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Copy Link to Conversation", "Remove from List…"])
            #expect(app.prompts.confirmations.last?.message == "Remove “\u{2068}Plans\u{2069}” from the List?")
            #expect(!session.list.rows.contains { $0.item?.id == room })
        }
    }

    // MARK: Support

    /// Whether the list holds `room` as a held row.
    static func held(_ room: RoomId, in session: AccountSession) -> Bool {
        session.list.rows.contains { row in
            guard let item = row.item, item.id == room, case .held = item.standing else {
                return false
            }
            return true
        }
    }

    /// The table row of `room` in `section`.
    static func index(of room: RoomId, in section: SidebarSectionID, _ list: RoomListViewController) -> Int? {
        list.rows.firstIndex { $0.id == .room(room, section) }
    }

    /// The table row of `section`'s header.
    static func header(_ section: SidebarSectionID, _ list: RoomListViewController) -> Int? {
        list.rows.firstIndex { $0.id == .header(section) }
    }

    /// Lifts the row `index` as AppKit does when a drag starts: the list's pasteboard item for it, on a scripted
    /// drag's own pasteboard, the table as its source.
    static func lift(_ index: Int, of list: RoomListViewController) throws -> ScriptedDrag {
        let writer = try #require(list.tableView(list.table, pasteboardWriterForRow: index) as? NSPasteboardItem)
        let drag = ScriptedDrag()
        drag.source = list.table
        drag.draggingPasteboard.clearContents()
        drag.draggingPasteboard.writeObjects([writer])
        return drag
    }

    /// The order `room` carries under `tag` in Alice's `m.tag` at tuwunel.
    static func order(of room: RoomId, under tag: String, _ account: TestAccount, _ app: CapabilityApp) async throws -> Double? {
        let data = try await AccountStateCapabilityTests.roomData("m.tag", of: account, in: room, through: app)
        return ((data["tags"] as? [String: Any])?[tag] as? [String: Any])?["order"] as? Double
    }
}
