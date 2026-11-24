import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// The Dock through the production composition (DESIGN.md 3.28, PN 1.11.2): the badge and the menu read the signed-in
/// account's store, and the menu's items act on the main window.
///
/// Weaker oracle than the row's tuwunel checks: the highlight and notify records are written as the notify ledger writes
/// them (`notify_history` rows), not decided from pushed events, and the Mentions view's own list is W14.4's, so the
/// check stops at the rail's Mentions tab being chosen. A scene signs in one account, so the menu's two-account cases
/// are DockMenuTests' over the menu's facts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DockCompositionTests {
    /// The space the window is scoped to.
    nonisolated static let space = try! RoomId("!space:fabric.test")

    /// Two of three group conversations hold a message that notifies and no mention, so the badge is Slack's dot and is
    /// set on the tile. The menu
    /// lists the conversations with highlight records newest first, one outside the window's space scope included, and
    /// not the newer record of a room whose rule only notifies. With the window closed, Show All Mentions activates
    /// Fabric, brings the window forward and chooses the rail's Mentions tab; on return to Home the list shows the whole
    /// account (3.5.1: Home lights Home, never the space it was scoped to), and Unread is kept when it was on (3.5.6).
    @Test func dockShowAllMentionsOpensTheMentionsList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, unreadIn: [0, 1], space: "Design", spaceChildren: [0]) { scene, account in
            try await DockSeeds.record(.highlight, of: "$m0-0:fabric.test", in: try RoomId("!room0:fabric.test"), at: 1_700_000_100_000, scene: scene, account: account.key)
            try await DockSeeds.record(.highlight, of: "$m1-0:fabric.test", in: try RoomId("!room1:fabric.test"), at: 1_700_000_200_000, scene: scene, account: account.key)
            try await DockSeeds.record(.notify, of: "$m2-x:fabric.test", in: try RoomId("!room2:fabric.test"), at: 1_700_000_300_000, scene: scene, account: account.key)
        }
        let dock = try #require(open.composition.dock)
        let session = open.session
        await open.scene.settle { dock.badge == .activity && dock.accounts.first?.mentions.count == 2 && !session.rail.displayed.isEmpty }
        let shown = (dock.tile as? RecordedDockTile)?.shown
        session.selectSpace(.one)
        let scoped = session.listModel.filter
        let activations = open.scene.activations.count
        let newMessage = open.window.canPerform(.newMessage)
        let menu = dock.menu()
        let showAll = try #require(menu.items.first { $0.title == "Show All Mentions" })
        guard case .offscreen(let surfaces) = open.window.parts.presentation else {
            Issue.record("the scene's window is on screen")
            await open.close()
            return
        }
        open.window.window?.close()

        // Act
        let sent = NSApplication.shared.sendAction(try #require(showAll.action), to: showAll.target, from: showAll)
        let chosen = open.window.shell.rail.chosenTab
        Self.chooseHome(in: open)
        let backHome = (filter: session.listModel.filter, tab: open.window.shell.rail.chosenTab, ring: session.rail.chosen)
        session.listModel.setFilter(.unread)
        let again = dock.menu().items.first { $0.title == "Show All Mentions" }
        if let again, let action = again.action {
            _ = NSApplication.shared.sendAction(action, to: again.target, from: again)
        }
        let chosenAgain = open.window.shell.rail.chosenTab
        Self.chooseHome(in: open)
        let backUnread = session.listModel.filter
        let broughtForward = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        await open.close()

        // Assert
        #expect(shown?.last == "•")
        #expect(DockSeeds.titles(menu) == ["[Mentions]", "Room 1", "Room 0", "Show All Mentions", "---", "New Message"])
        #expect(showAll.isEnabled && menu.items.last?.isEnabled == newMessage && newMessage)
        #expect(dock.accounts.map(\.standing) == [.readable])
        #expect(sent && chosen == .mentions && chosenAgain == .mentions)
        #expect(open.scene.activations.count == activations + 2)
        #expect(broughtForward == 2)
        #expect(scoped == .space(Self.space))
        #expect(backHome.filter == .all && backHome.tab == .home && backHome.ring == nil, "\(backHome)")
        #expect(backUnread == .unread)
    }

    /// Home shows the whole account from every view and keeps its filter (3.5.1, 3.5.6), and exactly one rail tile is lit,
    /// the one the window shows. DMs shows the people and marks DMs; a space chosen there shows the Home view in that
    /// space, the space lit and no tab; Mentions marks Mentions and lights no space; Home from there shows every
    /// conversation and marks Home, as Home chosen while shown does. Unread stays when Home is chosen while shown and
    /// comes back after DMs, Home marked; Go › Space while Mentions is shown scopes Home as a tile does, and Home after
    /// DMs shows the whole account again. Mentions is chosen as the Dock's Show All Mentions chooses it.
    @Test func homeShowsTheWholeAccountAndKeepsItsFilterAcrossTheRailsViews() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, space: "Design", spaceChildren: [0])
        let session = open.session
        let rail = open.window.shell.rail
        let account = open.account.key
        await open.scene.settle { !session.rail.displayed.isEmpty }
        var steps: [RailStep] = []
        var rings: [RoomId?] = []
        let step = {
            steps.append(RailStep(filter: session.listModel.filter, tab: rail.chosenTab))
            rings.append(session.rail.chosen)
        }
        await Self.showsRows(open)

        // Act
        rail.onTab(.directMessages)
        await Self.showsRows(open)
        step()
        session.rail.click(Self.space)
        await Self.showsRows(open)
        step()
        open.window.showMentions(of: account)
        await Self.showsRows(open)
        step()
        rail.onTab(.home)
        await Self.showsRows(open)
        step()
        rail.onTab(.home)
        await Self.showsRows(open)
        step()
        session.listModel.setFilter(.unread)
        rail.onTab(.home)
        await Self.showsRows(open)
        step()
        rail.onTab(.directMessages)
        rail.onTab(.home)
        await Self.showsRows(open)
        step()
        open.window.showMentions(of: account)
        session.selectSpace(.one)
        rail.onTab(.directMessages)
        rail.onTab(.home)
        await Self.showsRows(open)
        step()
        await open.close()

        // Assert
        let space = RoomListFilter.space(Self.space)
        #expect(
            steps == [
                RailStep(filter: .people, tab: .directMessages), RailStep(filter: space, tab: nil), RailStep(filter: space, tab: .mentions),
                RailStep(filter: .all, tab: .home), RailStep(filter: .all, tab: .home), RailStep(filter: .unread, tab: .home),
                RailStep(filter: .unread, tab: .home), RailStep(filter: .all, tab: .home),
            ])
        #expect(rings == [nil, Self.space, nil, nil, nil, nil, nil, nil], "\(rings)")
    }

    /// View › Home (⌃⌘1) is the third way back to the whole account (3.5.1, 3.5.9): from DMs or Mentions over a chosen
    /// space it shows every conversation and marks Home, and the Home tab does the same (3.5.1: Home lights Home, never the
    /// space it was scoped to).
    @Test func viewHomeShowsTheWholeAccountFromAnyView() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, space: "Design", spaceChildren: [0])
        let session = open.session
        let rail = open.window.shell.rail
        await open.scene.settle { !session.rail.displayed.isEmpty }
        session.rail.click(Self.space)
        await Self.showsRows(open)
        rail.onTab(.directMessages)
        await Self.showsRows(open)

        // Act
        let delivered = open.window.router.perform(.showMessagesScope, sender: nil)
        await Self.showsRows(open)
        let fromDirect = RailStep(filter: session.listModel.filter, tab: rail.chosenTab)
        session.rail.click(Self.space)
        await Self.showsRows(open)
        open.window.showMentions(of: open.account.key)
        open.window.router.perform(.showMessagesScope, sender: nil)
        await Self.showsRows(open)
        let fromMentions = RailStep(filter: session.listModel.filter, tab: rail.chosenTab)
        session.rail.click(Self.space)
        await Self.showsRows(open)
        rail.onTab(.directMessages)
        await Self.showsRows(open)
        rail.onTab(.home)
        await Self.showsRows(open)
        let byTab = RailStep(filter: session.listModel.filter, tab: rail.chosenTab)
        let byTabRing = session.rail.chosen
        await open.close()

        // Assert
        #expect(delivered == .delivered)
        #expect(fromDirect == RailStep(filter: .all, tab: .home))
        #expect(fromMentions == RailStep(filter: .all, tab: .home))
        #expect(byTab == RailStep(filter: .all, tab: .home))
        #expect(byTabRing == nil)
    }

    /// A space tile is lit only while the window shows that space (3.5.1: exactly one tile lit, the one whose content
    /// shows): DMs and Mentions light their tab and no space; a click on the space there shows that space again, lit;
    /// a click on it while it is shown goes back to every conversation, Home lit; View › Home clears it too.
    @Test func spaceIsLitOnlyWhileItIsShown() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, space: "Design", spaceChildren: [0])
        let session = open.session
        let rail = open.window.shell.rail
        await open.scene.settle { !session.rail.displayed.isEmpty }
        session.rail.click(Self.space)
        await Self.showsRows(open)

        // Act
        let shownSpace = (ring: session.rail.chosen, tab: rail.chosenTab)
        rail.onTab(.directMessages)
        await Self.showsRows(open)
        let inDirect = (ring: session.rail.chosen, tab: rail.chosenTab)
        open.window.showMentions(of: open.account.key)
        await Self.showsRows(open)
        let inMentions = (ring: session.rail.chosen, tab: rail.chosenTab)
        rail.onTab(.directMessages)
        await Self.showsRows(open)
        session.rail.click(Self.space)
        await Self.showsRows(open)
        let clickedFromDirect = (ring: session.rail.chosen, tab: rail.chosenTab, filter: session.listModel.filter)
        session.rail.click(Self.space)
        await Self.showsRows(open)
        let clickedAgain = (ring: session.rail.chosen, tab: rail.chosenTab, filter: session.listModel.filter)
        session.rail.click(Self.space)
        await Self.showsRows(open)
        open.window.router.perform(.showMessagesScope, sender: nil)
        await Self.showsRows(open)
        let afterHome = (ring: session.rail.chosen, tab: rail.chosenTab)
        await open.close()

        // Assert
        #expect(shownSpace.ring == Self.space && shownSpace.tab == nil)
        #expect(inDirect.ring == nil && inDirect.tab == .directMessages)
        #expect(inMentions.ring == nil && inMentions.tab == .mentions)
        #expect(clickedFromDirect.ring == Self.space && clickedFromDirect.tab == nil && clickedFromDirect.filter == .space(Self.space))
        #expect(clickedAgain.ring == nil && clickedAgain.tab == .home && clickedAgain.filter == .all)
        #expect(afterHome.ring == nil && afterHome.tab == .home)
    }

    /// Waits until the window shows the rows of the view it chose: the rail's tile and ring change with them, in one
    /// frame (DECISIONS.md, Motion), so a step reads the rail once they are shown.
    static func showsRows(_ open: OpenWindow) async {
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
    }

    /// A pending invite counts on the badge and the user's own knock does not, though the list holds both in its
    /// invitations section: PN 1.11.2 counts pending invites only, as the list's unread markers do.
    @Test func dockBadgeCountsInvitesButNotKnocks() async throws {
        // Arrange
        let invited = try RoomId("!invited:fabric.test")
        let knocked = try RoomId("!knocked:fabric.test")

        // Act
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Invited", in: account.key)
            try await DockSeeds.knock(on: knocked, name: "Knocked", scene: scene, account: account.key)
        }
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.badge != .hidden }
        let read = try await DockReads.read(user: AppScene.me, account: open.account.key, readers: open.session.surface.readers, locale: DockSeeds.locale)
        let badge = dock.badge
        await open.close()

        // Assert
        #expect(badge == .count(1))
        #expect(read.badge.count == 3)
        #expect(read.badge.filter { $0 == .invited(.notIgnored) }.count == 1)
    }

    /// A direct chat (`m.direct`) with three unread messages and a group room with one: the badge counts the direct
    /// chat's messages, 3, not the rooms, and leaves the group room's message to the dot it would show alone (Slack's
    /// badge, owner decision 2026-11-12). The store's read marks the direct chat and the group room as such.
    @Test func dockBadgeCountsDirectMessagesNotGroupActivity() async throws {
        // Arrange
        let direct = #"{"\#(AppScene.alice.rawValue)":["!room0:fabric.test"]}"#

        // Act
        let open = try await OpenWindow.launch(rooms: 2, messages: 0, unreadIn: [1], extra: Self.texts(3, in: "!room0:fabric.test")) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: direct, in: account.key)
        }
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.badge != .hidden }
        let read = try await DockReads.read(user: AppScene.me, account: open.account.key, readers: open.session.surface.readers, locale: DockSeeds.locale)
        let badge = dock.badge
        let shown = (dock.tile as? RecordedDockTile)?.shown
        await open.close()

        // Assert
        #expect(badge == .count(3))
        #expect(shown?.last == "3")
        let conversations = read.badge.compactMap { room -> BadgeConversation? in
            guard case .joined(let joined) = room else {
                return nil
            }
            return joined.conversation
        }
        #expect(conversations.sorted { "\($0)" < "\($1)" } == [.direct, .group])
    }

    /// `count` text messages from Alice in `room`, a second apart.
    static func texts(_ count: Int, in room: String) -> [SceneMessage] {
        (0..<count).map { index in
            SceneMessage.text("$d\(index):fabric.test", in: try! RoomId(room), body: "direct \(index)", at: 1_700_000_500_000 + Int64(index) * 1_000)
        }
    }

    /// The Not Delivered section lists the conversations whose newest message failed or is blocked, newest failure
    /// first: a refused message in Room 1, then one in Room 0, then a message too large to send in Room 3. A refused
    /// removal in Room 2, which the summary keeps as a refusal and never shows red, lists nothing. Room 1 also keeps a
    /// refused removal and a failed in-room verification item created after every send, which the red state leaves out
    /// too, so neither moves Room 1 up as a newer failure. Choosing a conversation opens it.
    @Test func dockMenuListsConversationsWithUndeliveredMessages() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4, messages: 1, syncJitter: .none) { scene, account in
            let room = try RoomId("!room1:fabric.test")
            try await DockSeeds.leftOut(.verification, in: room, createdAt: 1_000_000_000, scene: scene, account: account.key)
            try await DockSeeds.leftOut(.refusedRemoval(of: try EventId("$m1-0:fabric.test")), in: room, createdAt: 1_000_000_001, scene: scene, account: account.key)
        }
        await open.waitUntilOwned()
        let rooms = open.rooms
        let transport = open.scene.transport
        let refusal = #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#
        for index in [0, 1] {
            transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/\(rooms[index].rawValue)/send/m.room.message/", status: 403, body: refusal)
        }
        transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/\(rooms[2].rawValue)/redact/$m2-0:fabric.test/", status: 403, body: refusal)
        let sends = open.session.surface.sends

        // Act
        _ = try await sends.submit(DockSeeds.message("first", in: rooms[1]), origin: .ui)
        await DockSeeds.waitForPhase(in: rooms[1], of: open) { if case .failed = $0 { true } else { false } }
        _ = try await sends.submit(DockSeeds.message("second", in: rooms[0]), origin: .ui)
        await DockSeeds.waitForPhase(in: rooms[0], of: open) { if case .failed = $0 { true } else { false } }
        _ = try await sends.submit(DockSeeds.message(String(repeating: "x", count: 70_000), in: rooms[3]), origin: .ui)
        await DockSeeds.waitForPhase(in: rooms[3], of: open) { if case .blocked = $0 { true } else { false } }
        let removal = RedactCommand(room: rooms[2], target: .event(try EventId("$m2-0:fabric.test")), reason: .none, transaction: .generate())
        _ = try await open.session.surface.commands.submit(try Command(removal, lane: .serial(.room(rooms[2])), origin: .ui))
        await DockSeeds.waitForRefusal(in: rooms[2], of: open)
        let read = try await DockReads.read(user: AppScene.me, account: open.account.key, readers: open.session.surface.readers, locale: DockSeeds.locale)
        let dock = try #require(open.composition.dock)
        let expected = [rooms[3], rooms[0], rooms[1]]
        await open.scene.settle { dock.accounts.first?.undelivered.map(\.room) == expected }
        let menu = dock.menu()
        let item = try #require(menu.items.first { $0.title == "Room 0" })
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        let session = open.session
        await open.scene.settle { session.shownRoom == rooms[0] }
        let opened = session.shownRoom
        await open.close()

        // Assert
        #expect(read.undelivered.map(\.room) == expected)
        #expect(
            DockSeeds.titles(menu) == ["[Not Delivered]", "Room 3", "Room 0", "Room 1", "---", "[Mentions]", "Show All Mentions", "---", "New Message"])
        #expect(try checked(2, of: menu.items, "the Dock menu").subtitle == nil)
        #expect(opened == rooms[0])
    }

    /// Choosing a Not Delivered conversation opens it at its oldest message still not delivered, the one holding back
    /// the rest, with that row's header (its send state) in view, though a long message after it fills the viewport at
    /// the live end.
    @Test func dockNotDeliveredOpensTheOldestUndeliveredMessage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, syncJitter: .none)
        await open.waitUntilOwned()
        let room = open.rooms[0]
        open.scene.transport.answer(
            .put, pathPrefix: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#)
        let sends = open.session.surface.sends
        let first = DockSeeds.message("first", in: room)
        let behind = DockSeeds.message(String(repeating: "queued behind the first ", count: 500), in: room)
        _ = try await sends.submit(first, origin: .ui)
        await DockSeeds.waitForPhase(in: room, of: open) { if case .failed = $0 { true } else { false } }
        _ = try await sends.submit(behind, origin: .ui)
        await DockSeeds.waitForItem(behind.transaction, in: room, of: open)
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.accounts.first?.undelivered.map(\.room) == [room] }
        let item = try #require(dock.menu().items.first { $0.title == "Room 0" })
        let timeline = open.window.timeline
        let oldest = TimelineRowID.item(.outgoing(first.transaction))

        // Act
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { open.session.shownRoom == room && timeline.showsTop(of: oldest) }
        let shown = timeline.showsTop(of: oldest)
        let last = timeline.displayed.last?.id
        await open.close()

        // Assert
        #expect(shown)
        #expect(last == .item(.outgoing(behind.transaction)))
    }

    /// A Not Delivered press whose store read ends after the person chose another destination opens nothing: the
    /// newer destination keeps the window (C-223).
    @Test func aLateNotDeliveredReadNeverOverridesANewerDestination() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, syncJitter: .none)
        await open.waitUntilOwned()
        let window = open.window
        let account = open.account.key
        let pressed = window.startNavigation()
        window.navigate(to: .room(account, .room(open.rooms[1]), via: []))
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }

        // Act
        window.showUndelivered(open.rooms[0], of: account, message: nil, navigation: pressed)
        _ = await open.scene.rest()
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(shown == open.rooms[1])
    }

    /// A failed thread reply opens its thread (3.28.2): the conversation's oldest failed item is an in-room verification
    /// event, which has no row and so is passed over, and the reply is the message the red state counts, so the window
    /// shows the reply's thread, where its row is, not the main timeline.
    @Test func dockNotDeliveredOpensAThreadReplyInItsThread() async throws {
        // Arrange
        let first = try RoomId("!room0:fabric.test")
        let root = ThreadComposerCompositionTests.root
        let open = try await OpenWindow.launch(rooms: 1, extra: ThreadComposerCompositionTests.thread(in: first), syncJitter: .none) { scene, account in
            let replies = [ThreadLiveReply(event: ThreadComposerCompositionTests.reply, root: root)]
            let batch = ThreadLiveBatch(room: first, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(replies, batch: batch, in: &txn)
            }
            try await DockSeeds.leftOut(.verification, in: first, createdAt: 1_000_000_000, scene: scene, account: account.key)
        }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        open.scene.transport.answer(
            .put, pathPrefix: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/rooms/\(room.rawValue)/relations/", status: 200, body: #"{"chunk":[]}"#)
        let thread = JSONObject(members: [
            JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
        ])
        let reply = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "in the thread"),
                JSONObject.Member(key: "m.relates_to", value: .object(thread)),
            ]), thread: .thread(root: root))
        _ = try await open.session.surface.sends.submit(reply, origin: .ui)
        await DockSeeds.waitForPhase(of: reply.transaction, in: room, of: open) { if case .failed = $0 { true } else { false } }
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.accounts.first?.undelivered.map(\.room) == [room] }
        let item = try #require(dock.menu().items.first { $0.title == "Room 0" })
        let timeline = open.window.timeline

        // Act
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { open.session.shownRoom == room && timeline.model?.echoes.isEmpty == false }
        let shownThread = timeline.model?.key.thread
        let echoed = timeline.model?.echoes.map(\.id) ?? []
        await open.close()

        // Assert
        #expect(shownThread == .thread(root: root))
        #expect(echoed == [.item(.outgoing(reply.transaction))])
    }

    /// A lock stored before the launch (a relaunch while locked) applies from the first menu: the account's highlight
    /// records list nothing and Show All Mentions is disabled, not removed. Once the first `/sync` the server answers
    /// lifts the lock, the conversation returns and the entry is enabled.
    @Test func lockedAccountListsNothingUntilTheLockLifts() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let body = RestrictionSurfaceCompositionTests.lockedBody(reason: "Locked while you were away")
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, time: clock, syncJitter: .none) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: LocalOnlySignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: account.key)
            try await DockSeeds.record(.highlight, of: "$m0-0:fabric.test", in: try RoomId("!room0:fabric.test"), at: 1_700_000_100_000, scene: scene, account: account.key)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: body)
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport, body: body)
        }
        let dock = try #require(open.composition.dock)
        let process = try #require(open.composition.process)
        let key = open.account.key
        await open.scene.settle { dock.reads > 0 }
        let locked = dock.menu()
        let standing = dock.accounts.map(\.standing)
        await open.waitUntilOwned()
        await open.scene.waitForSleeper(ahead: AccountRestrictionCompositionTests.lockedBackoff)

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 200, body: #"{"next_batch":"lifted"}"#)
        AccountRestrictionCompositionTests.acceptTheOwnersStart(on: open.scene.transport)
        await clock.advance(by: AccountRestrictionCompositionTests.lockedBackoff)
        await open.scene.settle { process.restrictions.restriction(of: key) == .unrestricted && dock.accounts.first?.standing == .readable }
        let lifted = dock.menu()
        await open.close()

        // Assert
        #expect(standing == [.locked])
        #expect(DockSeeds.titles(locked) == ["[Mentions]", "Show All Mentions", "---", "New Message"])
        #expect(try checked(1, of: locked.items, "the Dock menu").isEnabled == false)
        #expect(DockSeeds.titles(lifted) == ["[Mentions]", "Room 0", "Show All Mentions", "---", "New Message"])
        #expect(try checked(2, of: lifted.items, "the Dock menu").isEnabled)
    }

    /// Chooses the rail's Home tab as a click on it does.
    static func chooseHome(in open: OpenWindow) {
        let rail = open.window.shell.rail
        rail.choose(.home)
        rail.onTab(.home)
    }
}

/// What the Dock's composition tests write into a scene account's store, and how they read the menu.
@MainActor
enum DockSeeds {
    /// The locale names are formatted in.
    static let locale = Locale(identifier: "en_US")

    /// Writes the notify ledger's history record of `event` in `room` with `kind`, at `timestamp`, as the ledger records a
    /// decision (`notify_history`).
    static func record(_ kind: HistoryKind, of event: String, in room: RoomId, at timestamp: Int64, scene: AppScene, account: AccountKey) async throws {
        try await scene.writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(HistoryRecordWrite.insert, Parameters(room.rawValue, event, kind.rawValue, timestamp), effect: .bookkeeping)
        }
    }

    /// Stores the account's own knock on `room`, as a sync's `knock` section leaves it: the room's name, its join rule
    /// and the account's knock member event.
    static func knock(on room: RoomId, name: String, scene: AppScene, account: AccountKey) async throws {
        let me = AppScene.me.rawValue
        let stripped = [
            #"{"type":"m.room.name","state_key":"","sender":"@alice:fabric.test","content":{"name":"\#(name)"}}"#,
            #"{"type":"m.room.join_rules","state_key":"","sender":"@alice:fabric.test","content":{"join_rule":"knock"}}"#,
            #"{"type":"m.room.member","state_key":"\#(me)","sender":"\#(me)","content":{"membership":"knock"}}"#,
        ]
        let events = try stripped.map { text in Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root) }
        let delta = RoomDelta(
            room: room, section: .knock(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: AppScene.me)
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// A text message `body` into `room`, as the composer submits it.
    static func message(_ body: String, in room: RoomId) -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try! EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }

    /// Returns once the store holds an outgoing item of `room` whose phase `accept` takes; the scene fails the wait at
    /// rest.
    static func waitForPhase(in room: RoomId, of open: OpenWindow, _ accept: @escaping @Sendable (OutgoingPhase) -> Bool) async {
        let repository = OutgoingRepository(readers: open.session.surface.readers, submissions: OutgoingSubmissions(), inbox: .none)
        await open.scene.settle(untilAsync: {
            ((try? await repository.items(in: room)) ?? []).contains { accept($0.phase) }
        })
    }

    /// Returns once the outgoing item `transaction` of `room` is in a phase `accept` takes; the scene fails the wait at
    /// rest.
    static func waitForPhase(
        of transaction: TransactionId, in room: RoomId, of open: OpenWindow, _ accept: @escaping @Sendable (OutgoingPhase) -> Bool
    ) async {
        let repository = OutgoingRepository(readers: open.session.surface.readers, submissions: OutgoingSubmissions(), inbox: .none)
        await open.scene.settle(untilAsync: {
            ((try? await repository.items(in: room)) ?? []).contains { $0.transaction == transaction && accept($0.phase) }
        })
    }

    /// Returns once `room` holds the outgoing item `transaction`; the scene fails the wait at rest.
    static func waitForItem(_ transaction: TransactionId, in room: RoomId, of open: OpenWindow) async {
        let repository = OutgoingRepository(readers: open.session.surface.readers, submissions: OutgoingSubmissions(), inbox: .none)
        await open.scene.settle(untilAsync: {
            ((try? await repository.items(in: room)) ?? []).contains { $0.transaction == transaction }
        })
    }

    /// Stores a failed outgoing item of `room` that the red state never counts, created at `commit`: an in-room
    /// verification item as EI's lane leaves one, or a removal the server refused as `sync.redact` leaves it.
    static func leftOut(_ item: LeftOutItem, in room: RoomId, createdAt commit: Int64, scene: AppScene, account: AccountKey) async throws {
        let transaction = TransactionId.generate()
        try await scene.writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            let sealed = try txn.seal(Array("{}".utf8), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(transaction))
            switch item {
            case .verification:
                try txn.execute(LeftOutVerificationWrite.insert, Parameters(transaction.rawValue, room.rawValue, sealed, commit), effect: .bookkeeping)
            case .refusedRemoval(let target):
                try txn.execute(
                    LeftOutRemovalWrite.insert, Parameters(transaction.rawValue, room.rawValue, sealed, commit, target.rawValue), effect: .bookkeeping)
            }
        }
    }

    /// Returns once the store keeps a refused redaction of `room`; the scene fails the wait at rest.
    static func waitForRefusal(in room: RoomId, of open: OpenWindow) async {
        let readers = open.session.surface.readers
        await open.scene.settle(untilAsync: {
            let refusals = try? await readers.read { snapshot throws(StoreFailure) in
                try OutgoingRedactions.refusals(in: room, account: AppScene.me, in: snapshot)
            }.value
            return !(refusals ?? []).isEmpty
        })
    }

    /// The items' titles, headers in brackets and separators as "---".
    static func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { item in
            if item.isSeparatorItem {
                return "---"
            }
            return item.isSectionHeader ? "[\(item.title)]" : item.title
        }
    }
}

/// What one view of the rail shows: the list's filter and the tab marked.
private struct RailStep: Equatable {
    /// The list's filter.
    let filter: RoomListFilter
    /// The tab marked, none while a space or a filter narrows the Home view.
    let tab: RailTab?
}

/// A failed outgoing item the red state leaves out.
enum LeftOutItem {
    /// An in-room verification item (kind 11).
    case verification
    /// A refused removal (kind 5) of an event.
    case refusedRemoval(of: EventId)
}

/// Writes a failed in-room verification item: the transaction ID, the room ID, the sealed content and the creating
/// commit.
private enum LeftOutVerificationWrite: StoreStatement {
    /// Inserts the item.
    case insert

    /// The columns.
    typealias Bindings = Parameters<String, String, SealedBlob, Int64>

    /// The SQL: kind 11 (`verification`), phase 7 (`failed`).
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, content, phase, failure, created_commit)
        SELECT ?1, randomblob(16), r.room_nid, 0, 11, 1, ?3, 7, '{"failure":"noAnswer"}', ?4 FROM room_ref AS r WHERE r.room_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a refused removal: the transaction ID, the room ID, the sealed content, the creating commit and the removed
/// event's ID.
private enum LeftOutRemovalWrite: StoreStatement {
    /// Inserts the item.
    case insert

    /// The columns.
    typealias Bindings = Parameters<String, String, SealedBlob, Int64, String>

    /// The SQL: kind 5 (`redaction`) of a stored event, phase 7 (`failed`).
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, content, phase, failure, created_commit)
        SELECT ?1, randomblob(16), r.room_nid, 0, 5, 2, e.event_nid, ?3, 7, '{"failure":"rejected","code":"M_FORBIDDEN"}', ?4
        FROM room_ref AS r JOIN event_ref AS e ON e.event_id = ?5 WHERE r.room_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one `notify_history` record of a room's main timeline: the room, the event, the kind and the event's time.
private enum HistoryRecordWrite: StoreStatement {
    /// Inserts the record.
    case insert

    /// The room ID, the event ID, the kind and the time.
    typealias Bindings = Parameters<String, String, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_history (room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts)
        SELECT r.room_nid, ?2, 1, NULL, ?3, ?4 FROM room_ref AS r WHERE r.room_id = ?1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
