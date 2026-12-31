import FabricTestViews
import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The Home list's controller over a real store (DESIGN.md 3.4, 3.5, C32 to C34): the row facts the list reads from the
/// store, which copy of a room in two sections is selected, how a selection made outside the list relays the rows out,
/// the window's key state on the selected pill, the status line's colour on the pane, the DMs view's server notices
/// room, the rows that lie past the first page, the height delegate, the mentions capsule and the headers' heights.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarListControllerTests {
    @Test func compactRowsKeepTheDistinctPartOfLongRoomNames() async throws {
        let store = try await ListsStore.make()
        let titles = [
            "Seasonal campaigns 007", "Seasonal campaigns 017",
            "Seasonal calendar 007", "Seasonal calendar 017",
            "Publishing calendar French edition", "Publishing calendar Arabic edition",
            "Autumn circulation", "Autumn collection · Arabic · web images", "Autumn collection · English · web images",
            "Autumn collection · Doha · printed programme", "Autumn collection · Manama · printed programme",
            "Editorial team for the exhibition",
        ]
        let rooms = titles.indices.map { Self.id("project\($0)") }
        try await store.joinAll(zip(rooms, titles).map { ListsRoom(room: $0, name: $1) })
        let window = RoomListWindow(store: store)
        await window.run { window.list.displayed.count == titles.count }
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 206, height: 28))
        let images = RecordingRoomAvatars()
        let differences = [
            "campaigns 007", "campaigns 017", "calendar 007", "calendar 017", "French", "Arabic",
            "circulation", "Arabic", "English", "Doha", "Manama", "Editorial",
        ]
        for (index, difference) in differences.enumerated() {
            let item = try #require(window.list.displayed.first { $0.id == rooms[index] })
            row.frame.size.width = 206
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US"), avatars: images)
            row.layoutSubtreeIfNeeded()
            #expect(row.nameLines.first?.contains(difference) == true)
            if titles[index] != "Autumn circulation" { #expect(row.toolTip == titles[index]) }
            if titles[index].hasPrefix("Publishing") { #expect(row.nameLines.first?.hasPrefix("Pub") == true) }
            if titles[index].hasPrefix("Autumn collection") {
                let shown = try #require(row.nameLines.first)
                let font = try #require(row.nameFont)
                #expect(shown.hasPrefix("Aut"))
                #expect((shown as NSString).size(withAttributes: [.font: font]).width <= row.nameFrame.width)
            }
            if index == titles.count - 1 { #expect(row.nameLines.first == titles[index]) }
            row.frame.size.width = 460
            row.layoutSubtreeIfNeeded()
            #expect(row.nameLines.first == titles[index])
        }
        window.close()
        await store.release()
    }

    /// A slot at the start of Home is a different conversation in DMs. The height,
    /// target of a VoiceOver press and displayed identity must change in the same turn.
    @Test func changingScopeMovesThePressTargetWithTheConversation() async throws {
        let store = try await ListsStore.make()
        let direct = Self.id("alice"), channel = Self.id("studio")
        try await store.joinAll([ListsRoom(room: channel, name: "Studio"),
                                 ListsRoom(room: direct, name: "Alice", members: [ListsStore.alice])])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!alice:example.org"]}"#)
        try await store.sync([ListsMessage("$photo", in: direct, from: ListsStore.alice, body: "Would you send the proofs?", at: 1_700_000_003_000)])
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        let first = try #require(list.row(of: channel))
        let height = list.table.rect(ofRow: first).height

        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        let index = try #require(list.row(of: direct))
        let person = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let dm = (person.item?.id, person.density, list.table.rect(ofRow: index).height)
        try #require(person.pressTarget.accessibilityPerformPress())
        await Self.nextMainQueueTurn()
        let opened = window.opened.last?.room
        window.model.setFilter(.all)
        await window.run { list.scope != .directMessages && window.scheduler.state == .paused }
        let returned = try #require(list.row(of: channel))
        let room = try #require(list.table.rowView(atRow: returned, makeIfNecessary: true) as? RoomListRowView)
        let home = (room.item?.id, room.density, list.table.rect(ofRow: returned).height)
        try #require(room.pressTarget.accessibilityPerformPress())
        await Self.nextMainQueueTurn()
        let last = window.opened.last?.room
        window.close()
        await store.release()

        #expect(dm.0 == direct && dm.1 == .standard && dm.2 > height)
        #expect(person.identifier != room.identifier)
        #expect(opened == direct)
        #expect(home.0 == channel && home.1 == .compact && home.2 == height)
        #expect(last == channel)
    }

    @Test func groupPreviewsNameTheSpeakerWithoutRepeatingOneToOneNames() async throws {
        let store = try await ListsStore.make()
        let group = Self.id("group"), pair = Self.id("pair")
        try await store.joinAll([
            ListsRoom(room: group, name: "Planning committee", members: [ListsStore.alice, ListsStore.bob]),
            ListsRoom(room: pair, name: "Alice", members: [ListsStore.alice]),
        ])
        try await store.syncGlobalAccountData(
            type: "m.direct", content: #"{"@alice:example.org":["!group:example.org","!pair:example.org"]}"#)
        let body = "I can take notes"
        try await store.sync([ListsMessage("$g1", in: group, body: body), ListsMessage("$p1", in: pair, body: body)])
        let window = RoomListWindow(store: store)

        window.model.setFilter(.people)
        await window.run { window.shownRooms.count == 2 && window.scheduler.state == .paused }
        func preview(_ room: RoomId) -> RoomPreview? { window.list.displayed.first { $0.id == room }?.preview }

        #expect(preview(pair) == .text(UserText(body)))
        let first = try #require(preview(group))
        #expect(first == .groupMessage(sender: UserText("Alice"), .text(UserText(body))))
        #expect(RoomListText.preview(first) == L10n.roomPreviewGroupMessage(sender: UserText("Alice"), preview: UserText(body)))
        try await store.sync([ListsMessage("$g2", in: group, from: ListsStore.bob, body: "Thanks!", at: 1_700_000_101_000)])
        await window.run { preview(group) != first && window.scheduler.state == .paused }
        #expect(preview(group) == .groupMessage(sender: UserText("Bob"), .text(UserText("Thanks!"))))
        try await store.sync([ListsMessage("$g3", in: group, from: ListsStore.me, body: "See you there", at: 1_700_000_102_000)])
        await window.run { preview(group) != .groupMessage(sender: UserText("Bob"), .text(UserText("Thanks!"))) && window.scheduler.state == .paused }
        #expect(preview(group) == .yours(.text(UserText("See you there"))))
        window.close()
        await store.release()
    }

    /// The room `!name:example.org`.
    static func id(_ name: String) -> RoomId {
        try! RoomId("!\(name):example.org")
    }

    /// The row index of `room` in `section`.
    static func index(of room: RoomId, in section: SidebarSectionID, _ list: RoomListViewController) -> Int? {
        list.rows.firstIndex { $0.id == .room(room, section) }
    }

    /// The identity of the selected row, if any.
    static func selectedRow(_ list: RoomListViewController) -> SidebarRowID? {
        list.rows.indices.contains(list.table.selectedRow) ? list.rows[list.table.selectedRow].id : nil
    }

    /// The name of a room `!name:example.org`, capitalised.
    static func name(of room: RoomId) -> String {
        String(room.rawValue.dropFirst().prefix { character in character != ":" }).capitalized
    }

    /// The rooms of the list's rows, top to bottom.
    static func drawn(_ list: RoomListViewController) -> [RoomId] {
        list.rows.compactMap { $0.item?.id }
    }

    @Test func unmarkedPrivateOneToOneConversationAppearsInHomeAndDMs() async throws {
        let store = try await ListsStore.make()
        let direct = Self.id("unmarked-dm"), channel = Self.id("named-channel"), publicRoom = Self.id("public-pair")
        let group = Self.id("private-group"), branded = Self.id("branded-room"), partial = Self.id("partial-room")
        let otherRooms = [channel, publicRoom, group, branded, partial]
        try await store.joinAll([
            ListsRoom(room: direct, name: "", members: [ListsStore.alice]),
            ListsRoom(room: channel, name: "Support", members: [ListsStore.alice]),
            ListsRoom(room: publicRoom, name: "", members: [ListsStore.alice]),
            ListsRoom(room: group, name: "", members: [ListsStore.alice, ListsStore.bob]),
            ListsRoom(room: branded, name: "", members: [ListsStore.alice], avatar: "room-photo"),
            ListsRoom(room: partial, name: "", members: [ListsStore.alice], memberLoading: .lazy),
        ])
        let rules = ([direct] + otherRooms).enumerated().map { index, room in
            ListsMessage("$rule\(index)", in: room, from: ListsStore.alice, type: "m.room.join_rules",
                         content: room == publicRoom ? #"{"join_rule":"public"}"# : #"{"join_rule":"invite"}"#,
                         at: 1_700_000_001_000, stateKey: "")
        }
        let portrait = ListsMessage("$peer-photo", in: direct, from: ListsStore.alice, type: "m.room.member",
                                    content: #"{"membership":"join","displayname":"Alice","avatar_url":"mxc://example.org/peer"}"#,
                                    at: 1_700_000_002_000, stateKey: ListsStore.alice.rawValue)
        let newer = [publicRoom, branded, partial].enumerated().map { index, room in
            ListsMessage("$recent\(index)", in: room, body: "Recent room message", at: 1_700_000_003_000 + Int64(index))
        }
        try await store.sync(newer, state: rules + [portrait])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == otherRooms.count + 1 && window.scheduler.state == .paused }

        #expect(Self.index(of: direct, in: .directMessages, list) != nil)
        #expect(Self.index(of: direct, in: .rooms, list) == nil)
        #expect(otherRooms.allSatisfy { Self.index(of: $0, in: .rooms, list) != nil })
        #expect(list.displayed.first(where: { $0.id == direct })?.face == .person(ListsStore.alice))

        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        #expect(Self.drawn(list) == [direct])

        let definition = RoomListDefinition(own: ListsStore.own)
        let parameters = RoomListParameters(filter: .people, rows: PageRows(clamping: 1), locale: Locale(identifier: "en_US_POSIX"))
        let first = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
        #expect(definition.build(first, parameters: parameters, prior: nil).items.map(\.id) == [direct])
        window.close()
        await store.release()
    }

    /// An archived private pair and a pair whose peer just left still belong in DMs, including past rejected candidates.
    @Test func unmarkedOneToOneConversationsStayDirectAfterThePeerLeaves() async throws {
        let store = try await ListsStore.make()
        let archived = Self.id("archived-pair"), active = Self.id("active-pair")
        let publicRoom = Self.id("public-former-pair"), group = Self.id("former-group"), named = Self.id("named-former-pair")
        let rooms = [archived, active, publicRoom, group, named]
        try await store.joinAll([
            ListsRoom(room: archived, name: "", members: [ListsStore.alice]),
            ListsRoom(room: active, name: "", members: [ListsStore.bob]),
            ListsRoom(room: publicRoom, name: "", members: [ListsStore.alice]),
            ListsRoom(room: group, name: "", members: [ListsStore.alice, ListsStore.bob]),
            ListsRoom(room: named, name: "Project", members: [ListsStore.alice]),
        ])
        let rules = rooms.enumerated().map { index, room in
            ListsMessage("$rule-\(index)", in: room, from: ListsStore.alice, type: "m.room.join_rules",
                         content: room == publicRoom ? #"{"join_rule":"public"}"# : #"{"join_rule":"invite"}"#,
                         at: 1_700_000_001_000, stateKey: "")
        }
        let messages = rooms.enumerated().map { index, room in
            ListsMessage("$history-\(index)", in: room, from: room == active ? ListsStore.bob : ListsStore.alice,
                         body: "Conversation history", at: 1_700_000_002_000 + Int64(index))
        }
        func leave(_ user: UserId, from room: RoomId, id: String) -> ListsMessage {
            ListsMessage(id, in: room, from: user, type: "m.room.member", content: #"{"membership":"leave"}"#,
                         at: 1_700_000_003_000, stateKey: user.rawValue)
        }
        try await store.sync(messages, state: rules + [
            leave(ListsStore.alice, from: archived, id: "$archived-leave"),
            leave(ListsStore.alice, from: publicRoom, id: "$public-leave"),
            leave(ListsStore.alice, from: group, id: "$group-alice-leave"),
            leave(ListsStore.bob, from: group, id: "$group-bob-leave"),
            leave(ListsStore.alice, from: named, id: "$named-leave"),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let archivedSection = Self.index(of: archived, in: .directMessages, list)
        let activeSection = Self.index(of: active, in: .directMessages, list)

        try await store.sync([], state: [leave(ListsStore.bob, from: active, id: "$live-leave")])
        await window.run {
            guard case .sentence(.emptyRoom)? = list.displayed.first(where: { $0.id == active })?.title else { return false }
            return window.scheduler.state == .paused
        }
        let liveSection = Self.index(of: active, in: .directMessages, list)
        let roomsStayedRooms = [publicRoom, group, named].allSatisfy { Self.index(of: $0, in: .rooms, list) != nil }
        let archivedPeer = list.displayed.first(where: { $0.id == archived })?.directPeer
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        let shown = Self.drawn(list)
        let definition = RoomListDefinition(own: ListsStore.own)
        let parameters = RoomListParameters(filter: .people, rows: PageRows(clamping: 1), locale: Locale(identifier: "en_US_POSIX"))
        let first = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
        window.close()
        await store.release()

        #expect(archivedSection != nil)
        #expect(activeSection != nil)
        #expect(liveSection != nil)
        #expect(roomsStayedRooms)
        #expect(archivedPeer == ListsStore.alice)
        #expect(shown == [active, archived])
        #expect(definition.build(first, parameters: parameters, prior: nil).items.map(\.id) == [active])
        #expect(first.more == .available)
    }

    /// The empty Direct Messages pane is drawn as Home's (V2N-2: it was a grey line and a button): the glyph, the title,
    /// the sentence and New Message, whose button takes the pane's own tone: Aqua on the light DMs pane in light
    /// mode (it took the purple list's Dark Aqua and drew a white title on the light pane), Dark Aqua on the dark one.
    @Test(arguments: [false, true])
    func emptyDirectMessagesButtonFollowsThePanesTone(dark: Bool) async throws {
        let store = try await ListsStore.make()
        let room = Self.id("room")
        try await store.joinAll([ListsRoom(room: room, name: "Room")])
        let window = RoomListWindow(store: store)
        window.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let list = window.list
        list.emptyAccountActions = { [StateAction(title: "New Message") {}] }
        func state() -> ListStateView? {
            list.view.subviews.compactMap { $0 as? ListStateView }.first
        }
        await window.run { Self.drawn(list).contains(room) && window.scheduler.state == .paused }

        list.sidebarPalette = .directMessages(contrast: .standard)
        window.model.setFilter(.people)
        await window.run { state()?.accessibilityLabel()?.hasPrefix("No Direct Messages") == true }
        let button = state()?.buttons.first

        #expect(button?.title == "New Message")
        #expect(button?.appearance?.name == (dark ? .darkAqua : .aqua))
        window.close()
    }

    /// Back on Home after the empty Direct Messages list, the DMs' "No Direct Messages" and New Message leave with it:
    /// the rail switch gives the list its Home palette once Home's rows are there (all in one frame), and that change of
    /// palette dropped the state's record but left its view over the Home rows (V2N-17, the Home list's first rows
    /// overprinted after the switch).
    @Test func homeAfterEmptyDirectMessagesDrawsNoLeftoverEmptyState() async throws {
        let store = try await ListsStore.make()
        let room = Self.id("room")
        try await store.joinAll([ListsRoom(room: room, name: "Room")])
        let window = RoomListWindow(store: store)
        let list = window.list
        list.emptyAccountActions = { [StateAction(title: "New Message") {}] }
        func states() -> [ListStateView] {
            list.view.subviews.compactMap { $0 as? ListStateView }
        }
        await window.run { Self.drawn(list).contains(room) && window.scheduler.state == .paused }
        list.sidebarPalette = .directMessages(contrast: .standard)
        window.model.setFilter(.people)
        await window.run { states().first?.accessibilityLabel()?.hasPrefix("No Direct Messages") == true }

        window.model.setFilter(.all)
        await window.run { Self.drawn(list).contains(room) && window.scheduler.state == .paused }
        list.sidebarPalette = .workspace
        await window.run { window.scheduler.state == .paused }
        let leftover = states().map { $0.accessibilityLabel() ?? "" }
        window.close()
        await store.release()

        #expect(leftover.isEmpty, "\(leftover)")
    }

    /// A tag filter offers its reset (Rows C-141).
    /// A row chosen by the pointer (a selection no key made) is the open conversation without the keyboard ring, though
    /// the list keeps keyboard focus; the next arrow key draws the ring on the row it moves to (C33, critic A 06:50).
    @Test func aClickedRowDrawsNoKeyboardRingUntilAKeyMoves() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<3).map { Self.id("ring\($0)") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Ring \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        _ = window.window.makeFirstResponder(list.table)
        let first = try #require(list.rows.indices.first { list.room(atRow: $0) != nil })
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.window.windowNumber,
            context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))
        let ringed = { (index: Int) in (list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView)?.keyboardFocused }

        list.table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        await window.run { window.scheduler.state == .paused }
        let afterClick = (list.table.hasKeyboardFocus, ringed(first))
        list.table.keyDown(with: down)
        await window.run { window.scheduler.state == .paused }
        let afterKey = ringed(list.table.selectedRow)
        let current = try #require(list.table.rowView(atRow: first, makeIfNecessary: false) as? RoomListRowView)
        let pending = try #require(list.table.rowView(atRow: list.table.selectedRow, makeIfNecessary: false) as? RoomListRowView)
        #expect(current !== pending && current.showsSelection && !pending.showsSelection)
        #expect(list.room(atRow: first) == list.selectedRoom)
        _ = window.window.makeFirstResponder(nil)
        #expect(current.showsSelection && !pending.keyboardFocused && !pending.showsSelection)
        window.close()
        await store.release()

        #expect(afterClick == (true, false))
        #expect(afterKey == true)
    }

    @Test func emptyFiltersNameTheirScopeAndExposeOnlyAvailableActions() async throws {
        let store = try await ListsStore.make()
        let room = Self.id("room"), club = Self.id("club"), unjoined = Self.id("unjoined")
        try await store.joinAll([
            ListsRoom(room: room, name: "Room"), ListsRoom(room: club, name: "Club", kind: .space, children: [unjoined]),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        var explored: RoomId?
        list.exploreUnjoined = { space in { explored = space } }
        func state() -> SidebarEmptyFilterView? {
            list.view.subviews.compactMap { $0 as? SidebarEmptyFilterView }.first
        }
        func directMessagesState() -> ListStateView? {
            list.view.subviews.compactMap { $0 as? ListStateView }.first
        }
        await window.run { Self.drawn(list).contains(room) && window.scheduler.state == .paused }

        list.links = [.threads, .draftsAndSent, .directories]
        list.setFilter(.init(unread: true))
        await window.run { state()?.accessibilityLabel() == "No Unread Conversations" }

        #expect(list.rows.map(\.id) == [.link(.threads), .link(.draftsAndSent), .link(.directories), .divider])
        let clear = try #require(state()?.button)
        #expect(clear.title == L10n.searchPageClearFilters())
        clear.performClick(nil)
        await window.run { Self.drawn(list).contains(room) && state() == nil }
        list.links = []
        list.setFilter(.init(tag: "Work"))
        await window.run { state()?.accessibilityLabel() == "No Conversations Tagged Work" }
        #expect(state()?.button?.title == L10n.searchPageClearFilters())

        list.setFilter(.init())
        window.model.setFilter(.people)
        await window.run { directMessagesState()?.accessibilityLabel()?.hasPrefix("No Direct Messages") == true }
        list.setFilter(.init(unread: true))
        await window.run { state()?.accessibilityLabel() == "No Unread Direct Messages" }
        #expect(state()?.button == nil)

        list.setFilter(.init())
        window.model.setFilter(.space(club))
        await window.run { state()?.accessibilityLabel() == "No Conversations in Club" }
        let joinable = try #require(state()?.button)
        #expect(joinable.title == "+ 1 more conversation to join")
        joinable.performClick(nil)
        #expect(explored == club)
        window.close()
        await store.release()
    }

    @Test func footerKeepsTheSameClearanceAtEveryRowPosition() async throws {
        let store = try await ListsStore.make()
        let room = Self.id("room"), direct = Self.id("direct")
        try await store.joinAll([ListsRoom(room: room, name: "Room"), ListsRoom(room: direct, name: "Direct", members: [ListsStore.alice])])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!direct:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        window.window.setContentSize(CGSize(width: 260, height: 480))
        list.setDensity(.compact)
        await window.run { list.rows.contains { $0.id == .header(.directMessages) } && window.scheduler.state == .paused }
        let index = try #require(list.rows.firstIndex { $0.id == .header(.directMessages) })
        let heading = list.table.rect(ofRow: index)
        let following = list.table.rect(ofRow: index + 1)
        let full = list.listFrame.height

        list.footerHeight = full - heading.midY - 9

        #expect(list.listFrame.height == heading.midY)
        let edge = try #require(list.view.subviews.compactMap { $0 as? SidebarFooterEdge }.first)
        #expect(edge.frame.minY == list.footerHeight + 8)
        #expect(edge.frame.height == 1)

        list.footerHeight = full - following.maxY - 9
        #expect(list.listFrame.height == following.maxY)
        #expect(list.listFrame.minY == edge.frame.maxY)
        window.close()
        await store.release()
    }

    /// A growing footer keeps the last channel visible when the list is already at its end.
    @Test func growingFooterKeepsTheLastChannelVisible() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll((0..<24).map { ListsRoom(room: Self.id("channel-\($0)"), name: "Channel \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        window.window.setContentSize(CGSize(width: 260, height: 480))
        await window.run { list.table.numberOfRows >= 24 && window.scheduler.state == .paused }
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        let field = list.findField.frame
        let lastRow = list.table.rect(ofRow: list.table.numberOfRows - 1)
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)).origin)
        scroll.reflectScrolledClipView(clip)
        let before = clip.bounds.maxY - lastRow.maxY
        #expect(list.findField.frame == field && !list.findField.isHidden && !list.topEdge.isHidden)

        list.footerHeight = 72

        #expect(list.findField.frame == field && !list.findField.isHidden && !list.topEdge.isHidden)
        #expect(before > 0)
        #expect(abs(clip.bounds.maxY - lastRow.maxY - before) < 1)
        window.close()
        await store.release()
    }

    /// The row facts come from the store: the join rule's glyph (`public` gives `number`, `invite` and no rule `lock`),
    /// alerts hidden from a room push rule, the user tags of `m.tag` (`u.work` with its order; `m.favourite` and another
    /// client's `com.example.x` are not user tags), a space's kind, a removal's held standing; a space's scope names
    /// it with its topic's first line.
    @Test func rowFactsAreReadFromTheStore() async throws {
        let store = try await ListsStore.make()
        let open = Self.id("open"), closed = Self.id("closed"), bare = Self.id("bare"), muted = Self.id("muted"), tagged = Self.id("tagged")
        let held = Self.id("held"), space = Self.id("club")
        try await store.joinAll(
            [open, closed, bare, muted, tagged, held].map { ListsRoom(room: $0, name: Self.name(of: $0)) }
                + [ListsRoom(room: space, name: "Club", kind: .space, children: [open])])
        try await store.sync(
            [],
            state: [
                ListsMessage("$jr-open", in: open, from: ListsStore.alice, type: "m.room.join_rules", content: #"{"join_rule":"public"}"#, at: 1_700_000_001_000, stateKey: ""),
                ListsMessage("$jr-closed", in: closed, from: ListsStore.alice, type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 1_700_000_001_000, stateKey: ""),
                ListsMessage("$topic", in: space, from: ListsStore.alice, type: "m.room.topic", content: #"{"topic":"Weekend trips\nand more"}"#, at: 1_700_000_001_000, stateKey: ""),
            ])
        try await store.syncRoomAccountData(tagged, type: "m.tag", content: #"{"tags":{"u.work":{"order":0.25},"m.favourite":{},"com.example.x":{}}}"#)
        try await store.syncGlobalAccountData(
            type: "m.push_rules", content: #"{"global":{"room":[{"rule_id":"!muted:example.org","default":false,"enabled":true,"actions":[]}]}}"#)
        try await store.remove(held, by: ListsStore.alice)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 7 && window.scheduler.state == .paused }
        let items = list.displayed
        let item = { (room: RoomId) in items.first { $0.id == room } }

        window.model.setFilter(.space(space))
        await window.run { list.header.title == "Club" && window.scheduler.state == .paused }
        let scope = (list.header.title, list.header.topicText)
        window.close()
        await store.release()

        #expect([open, closed, bare].map { item($0)?.access } == [.open, .closed, .closed])
        #expect([muted, open].map { item($0)?.alerts } == [.hidden, .shown])
        #expect(item(tagged)?.userTags == [RowUserTag(name: TagName(wireValue: "u.work"), displayName: "work", order: 0.25)])
        #expect(item(tagged)?.section == .favourites)
        #expect(item(space)?.kind == .space && item(open)?.kind == .room)
        #expect(item(held)?.standing == .held(.removed) && item(open)?.standing == .member)
        #expect(scope == ("Club", "Weekend trips"))
    }

    /// A room in Favourites and Work is two rows: clicking its Work row opens it and keeps that row selected when the
    /// window selects the room it opened and through the next list update; the Favourites copy is not selected.
    @Test func selectingARoomsSecondCopyKeepsThatRow() async throws {
        let store = try await ListsStore.make()
        let both = Self.id("both"), plain = Self.id("plain")
        try await store.joinAll([ListsRoom(room: both, name: "Both"), ListsRoom(room: plain, name: "Plain")])
        try await store.syncRoomAccountData(both, type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.5},"u.work":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { Self.index(of: both, in: .userTag("work"), list) != nil && window.scheduler.state == .paused }
        let workRow = try #require(Self.index(of: both, in: .userTag("work"), list))

        list.table.selectRowIndexes(IndexSet(integer: workRow), byExtendingSelection: false)
        list.select(both)
        let afterOpen = Self.selectedRow(list)
        try await store.sync([ListsMessage("$p", in: plain, body: "hello")])
        await window.run { list.displayed.first { $0.id == plain }?.badge != RoomBadge.none && window.scheduler.state == .paused }
        let afterUpdate = Self.selectedRow(list)
        let opened = window.opened.map(\.room)
        list.holdSelectionLook(on: both)
        list.select(plain)
        let lit = list.rows.indices.filter { index in
            (list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)?.showsSelection == true
        }
        #expect(lit.map { list.rows[$0].id } == [.room(both, .userTag("work"))])
        list.releaseSelectionLook()
        window.close()
        await store.release()

        #expect(afterOpen == .room(both, .userTag("work")))
        #expect(afterUpdate == .room(both, .userTag("work")))
        #expect(opened == [both])
    }

    /// Returns once the main queue has run every block enqueued before this call.
    static func nextMainQueueTurn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                done.resume()
            }
        }
    }

    /// VoiceOver's press on a conversation row opens that conversation as a click does; pressing the open
    /// conversation's row again opens nothing more. The conversation opens on the main queue's next turn, once the press
    /// has answered (opening it reloads the list, and an element released during its own press answers failure). The
    /// row is reached as the audit walks a table, the way AppKit serves
    /// it out of process: the row, its cell (the row view, which reads nothing itself) and the cell's one element, a
    /// cell element named for the conversation, whose press reports success.
    @Test func pressingARowFromVoiceOverOpensItsConversation() async throws {
        let store = try await ListsStore.make()
        let first = Self.id("first"), second = Self.id("second")
        try await store.joinAll([ListsRoom(room: first, name: "First"), ListsRoom(room: second, name: "Second")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.row(of: second) != nil && window.scheduler.state == .paused }
        let report = AccessibilityAudit.audit(window.window.contentView)
        let found = try #require(report.elements.first { $0.label.hasPrefix("Second") }, "\(report.elements.map(\.label))")
        let row = found.element
        let rowView = try #require(list.row(of: second).flatMap { list.table.rowView(atRow: $0, makeIfNecessary: false) })

        let pressed = row.accessibilityPerformPress()
        let openedDuringThePress = window.opened.map(\.room)
        await Self.nextMainQueueTurn()
        let pressedAgain = row.accessibilityPerformPress()
        await Self.nextMainQueueTurn()
        let opened = window.opened.map(\.room)
        let selected = list.room(atRow: list.table.selectedRow)
        window.close()
        await store.release()

        #expect(pressed && pressedAgain)
        #expect(openedDuringThePress.isEmpty, "the press answers before the list reloads")
        #expect(found.role == .cell)
        #expect(!rowView.isAccessibilityElement() && rowView.accessibilityLabel() == nil)
        #expect(opened == [second])
        #expect(selected == second)
    }

    /// A room selected from outside the list (⌘K, Go › Next Unread) that sits in a collapsed section shows its row at
    /// once and the read row selected before leaves the collapsed section; under the Unread filter likewise.
    @Test func selectionFromOutsideRelaysTheRowsOut() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta")
        try await store.joinAll([ListsRoom(room: alpha, name: "Alpha"), ListsRoom(room: beta, name: "Beta")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }

        list.select(alpha)
        list.toggle(.rooms)
        let collapsedBefore = Self.drawn(list)
        list.select(beta)
        let collapsedAfter = (Self.drawn(list), list.table.selectedRow)
        list.toggle(.rooms)
        list.setFilter(SidebarFilter(unread: true))
        list.select(alpha)
        let filtered = (Self.drawn(list), list.table.selectedRow)
        window.close()
        await store.release()

        #expect(collapsedBefore == [alpha])
        #expect(collapsedAfter == ([beta], 1))
        #expect(filtered == ([alpha], 1))
    }

    /// Choosing an existing DM in New Message changes the table selection while the draft hides both pills.
    @Test func revealingAnExistingConversationOnlySelectsItsOwnRow() async throws {
        let store = try await ListsStore.make()
        let old = Self.id("old"), next = Self.id("next")
        try await store.joinAll([ListsRoom(room: old, name: "Old"), ListsRoom(room: next, name: "Next")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        list.select(old)
        let original = try #require(list.table.rowView(atRow: list.table.selectedRow, makeIfNecessary: true) as? RoomListRowView)
        list.selectionCovered = true
        list.select(next)
        let destination = try #require(list.table.rowView(atRow: list.table.selectedRow, makeIfNecessary: true) as? RoomListRowView)
        #expect(original.markRow == .unselected && destination.markRow == .unselected)
        list.selectionCovered = false
        #expect(original.markRow == .unselected)
        #expect(destination.markRow == .selected)
        list.holdSelectionLook(on: next)
        list.select(old)
        #expect(original.markRow == .unselected && destination.markRow == .selected)
        list.releaseSelectionLook()
        #expect(original.markRow == .selected && destination.markRow == .unselected)
        window.close()
        await store.release()
    }

    @Test func aDistantJumpKeepsTheSelectionInSightWithoutShiftingNearbyChoices() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<158).map { ListsRoom(room: Self.id("room\($0)"), name: "Studio \($0)") }
        try await store.joinAll(rooms)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 260, height: 573))
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let visible = Self.drawn(list)
        let near = visible[7], far = visible[43], next = visible[42]
        list.select(near)
        let original = try #require(list.readingOffset(of: near))
        list.select(far)
        #expect(list.readingOffset(of: far) == original)
        list.select(next)
        #expect(list.readingOffset(of: far) == original)
        let reference = try #require(list.readingOffset(of: next))
        list.select(near)
        #expect(list.readingOffset(of: near) == reference)
        window.close()
        await store.release()
    }

    @Test func aJumpKeepsItsNeighboursWhenAnUnreadArrivesAbove() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<150).map { ListsRoom(room: Self.id("room\($0)"), name: "Studio \($0)") }
        try await store.joinAll(rooms)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 260, height: 573))
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let ordered = Self.drawn(list)
        list.select(ordered[36])
        let room = ordered[15]
        list.select(room)
        let table = list.table
        let row = table.rect(ofRow: table.selectedRow)
        let before = table.convert(row, to: nil)
        try await store.syncRoomAccountData(ordered[0], type: "m.marked_unread", content: #"{"unread":true}"#)
        await window.run { !list.mentionsCapsule.isHidden && list.mentionsCapsule.direction == .above && window.scheduler.state == .paused }
        #expect(list.readingOffset(of: room) != nil)
        #expect(table.convert(table.rect(ofRow: table.selectedRow), to: nil) == before)
        let first = table.rows(in: table.visibleRect).location
        #expect(abs(table.rect(ofRow: first).minY - table.visibleRect.minY) < 0.5)
        window.close()
        await store.release()
    }

    @Test func automaticallyRevealingARoomLeavesAWholeRowAtTheTop() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<146).map { ListsRoom(room: Self.id("room\($0)"), name: "Studio \($0)") }
        try await store.joinAll(rooms)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 238, height: 573))
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let room = Self.drawn(list)[27]
        list.select(room)
        window.window.layoutIfNeeded()
        let table = list.table
        let scroll = try #require(table.enclosingScrollView)
        let clip = scroll.contentView
        let visible = clip.documentVisibleRect
        let first = table.rows(in: visible).location
        #expect(visible.contains(table.rect(ofRow: table.selectedRow)))
        #expect(abs(visible.minY - table.rect(ofRow: first).minY) < 0.5)
        clip.scroll(to: CGPoint(x: 0, y: visible.minY + 7))
        scroll.reflectScrolledClipView(clip)
        list.select(room)
        #expect(clip.documentVisibleRect.minY == visible.minY + 7)

        // A restored room near the end should leave space for later account
        // notices without pinning the whole sidebar to the last item.
        let restored = Self.drawn(list)[41]
        list.select(restored)
        list.revealJoinedRoom(restored)
        let selected = table.rect(ofRow: table.selectedRow)
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
        #expect(clip.documentVisibleRect.maxY >= selected.maxY + selected.height)
        // An early resize can bring the native clip right to its end.
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)).origin)
        let previousTop = clip.documentVisibleRect.minY
        let firstVisible = table.rect(ofRow: table.rows(in: clip.documentVisibleRect).location)
        list.footerHeight = 64
        let aligned = clip.documentVisibleRect.minY
        #expect(aligned >= previousTop && aligned <= firstVisible.maxY)
        #expect(aligned == table.rect(ofRow: table.rows(in: clip.documentVisibleRect).location).minY)
        list.footerHeight = 92
        #expect(clip.documentVisibleRect.contains(selected))
        #expect(clip.documentVisibleRect.minY == aligned)

        // A person's own trip to the bottom should still follow the last row.
        let sidebar = try #require(scroll as? ListScrollView)
        sidebar.onWheel?()
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)).origin)
        let end = clip.documentVisibleRect.maxY
        list.footerHeight += 28
        #expect(clip.documentVisibleRect.maxY == end)
        window.close()
        await store.release()
    }

    /// The list follows its window's key state: the selected row takes the not-key pill when the window resigns key
    /// and the key pill again when it becomes key.
    @Test func selectedPillFollowsTheWindowsKeyState() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha")
        try await store.join(alpha, name: "Alpha")
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        list.select(alpha)
        let selected = { (list.table.rowView(atRow: list.table.selectedRow, makeIfNecessary: true) as? RoomListRowView)?.markRow }
        let before = selected()

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window)
        let resigned = selected()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window.window)
        let regained = selected()
        window.close()
        await store.release()

        #expect(before == .selected)
        #expect(resigned == .selectedInactive)
        #expect(regained == .selected)
    }

    /// The pane's text is light in light and dark (the pane is aubergine in both): a section header's name and a read
    /// row's name draw `listText` in the window's appearance; in all four appearances `listText`,
    /// `listTextUnread` and `listMeta` are lighter than the pane and meet 2.6.12 against it, and `listSelectedText`
    /// meets it against `listSelected`.
    @Test func listPaneTextIsLightInBothModes() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.id("alpha"), name: "Alpha")
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        list.setDensity(.compact)

        var drawn: [(DesignAppearance, header: UInt32?, name: UInt32?)] = []
        for (name, design) in [(NSAppearance.Name.aqua, DesignAppearance.light), (.darkAqua, .dark)] {
            let appearance = try #require(NSAppearance(named: name))
            window.window.appearance = appearance
            list.table.reloadData()
            window.window.layoutIfNeeded()
            let header = list.table.rowView(atRow: try checkedRow(0, of: list.table.numberOfRows, "the sidebar"), makeIfNecessary: true) as? SidebarSectionHeaderView
            let row = list.table.rowView(atRow: try checkedRow(1, of: list.table.numberOfRows, "the sidebar"), makeIfNecessary: true) as? RoomListRowView
            drawn.append((design, Self.hex(header?.titleColor, in: appearance), Self.hex(row?.nameColor, in: appearance)))
        }
        window.close()
        await store.release()

        for (design, header, name) in drawn {
            #expect(header == FabricColor.resolved(.listText, in: design).hex, "\(design)")
            #expect(name == FabricColor.resolved(.listText, in: design).hex, "\(design)")
        }
        for design in DesignAppearance.allCases {
            let pane = ContrastRules.baseColour(.pane, in: design)
            for role in [ThemeColourRole.listText, .listTextUnread, .listMeta] {
                #expect(FabricColor.resolved(role, in: design).over(pane).relativeLuminance > pane.relativeLuminance, "\(role) \(design)")
                #expect(ContrastRules.meets(ContrastPair(.theme(role), base: .pane, .text, "list text"), in: design), "\(role) \(design)")
            }
            #expect(ContrastRules.meets(ContrastPair(.theme(.listSelectedText), on: [.theme(.listSelected)], base: .pane, .text, "selected"), in: design))
        }
    }

    /// The DMs view lists the server notices room, which `m.direct` does not name, with the direct conversations, and
    /// never a room that is neither.
    @Test func dmsViewListsTheServerNoticesRoom() async throws {
        let store = try await ListsStore.make()
        let ava = Self.id("ava"), notices = Self.id("notices"), plain = Self.id("plain")
        try await store.joinAll([ListsRoom(room: ava, name: "Ava", members: [ListsStore.alice]), ListsRoom(room: notices, name: "Notices"), ListsRoom(room: plain, name: "Plain")])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"]}"#)
        try await store.syncRoomAccountData(notices, type: "m.tag", content: #"{"tags":{"m.server_notice":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list

        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && Self.drawn(list).contains(ava) && window.scheduler.state == .paused }
        let shown = Set(Self.drawn(list))
        window.close()
        await store.release()

        #expect(shown == [ava, notices])
    }

    /// With more rooms than the first page holds, the rows the sidebar shows past the page's end are listed without
    /// growing it (it stops growing at `PageLimit.maximum`): a Low Priority room's user tag section and the Filter
    /// menu's tag, the unread server notices room leading Direct Messages and the Low Priority section (collapsed,
    /// keeping its unread row; expanded, every room). An unread room of Rooms that sorts after the page (joined last, so
    /// its room integer is the highest) is read only while the Unread filter is on, which the list passes to its model,
    /// and then without growing the page; the filter lists the unread rooms.
    @Test func sectionsAndFiltersReachRoomsPastTheFirstPage() async throws {
        let store = try await ListsStore.make()
        let plain = (0...RoomListModel.pageRows).map { Self.id("plain\($0)") }
        let archive = Self.id("archive"), notices = Self.id("notices"), later = Self.id("later"), quiet = Self.id("quiet"), stale = Self.id("stale")
        try await store.joinAll(
            plain.enumerated().map { ListsRoom(room: $1, name: "Plain \($0)") }
                + [ListsRoom(room: archive, name: "Archive"), ListsRoom(room: notices, name: "Server notices"), ListsRoom(room: later, name: "Later")]
                + [ListsRoom(room: quiet, name: "Quiet"), ListsRoom(room: stale, name: "Stale")])
        try await store.syncRoomAccountData(archive, type: "m.tag", content: #"{"tags":{"u.archive":{},"m.lowpriority":{}}}"#)
        try await store.syncRoomAccountData(notices, type: "m.tag", content: #"{"tags":{"m.server_notice":{}}}"#)
        for room in [later, quiet] {
            try await store.syncRoomAccountData(room, type: "m.tag", content: #"{"tags":{"m.lowpriority":{}}}"#)
        }
        for room in [notices, later, stale] {
            try await store.syncRoomAccountData(room, type: "m.marked_unread", content: #"{"unread":true}"#)
        }
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { Self.drawn(list).contains(plain[0]) && window.scheduler.state == .paused }
        let listedPlain = { plain.filter { room in list.displayed.contains { $0.id == room } }.count }
        let firstPage = listedPlain()
        let staleBefore = list.displayed.contains { $0.id == stale }
        let archiveRow = Self.index(of: archive, in: .userTag("archive"), list)
        let directMessages = list.rows.drop { $0.id != .header(.directMessages) }.dropFirst().first?.item?.id
        let tags = list.filterMenu().items.first?.submenu?.items.drop { $0.title != L10n.listFilterByTag() }.dropFirst().map(\.title)
        let section = { list.rows.drop { $0.id != .header(.lowPriority) }.dropFirst().compactMap { $0.item?.id } }
        let collapsed = section()

        list.toggle(.lowPriority)
        let expanded = section()
        list.toggle(.lowPriority)
        let applied = window.model.statistics.applications
        window.model.setUnreadRows(true)
        await window.run { window.model.statistics.applications > applied && window.scheduler.state == .paused }
        let staleRead = list.displayed.contains { $0.id == stale }
        let staleInExpandedRooms = Self.index(of: stale, in: .rooms, list) != nil
        window.model.setUnreadRows(false)
        list.setFilter(SidebarFilter(unread: true))
        let passed = window.model.unreadRows
        await window.run { Self.drawn(list).contains(stale) && window.scheduler.state == .paused }
        let unread = Self.drawn(list)
        list.setFilter(SidebarFilter())
        let cleared = window.model.unreadRows
        window.close()
        await store.release()

        #expect(firstPage == RoomListModel.pageRows)
        #expect(!staleBefore)
        #expect(archiveRow != nil)
        #expect(directMessages == notices)
        #expect(tags == ["archive"])
        #expect(collapsed == [later])
        #expect(Set(expanded) == [archive, later, quiet])
        #expect(staleRead)
        #expect(!staleInExpandedRooms)
        #expect(passed && !cleared)
        #expect(Set(unread) == [notices, later, stale])
    }

    @Test(arguments: [false, true])
    func aDistantDMOpensImmediatelyButScrollsOnlyOnce(unlessScrolled: Bool) async throws {
        let store = try await ListsStore.make()
        let dm = Self.id("alice")
        let rooms = (100..<188).map { ListsRoom(room: Self.id("room\($0)"), name: "Studio \($0)") }
        try await store.joinAll(rooms + [ListsRoom(room: dm, name: "Alice", members: [ListsStore.alice])])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!alice:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        await window.run { list.displayed.count == RoomListModel.pageRows && window.scheduler.state == .paused }
        let scroll = try #require(list.table.enclosingScrollView as? ListScrollView)
        list.select(rooms[5].room)
        let before = scroll.contentView.bounds.minY
        list.prepareJump(to: dm)
        list.select(dm)
        #expect(Self.selectedRow(list) == .room(dm, .directMessages))
        #expect(scroll.contentView.bounds.minY == before)
        if unlessScrolled {
            scroll.onWheel?()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
        }
        await window.run { list.displayed.count == rooms.count + 1 && window.scheduler.state == .paused }
        await Self.nextMainQueueTurn()
        if unlessScrolled { #expect(scroll.contentView.bounds.minY == 120) }
        else { #expect(list.readingOffset(of: dm) != nil) }
        window.close()
        await store.release()
    }

    @Test func aJumpStaysOnItsRowWhenMoreRoomsLoadAboveIt() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<146).map { ListsRoom(room: Self.id("book\($0)"), name: "Book \($0)") }
        try await store.joinAll(rooms)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let room = Self.drawn(list)[33]
        list.select(room)
        let before = try #require(list.readingOffset(of: room))
        try await store.join(Self.id("inserted"), name: "Book 130 B")
        window.model.refresh()
        await window.run { list.displayed.count == rooms.count + 1 && window.scheduler.state == .paused }
        let after = list.readingOffset(of: room)
        window.close()
        await store.release()
        #expect(after == before)
    }

    @Test(arguments: [false, true])
    func scrollingDoesNotSubstituteRoomsForVisibleDMs(peopleFirst: Bool) async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<158).map { ListsRoom(room: Self.id("hall\($0)"), name: "Hall \($0)") }
        // In the second workspace the first two alphabetical pages can consist entirely of DMs.
        let prefix = peopleFirst ? "Crew" : "Hall"
        let direct = (100..<(peopleFirst ? 310 : 171)).map { ListsRoom(room: Self.id("host\($0)"), name: "\(prefix) \($0) host", members: [ListsStore.alice]) }
        try await store.joinAll(rooms + direct)
        let ids = direct.map { "\"\($0.room.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(ids)]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 300, height: 870))
        await window.run { !list.displayed.isEmpty && !window.model.extendingPage && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        let start = list.rows.map(\.id)
        let height = clip.documentRect.height
        let last = try #require(rooms.last)
        let row = try #require(Self.index(of: last.room, in: .rooms, list))
        let end = try #require(list.rows.firstIndex { $0.id == .add(.rooms) })
        #expect(row + 1 == end)
        #expect(start.dropFirst(end + 1).first == .header(.directMessages))
        let distance = peopleFirst ? 3_060 : 990
        for y in stride(from: 45, through: distance, by: 45) {
            clip.scroll(to: CGPoint(x: 0, y: y))
        }
        await window.run { !window.model.extendingPage && window.scheduler.state == .paused }
        #expect(start == list.rows.prefix(start.count).map(\.id))
        if !peopleFirst { #expect(clip.documentRect.height == height) }
        #expect(clip.bounds.minY == CGFloat(distance) && window.opened.isEmpty)
        window.close()
        await store.release()
    }

    @Test func scrollingIntoAnotherPageKeepsTheVisibleRoomInPlace() async throws {
        let store = try await ListsStore.make()
        let page = RoomListModel.pageRows
        try await store.joinAll((0..<(page * 3)).map { index in
            let name = index < page ? "Middle" : index < page + 20 ? "Earlier" : "Later"
            return ListsRoom(room: Self.id("page\(index)"), name: "\(name) \(index)")
        })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == page && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)

        for step in 1...4 {
            let y = list.table.bounds.height - 1.5 * clip.bounds.height + CGFloat(step)
            clip.scroll(to: NSPoint(x: 0, y: y))
        }
        let first = list.table.rows(in: clip.documentVisibleRect).location
        let id = list.rows[first].id
        let offset = list.table.rect(ofRow: first).minY - clip.bounds.minY
        await window.run { list.displayed.count > page && window.scheduler.state == .paused }
        let after = try #require(list.rows.firstIndex(where: { $0.id == id }))
        let offsetAfter = list.table.rect(ofRow: after).minY - clip.bounds.minY
        let loaded = list.displayed.count
        window.close()
        await store.release()

        #expect(loaded == page * 2)
        #expect(after == first)
        #expect(abs(offset - offsetAfter) < 0.5)
    }

    /// An invitation's row reads its stripped state (C34): the join rule there picks the glyph (`invite` gives `lock`,
    /// `public` gives `number`, a rule left out gives `number`), and the inviter's display name there names the
    /// preview with their ID ("Bob Stone (@bob:example.org) invited you"), their ID alone without one.
    @Test func invitationRowsReadTheirStrippedState() async throws {
        let store = try await ListsStore.make()
        let closed = Self.id("closed"), open = Self.id("open"), silent = Self.id("silent")
        let rule = { (rule: String) in #"{"type":"m.room.join_rules","state_key":"","sender":"@bob:example.org","content":{"join_rule":"\#(rule)"}}"# }
        let bob = #"{"type":"m.room.member","state_key":"@bob:example.org","sender":"@bob:example.org","content":{"membership":"join","displayname":"Bob Stone"}}"#
        try await store.invite(closed, stripped: [rule("invite"), bob])
        try await store.invite(open, stripped: [rule("public")])
        try await store.invite(silent, stripped: [])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 3 && window.scheduler.state == .paused }

        let items = [closed, open, silent].map { room in list.displayed.first { $0.id == room } }
        window.close()
        await store.release()

        #expect(items.map { $0?.access } == [.closed, .open, .open])
        let bobID = try UserId("@bob:example.org")
        #expect(items.first??.preview == .invitation(from: InviterName(user: bobID, name: UserText("Bob Stone"))))
        #expect(items.last??.preview == .invitation(from: InviterName(user: bobID, name: nil)))
    }

    /// A space scope read from the store gives each direct subspace a section after Rooms, in the space's child
    /// order, holding the subspace's joined rooms and those of its own subspaces; a room two subspaces list shows in
    /// both; Rooms holds the space's own children; the header shows the space menu's chevron.
    @Test func spaceScopeListsSubspaceSectionsFromTheStore() async throws {
        let store = try await ListsStore.make()
        let club = Self.id("club"), research = Self.id("research"), studio = Self.id("studio"), deep = Self.id("deep")
        let own = Self.id("own"), interviews = Self.id("interviews"), prototypes = Self.id("prototypes"), shared = Self.id("shared")
        try await store.joinAll(
            [own, interviews, prototypes, shared].map { ListsRoom(room: $0, name: Self.name(of: $0)) } + [
                ListsRoom(room: club, name: "Club", kind: .space, children: [own, research, studio]),
                ListsRoom(room: research, name: "Research", kind: .space, children: [interviews, deep, shared]),
                ListsRoom(room: deep, name: "Deep", kind: .space, children: [prototypes]),
                ListsRoom(room: studio, name: "Studio", kind: .space, children: [shared]),
            ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 8 && window.scheduler.state == .paused }
        let homeHasChevron = list.header.chevronShown

        window.model.setFilter(.space(club))
        await window.run { list.header.title == "Club" && list.displayed.count == 7 && window.scheduler.state == .paused }
        var sections: [(String, Set<RoomId>)] = []
        for row in list.rows {
            switch row {
            case .header(let header): sections.append((header.section.title, []))
            case .room(let item, _): sections[sections.count - 1].1.insert(item.id)
            case .add, .link, .divider: break
            }
        }
        let chevron = list.header.chevronShown
        window.close()
        await store.release()

        #expect(sections.map(\.0) == ["Rooms", "Research", "Studio"])
        #expect(sections.map(\.1) == [[own], [interviews, prototypes, shared], [shared]])
        #expect(homeHasChevron && chevron)
    }

    /// A room the account knocked on is read from the store as a request, not an invitation (3.4.3): its row stands
    /// `knocked` with the "Request sent" preview, after the invitation in Invitations, and not unread.
    @Test func knockedRoomsReadFromTheStoreListAfterInvitations() async throws {
        let store = try await ListsStore.make()
        let asked = Self.id("asked"), invited = Self.id("invited")
        try await store.knock(asked)
        try await store.invite(invited, stripped: [])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }

        let item = list.displayed.first { $0.id == asked }
        let drawn = Self.drawn(list)
        window.close()
        await store.release()

        #expect(item?.standing == .knocked && item?.preview == .requestSent)
        #expect(drawn == [invited, asked])
        #expect(item.map(SidebarLayout.isUnread) == false)
    }

    /// A collapsed section lists its unread rooms that sort past the page without the Unread filter (3.4.3), so the list
    /// asks its model for them while one is collapsed: in the whole account a collapsed Rooms (Low Priority alone is
    /// read apart), in a space scope any collapsed section (Low Priority starts collapsed). The read then adds them in a
    /// space scope, and in the DMs view (its Unread filter), past the first page, and not without the ask.
    @Test func collapsedSectionsReachUnreadRoomsPastThePage() async throws {
        let store = try await ListsStore.make()
        let plain = (0...RoomListModel.pageRows).map { Self.id("plain\($0)") }
        let people = (0...RoomListModel.pageRows).map { Self.id("dm\($0)") }
        let stale = Self.id("stale"), late = Self.id("zlate"), club = Self.id("club")
        try await store.joinAll(
            plain.enumerated().map { ListsRoom(room: $1, name: "Plain \($0)") }
                + people.enumerated().map { ListsRoom(room: $1, name: "Teammate \($0)", members: [ListsStore.alice]) }
                + [ListsRoom(room: club, name: "Club", kind: .space, children: plain + [stale])]
                + [ListsRoom(room: stale, name: "Stale"), ListsRoom(room: late, name: "Late", members: [ListsStore.alice])])
        let direct = (people + [late]).map { #""\#($0.rawValue)""# }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(direct)]}"#)
        for room in [stale, late] {
            try await store.syncRoomAccountData(room, type: "m.marked_unread", content: #"{"unread":true}"#)
        }
        let definition = RoomListDefinition(own: ListsStore.own)
        let read = { (filter: RoomListFilter, unread: Bool) in
            try await store.readers.read { snapshot throws(StoreFailure) in
                try definition.read(
                    RoomListParameters(filter: filter, rows: .roomListFirstPage, locale: Locale(identifier: "en_US_POSIX"), unreadRows: unread), in: snapshot)
                    .entries.map(\.row.room)
            }.value
        }
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { Self.drawn(list).contains(plain[0]) && window.scheduler.state == .paused }
        let home = window.model.unreadRows

        list.toggle(.rooms)
        let collapsedHome = window.model.unreadRows
        list.toggle(.rooms)
        let expandedHome = window.model.unreadRows
        window.model.setFilter(.space(club))
        await window.run { list.header.title == "Club" && window.scheduler.state == .paused }
        let space = window.model.unreadRows
        window.close()
        let spaceReads = (try await read(.space(club), false).contains(stale), try await read(.space(club), true).contains(stale))
        let dmReads = (try await read(.people, false).contains(late), try await read(.people, true).contains(late))
        await store.release()

        #expect(!home && collapsedHome && !expandedHome && space)
        #expect(spaceReads == (false, true))
        #expect(dmReads == (false, true))
    }

    /// A space's subspace sections follow its `m.space.child` order (3.5.4, `spaces.md`: by `order`), not their names
    /// or room IDs: Zulu (order "a") before Alpha (order "b").
    @Test func subspaceSectionsFollowTheChildOrder() async throws {
        let store = try await ListsStore.make()
        let club = Self.id("club"), alpha = Self.id("alpha"), zulu = Self.id("zulu"), inAlpha = Self.id("inalpha"), inZulu = Self.id("inzulu")
        try await store.joinAll([
            ListsRoom(room: inAlpha, name: "In Alpha"), ListsRoom(room: inZulu, name: "In Zulu"),
            ListsRoom(room: alpha, name: "Alpha", kind: .space, children: [inAlpha]), ListsRoom(room: zulu, name: "Zulu", kind: .space, children: [inZulu]),
            ListsRoom(room: club, name: "Club", kind: .space, children: [alpha, zulu], childOrders: [alpha: "b", zulu: "a"]),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 5 && window.scheduler.state == .paused }

        window.model.setFilter(.space(club))
        await window.run { list.header.title == "Club" && list.displayed.count == 4 && window.scheduler.state == .paused }
        let headers = list.rows.compactMap { row -> String? in
            if case .header(let header) = row { header.section.title } else { nil }
        }
        window.close()
        await store.release()

        #expect(headers == ["Zulu", "Alpha"])
    }

    /// Left collapses the selected row's section and Right expands it again (3.4.3, 3.4.10), the row staying
    /// selected; Left on a collapsed section is the table's own key.
    @Test func leftAndRightCollapseAndExpandTheSelectedRowsSection() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta")
        try await store.joinAll([ListsRoom(room: alpha, name: "Alpha"), ListsRoom(room: beta, name: "Beta")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        let row = try #require(Self.index(of: alpha, in: .rooms, list))
        list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let key = { (code: Int) in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
                characters: String(UnicodeScalar(code)!), charactersIgnoringModifiers: String(UnicodeScalar(code)!), isARepeat: false,
                keyCode: code == NSLeftArrowFunctionKey ? 123 : 124)!
        }

        list.table.keyDown(with: key(NSLeftArrowFunctionKey))
        let collapsed = (list.collapsed.contains(.rooms), Self.drawn(list), Self.selectedRow(list))
        let again = list.disclose(.collapse)
        list.table.keyDown(with: key(NSRightArrowFunctionKey))
        let expanded = (list.collapsed.contains(.rooms), Self.drawn(list))
        window.close()
        await store.release()

        #expect(collapsed.0 && collapsed.1 == [alpha] && collapsed.2 == .room(alpha, .rooms))
        #expect(!again)
        #expect(!expanded.0 && Set(expanded.1) == [alpha, beta])
    }

    /// Up and Down stop on section headers (C33), so Left and Right reach a section whatever rows it lists: Rooms,
    /// collapsed, still lists Alpha, the open conversation (the arrows move the highlight without opening, the owner's
    /// rule), so Up from Zed passes Low Priority's header and Alpha before Rooms' header, which expands Rooms, as Low
    /// Priority, which starts collapsed with no row of its own, is expanded from its header.
    @Test func upAndDownReachSectionHeadersSoAnyCollapsedSectionExpands() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta"), zed = Self.id("zed")
        try await store.joinAll([ListsRoom(room: alpha, name: "Alpha"), ListsRoom(room: beta, name: "Beta"), ListsRoom(room: zed, name: "Zed")])
        try await store.syncRoomAccountData(zed, type: "m.tag", content: #"{"tags":{"m.lowpriority":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 3 && list.displayed.contains { $0.section == .lowPriority } && window.scheduler.state == .paused }
        let row = try #require(Self.index(of: alpha, in: .rooms, list))
        list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let key = { (code: Int, keyCode: UInt16) in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
                characters: String(UnicodeScalar(code)!), charactersIgnoringModifiers: String(UnicodeScalar(code)!), isARepeat: false,
                keyCode: keyCode)!
        }
        let left = key(NSLeftArrowFunctionKey, 123), right = key(NSRightArrowFunctionKey, 124)
        let down = key(NSDownArrowFunctionKey, 125), up = key(NSUpArrowFunctionKey, 126)

        list.table.keyDown(with: left)
        list.table.keyDown(with: down)
        let onLowPriority = (list.focusedHeader, Self.selectedRow(list))
        list.table.keyDown(with: right)
        list.table.keyDown(with: down)
        let onZed = (list.focusedHeader, Self.selectedRow(list), Self.drawn(list))
        list.table.keyDown(with: up)
        list.table.keyDown(with: up)
        list.table.keyDown(with: up)
        let onRooms = list.focusedHeader
        list.table.keyDown(with: right)
        let expanded = (list.collapsed.contains(.rooms), Self.drawn(list))
        window.close()
        await store.release()

        #expect(onLowPriority.0 == .lowPriority && onLowPriority.1 == .room(alpha, .rooms))
        #expect(onZed.0 == nil && onZed.1 == .room(zed, .lowPriority) && onZed.2 == [alpha, zed])
        #expect(onRooms == .rooms)
        #expect(!expanded.0 && Set(expanded.1) == [alpha, beta, zed])
    }

    /// The arrow keys of the list, as the keyboard sends them.
    static func arrow(_ code: Int, _ keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
            characters: String(UnicodeScalar(code)!), charactersIgnoringModifiers: String(UnicodeScalar(code)!), isARepeat: false, keyCode: keyCode)!
    }

    /// A room selected from outside the list (Go › Next Room) takes the keyboard cursor off the section header it was
    /// left on: Down then goes on from the selected row, and Left collapses the selected row's section, not the header's.
    @Test func selectionFromOutsideTakesTheCursorOffAHeader() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta"), gamma = Self.id("gamma"), fav = Self.id("fav")
        try await store.joinAll([alpha, beta, gamma, fav].map { ListsRoom(room: $0, name: Self.name(of: $0)) })
        try await store.syncRoomAccountData(fav, type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 4 && list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        let favRow = try #require(Self.index(of: fav, in: .favourites, list))
        list.table.selectRowIndexes(IndexSet(integer: favRow), byExtendingSelection: false)
        let up = Self.arrow(NSUpArrowFunctionKey, 126), down = Self.arrow(NSDownArrowFunctionKey, 125), left = Self.arrow(NSLeftArrowFunctionKey, 123)

        list.table.keyDown(with: up)
        let onHeader = list.focusedHeader
        list.select(beta)
        let afterSelect = list.focusedHeader
        list.table.keyDown(with: down)
        let afterDown = Self.selectedRow(list)
        list.table.keyDown(with: left)
        let collapsed = list.collapsed
        window.close()
        await store.release()

        let rooms = [alpha, beta, gamma].sorted { $0.rawValue < $1.rawValue }
        #expect(onHeader == .favourites)
        #expect(afterSelect == nil)
        #expect(afterDown == .room(rooms[rooms.firstIndex(of: beta)! + 1], .rooms), "\(String(describing: afterDown))")
        #expect(collapsed.contains(.rooms) && !collapsed.contains(.favourites))
    }

    /// When Up or Down puts the keyboard cursor on a section header, the list tells VoiceOver the header took focus, so
    /// it reads the section's name and state before Left or Right acts on it; the header reports itself focused.
    @Test func headerReachedByTheArrowsTakesVoiceOverFocus() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), fav = Self.id("fav")
        try await store.joinAll([alpha, fav].map { ListsRoom(room: $0, name: Self.name(of: $0)) })
        try await store.syncRoomAccountData(fav, type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        _ = window.window.makeFirstResponder(list.table)
        let row = try #require(Self.index(of: alpha, in: .rooms, list))
        list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let before = window.poster.posts.count

        list.table.keyDown(with: Self.arrow(NSUpArrowFunctionKey, 126))
        let posted = window.poster.posts.dropFirst(before).filter { $0.notification == .focusedUIElementChanged }
        let views = (0..<list.table.numberOfRows).compactMap { list.table.rowView(atRow: $0, makeIfNecessary: false) as? SidebarSectionHeaderView }
        let headers = posted.compactMap { post in views.first { $0.pressTarget === (post.element as AnyObject) }?.header?.section }
        let header = posted.compactMap { post in views.first { $0.pressTarget === (post.element as AnyObject) } }.first
        window.close()
        await store.release()

        #expect(list.focusedHeader == .rooms)
        #expect(headers == [.rooms], "\(headers)")
        #expect(header?.pressTarget.isAccessibilityFocused() == true)
    }

    /// The row holding the list's keyboard cursor draws the focus ring, 2 pt inside its pill (C34, 3.32.5); no other row
    /// does, the ring moves to a header the arrows reach, and it goes when the list loses keyboard focus.
    @Test func keyboardRowDrawsTheFocusRingWhileTheListHasKeyboardFocus() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta"), fav = Self.id("fav")
        try await store.joinAll([alpha, beta, fav].map { ListsRoom(room: $0, name: Self.name(of: $0)) })
        try await store.syncRoomAccountData(fav, type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 3 && list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        let row = try #require(Self.index(of: alpha, in: .rooms, list))
        func ringed() -> [RoomId] {
            (0..<list.table.numberOfRows).compactMap { index in
                guard let view = list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView, view.keyboardFocused else {
                    return nil
                }
                return list.room(atRow: index)
            }
        }

        list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let unfocused = ringed()
        _ = window.window.makeFirstResponder(list.table)
        let focused = ringed()
        let view = try #require(list.table.rowView(atRow: row, makeIfNecessary: false) as? RoomListRowView)
        let ring = view.focusRingRect, pill = view.selectionRect
        list.table.keyDown(with: Self.arrow(NSUpArrowFunctionKey, 126))
        let onHeader = ringed()
        list.table.keyDown(with: Self.arrow(NSDownArrowFunctionKey, 125))
        let back = ringed()
        _ = window.window.makeFirstResponder(nil)
        let left = ringed()
        window.close()
        await store.release()

        #expect(unfocused.isEmpty)
        #expect(focused == [alpha])
        #expect(ring == pill.insetBy(dx: 3, dy: 3))
        #expect(list.focusedHeader == nil)
        #expect(onHeader.isEmpty)
        #expect(back == [alpha] || back == [beta])
        #expect(left.isEmpty)
    }

    /// Down from the open conversation, which the Unread filter lists only while it is open, scrolls the highlighted row
    /// into view. Down moves the highlight without opening (the owner's rule), so the read conversation stays the open
    /// one and stays listed.
    @Test func downScrollsTheRowItReachedIntoViewWhenTheRowAboveLeaves() async throws {
        let store = try await ListsStore.make()
        let read = Self.id("aardvark")
        let unread = (0..<20).map { Self.id("room\($0 < 10 ? "0" : "")\($0)") }
        try await store.joinAll(([read] + unread).map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        try await store.sync(
            unread.enumerated().map { ListsMessage("$u\($0)", in: $1, body: "hi", at: 1_700_000_100_000 + Int64($0) * 1_000) }
                + [ListsMessage("$own", in: read, from: ListsStore.me, body: "mine", at: 1_700_000_900_000)])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 21 && list.displayed.filter { $0.badge != .none }.count == 20 && window.scheduler.state == .paused }
        let readRow = try #require(Self.index(of: read, in: .rooms, list))
        list.table.selectRowIndexes(IndexSet(integer: readRow), byExtendingSelection: false)
        list.setFilter(SidebarFilter(unread: true))
        window.window.layoutIfNeeded()
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: list.table.bounds.height - clip.bounds.height))
        window.window.layoutIfNeeded()
        let readListed = Self.index(of: read, in: .rooms, list) != nil

        list.table.keyDown(with: Self.arrow(NSDownArrowFunctionKey, 125))
        window.window.layoutIfNeeded()
        let selected = list.table.selectedRow
        let selectedRoom = list.room(atRow: selected)
        let shown = list.table.visibleRect.contains(list.table.rect(ofRow: selected))
        window.close()
        await store.release()

        #expect(readListed)
        #expect(selectedRoom != nil && selectedRoom != read)
        #expect(Self.index(of: read, in: .rooms, list) != nil)
        #expect(shown)
    }

    @Test func directMessageUnreadsDoesNotFilterTheHomeSidebar() async throws {
        let store = try await ListsStore.make()
        let ava = Self.id("ava")
        let room = Self.id("general")
        try await store.joinAll([ListsRoom(room: ava, name: "Ava", members: [ListsStore.alice]), ListsRoom(room: room, name: "General")])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.links = [.threads, .draftsAndSent, .directories]
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        let initial = list.rows.map(\.id)
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        list.header.unreadSwitch.performClick(nil)
        #expect(list.filter.unread)
        window.model.setFilter(.all)
        await window.run { list.scope == .account && window.scheduler.state == .paused }
        #expect(!list.filter.isOn)
        #expect(list.rows.map(\.id) == initial)
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        #expect(list.header.unreadSwitch.state == .on)
        #expect(list.filter.unread)
        window.close()
        await store.release()
    }

    /// The DMs view's Unread switch takes keyboard focus only while Keyboard Navigation is on, as the system switch
    /// does; with it on, the switch draws the focus ring on its capsule and Space flips it, turning the Unread filter on.
    @Test func unreadSwitchTakesKeyboardFocusAndSpaceFlipsIt() async throws {
        let store = try await ListsStore.make()
        let ava = Self.id("ava")
        try await store.joinAll([ListsRoom(room: ava, name: "Ava", members: [ListsStore.alice])])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && list.header.unreadSwitchShown && window.scheduler.state == .paused }
        let toggle = list.header.unreadSwitch
        let space = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: 49)!

        toggle.keyboardNavigation = { false }
        let acceptsWithout = toggle.acceptsFirstResponder
        toggle.keyboardNavigation = { true }
        let acceptsWith = toggle.acceptsFirstResponder
        let focused = window.window.makeFirstResponder(toggle)
        let ring = toggle.focusRingMaskBounds
        toggle.keyDown(with: space)
        let filter = list.filter
        window.close()
        await store.release()

        #expect(!acceptsWithout && acceptsWith)
        #expect(focused && window.window.firstResponder === toggle)
        #expect(ring == toggle.bounds && toggle.focusRingType != .none)
        #expect(filter.unread && toggle.state == .on)
    }

    /// A click on the DMs view's Unread switch flips it without taking keyboard focus from the list while Keyboard
    /// Navigation is off, as a click on the system switch does: the table stays first responder, so Down, sent through
    /// the window, still moves the selection on through the unread conversations. The click takes the route NSWindow gives a click in
    /// its key window (the view under the pointer becomes first responder when it accepts, then gets the mouse-down),
    /// applied here because AppKit hands a click sent through `sendEvent` to no view of a window the window server
    /// does not hold, and a test window is never ordered in (docs/TESTING.md 2, lint L26). The click is a press and its
    /// release inside, since the switch acts on the release (B-129).
    @Test func clickOnTheUnreadSwitchLeavesKeyboardFocusOnTheList() async throws {
        let store = try await ListsStore.make()
        let ava = Self.id("ava"), ben = Self.id("ben")
        try await store.joinAll([
            ListsRoom(room: ava, name: "Ava", members: [ListsStore.alice]), ListsRoom(room: ben, name: "Ben", members: [ListsStore.bob]),
        ])
        try await store.syncGlobalAccountData(
            type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"],"@bob:example.org":["!ben:example.org"]}"#)
        try await store.sync([
            ListsMessage("$a", in: ava, from: ListsStore.alice, body: "hi", at: 1_700_000_100_000),
            ListsMessage("$b", in: ben, from: ListsStore.bob, body: "hi", at: 1_700_000_200_000),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && list.displayed.allSatisfy { $0.badge != .none } && window.scheduler.state == .paused }
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && list.header.unreadSwitchShown && window.scheduler.state == .paused }
        let toggle = list.header.unreadSwitch
        toggle.keyboardNavigation = { false }
        let firstRow = try #require(list.rows.indices.first { list.room(atRow: $0) != nil })
        let first = list.room(atRow: firstRow)
        list.table.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
        let tableFocused = window.window.makeFirstResponder(list.table)
        let centre = toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY), to: nil)
        let down = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        let arrow = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.window.windowNumber,
                context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))

        let hit = window.window.contentView?.hitTest(down.locationInWindow)
        if let hit, hit.acceptsFirstResponder {
            _ = window.window.makeFirstResponder(hit)
        }
        hit?.mouseDown(with: down)
        hit?.mouseUp(with: try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0)))
        let responder = window.window.firstResponder
        let state = toggle.state
        window.window.sendEvent(arrow)
        let selected = list.room(atRow: list.table.selectedRow)
        window.close()
        await store.release()

        #expect(tableFocused && hit === toggle)
        #expect(state == .on)
        #expect(responder === list.table)
        #expect(selected != nil && selected != first)
    }

    /// A room with no name counts the other members its title lists (the count tile's number, C34): two for a room of
    /// the account, Alice and Bob; a named room counts none.
    @Test func unnamedRoomCountsTheOtherMembersItsTitleLists() async throws {
        let store = try await ListsStore.make()
        let group = Self.id("group"), named = Self.id("named")
        try await store.joinAll([
            ListsRoom(room: group, name: "", members: [ListsStore.alice, ListsStore.bob]), ListsRoom(room: named, name: "Named", members: [ListsStore.alice]),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }

        let counts = [group, named].map { room in list.displayed.first { $0.id == room }?.otherMembers }
        window.close()
        await store.release()

        #expect(counts == [2, nil])
    }

    /// The table's height delegate is a lookup: over every row the table asks for, each row kind's height is computed
    /// once (the header's, a room's and the Rooms section's Add row's), and the rows take C33's and C34's heights, the
    /// Add row a compact row's.
    @Test func heightOfRowIsALookupThroughTheTable() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<20).map { Self.id("room\($0)") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }

        list.table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<list.rows.count))
        list.table.reloadData()
        let add = try #require(list.rows.firstIndex { $0.id == .add(.rooms) })
        let heights = (list.table.rect(ofRow: 0).height, list.table.rect(ofRow: 1).height, list.table.rect(ofRow: add).height)
        let lookups = list.statistics.heightLookups
        let computed = list.heights.computed
        window.close()
        await store.release()

        #expect(lookups >= list.rows.count * 2)
        #expect(computed == 3)
        #expect(heights == (28, 68, 28))
    }

    /// A standard row is as tall as its preview through the table itself (C34): one line 74 pt; a new message that
    /// wraps makes the row 96.5 pt at once, though only its preview changed; a wider list that fits it on one line
    /// brings the row back to 74 pt, and its neighbour, which never wrapped, stays 74 pt throughout. The resize typesets
    /// no preview: the lines come from the one-line widths measured before.
    @Test func rowHeightsFollowTheirPreviewsLinesThroughTheTable() async throws {
        let store = try await ListsStore.make()
        let alpha = Self.id("alpha"), beta = Self.id("beta")
        try await store.joinAll([alpha, beta].map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        try await store.sync([
            ListsMessage("$a1", in: alpha, body: "hi", at: 1_700_000_200_000), ListsMessage("$b1", in: beta, body: "ok", at: 1_700_000_100_000),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && list.displayed.allSatisfy { $0.preview != .none } && window.scheduler.state == .paused }
        let height = { (room: RoomId) in Self.index(of: room, in: .rooms, list).map { list.table.rect(ofRow: $0).height } }
        let short = (height(alpha), height(beta))
        let long = "The quick brown fox jumps over the lazy dog near the riverbank"

        try await store.sync([ListsMessage("$a2", in: alpha, body: long, at: 1_700_000_300_000)])
        await window.run { list.displayed.first { $0.id == alpha }.map { RoomListText.preview($0.preview).contains("riverbank") } == true && window.scheduler.state == .paused }
        let wrapped = (height(alpha), height(beta))
        let typesetBefore = list.statistics.previewsTypeset
        window.window.setContentSize(NSSize(width: 760, height: RoomListWindow.size.height))
        window.window.layoutIfNeeded()
        let widened = (height(alpha), height(beta))
        let typesetByTheResize = list.statistics.previewsTypeset - typesetBefore
        window.close()
        await store.release()

        #expect(short.0 == 74 && short.1 == 74)
        #expect(wrapped.0 == 96.5 && wrapped.1 == 74)
        #expect(widened.0 == 74 && widened.1 == 74)
        #expect(typesetByTheResize == 0)
    }

    /// The "Unread mentions" capsule shows "↓" while the row with a mention lies below the visible rows, in its host on
    /// the list pane, which names the `list-capsule-host` region (DESIGN.md 5.5, so `GlassAudit` finds glass in a host),
    /// centred 8 pt above the pane's foot or above the footer boundary when it shows (3.4.8, C36), and the list ends 8 pt
    /// above it, so no row on screen lies under its glass (LANDING, critic A); clicking it scrolls that row into view and
    /// the capsule and its host go.
    /// With the mention in view the capsule stops offering it: it goes, or offers the unread rooms still below (C-421).
    /// The account's own messages: the busy rooms are read, so only the mention calls the capsule (C-421).
    @Test func mentionsCapsuleShowsWhileTheMentionIsOutOfViewAndScrollsToIt() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<20).map { Self.id("busy\($0)") }
        let mention = Self.id("mention")
        try await store.joinAll((rooms + [mention]).map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        try await store.sync(
            rooms.enumerated().map { ListsMessage("$b\($0)", in: $1, from: ListsStore.me, body: "hi", at: 1_700_000_200_000 + Int64($0) * 1_000) } + [
                ListsMessage(
                    "$mention", in: mention, from: ListsStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#, at: 1_700_000_100_000)
            ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.last?.id == mention && list.displayed.last.map { if case .highlight = $0.badge { true } else { false } } == true && window.scheduler.state == .paused }
        let mentionRow = try #require(list.row(of: mention))
        let before = (list.mentionsCapsule.isHidden, list.mentionsCapsule.direction)
        let hosted = (
            list.mentionsCapsuleHost.subviews.contains { $0 === list.mentionsCapsule }, list.view.subviews.contains { $0 === list.mentionsCapsuleHost }
        )
        let restingY = list.mentionsCapsuleHost.frame.minY
        let restingList = list.listFrame
        list.footerHeight = 36
        let aboveFooterY = list.mentionsCapsuleHost.frame.minY
        let aboveFooterList = list.listFrame
        let capsuleFrame = list.mentionsCapsule.frame
        let hostBounds = list.mentionsCapsuleHost.bounds
        let mentionCaption = list.mentionsCapsule.shownCaption

        list.mentionsCapsule.button.performClick(nil)
        window.window.layoutIfNeeded()
        let visible = list.table.rows(in: list.table.visibleRect)
        let offersMentionAfter = !list.mentionsCapsule.isHidden && list.mentionsCapsule.shownCaption == mentionCaption
        window.close()
        await store.release()

        #expect(before.0 == false && before.1 == .below)
        #expect(hosted == (true, true))
        #expect(list.mentionsCapsuleHost.identifier?.rawValue == "fabric.design.list-capsule-host")
        #expect(capsuleFrame == hostBounds)
        #expect(restingY == 8 && aboveFooterY == 36 + 9 + 8)
        #expect(restingList.minY == restingY + hostBounds.height + 8 && aboveFooterList.minY == aboveFooterY + hostBounds.height + 8)
        #expect(aboveFooterList.maxY == restingList.maxY)
        #expect(NSLocationInRange(mentionRow, visible))
        #expect(!offersMentionAfter)
    }

    @Test func jumpingToAnUnreadRoomLeavesTheFirstNameWholeWithoutOpeningAnything() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<146).map { ListsRoom(room: Self.id("studio\($0)"), name: "Studio \($0)") }
        let unread = Self.id("studio127")
        try await store.joinAll(rooms)
        try await store.syncRoomAccountData(unread, type: "m.marked_unread", content: #"{"unread":true}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 238, height: 573))
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let table = list.table
        let row = try #require(list.row(of: unread))
        #expect(!list.mentionsCapsule.isHidden && list.mentionsCapsule.direction == .below)
        let clearance = list.mentionsCapsule.frame.height + UnreadMentionsCapsule.bottomGap
        list.mentionsCapsule.button.performClick(nil)
        window.window.layoutIfNeeded()
        let visible = table.visibleRect
        let first = table.rows(in: visible).location
        #expect(abs(visible.minY - table.rect(ofRow: first).minY) < 0.5)
        #expect(visible.contains(table.rect(ofRow: row)))
        #expect(table.rect(ofRow: row).maxY + clearance <= visible.maxY + 0.5)
        #expect(window.opened.isEmpty && table.selectedRow == -1)
        window.close()
        await store.release()
    }

    @Test func repeatedUnreadJumpsReachBothEndsWithoutOpeningRooms() async throws {
        let store = try await ListsStore.make()
        let rooms = (100..<158).map { ListsRoom(room: Self.id("studio\($0)"), name: "Studio \($0)") }
        let unread = [100, 108, 122, 137, 145, 157].map { Self.id("studio\($0)") }
        try await store.joinAll(rooms)
        for room in unread {
            try await store.syncRoomAccountData(room, type: "m.marked_unread", content: #"{"unread":true}"#)
        }
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        window.window.setContentSize(NSSize(width: 260, height: 590))
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let table = list.table
        let stops = try unread.map { room in try #require(list.row(of: room)) }
        func visible() -> Set<Int> {
            Set(stops.filter { table.visibleRect.contains(table.rect(ofRow: $0)) })
        }
        var seen = visible()
        for _ in stops where !seen.contains(stops[5]) {
            list.scrollToUnreadMentionFromShortcut()
            window.window.layoutIfNeeded()
            seen.formUnion(visible())
        }
        #expect(seen == Set(stops))
        seen = visible()
        for _ in stops where !seen.contains(stops[0]) {
            list.mentionsCapsule.button.performClick(nil)
            window.window.layoutIfNeeded()
            seen.formUnion(visible())
        }
        #expect(seen == Set(stops))
        #expect(window.opened.isEmpty && table.selectedRow == -1)
        window.close()
        await store.release()
    }

    /// Clicking below the fold loads more rooms above the unread DM. It should still land on the DM.
    @Test(arguments: [false, true])
    func unreadMessagesBelowTheFoldGetTheCapsuleAndAFootRule(unreadAbove: Bool) async throws {
        let store = try await ListsStore.make()
        let waiting = Self.id("alice")
        // A second DM on the next page leaves another row below the jump target.
        let direct = unreadAbove ? [waiting, Self.id("zora")] : [waiting]
        let rooms = (0..<(RoomListModel.pageRows + 16)).map { ListsRoom(room: Self.id("read\($0)"), name: "Read \($0)") }
        try await store.joinAll(rooms + direct.map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        let ids = direct.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(ids)]}"#)
        try await store.sync([ListsMessage("$waiting", in: waiting, from: ListsStore.alice, body: "are you around", at: 1_700_000_100_000)])
        if unreadAbove {
            try await store.syncRoomAccountData(Self.id("read0"), type: "m.marked_unread", content: #"{"unread":true}"#)
        }
        let window = RoomListWindow(store: store)
        let list = window.list
        list.setDensity(.compact)
        await window.run { list.displayed.count >= RoomListModel.pageRows && window.scheduler.state == .paused }
        let firstPageRow = try #require(list.row(of: waiting))
        let before = (list.mentionsCapsule.isHidden, list.mentionsCapsule.shownCaption, list.mentionsCapsule.direction, list.footEdge.isHidden)
        let rowsFrame = try #require(list.table.enclosingScrollView?.frame)
        let coversRows = list.mentionsCapsuleHost.frame.intersects(rowsFrame)

        if unreadAbove { list.footerHeight = 110 }
        list.mentionsCapsule.button.performClick(nil)
        await window.run { list.displayed.count > RoomListModel.pageRows && window.scheduler.state == .paused }
        let waitingRow = try #require(list.row(of: waiting))
        window.window.layoutIfNeeded()
        let visible = list.table.visibleRect
        let waitingFrame = list.table.rect(ofRow: waitingRow)
        let above = list.mentionsCapsule.direction == .above
        let after = (list.mentionsCapsule.isHidden, list.footEdge.isHidden)
        window.close()
        await store.release()

        #expect(before.0 == false && before.1 == "Unread messages" && before.2 == .below)
        #expect(before.3 == false && list.footEdge.frame.height == 1)
        #expect(!coversRows, "the capsule lies on rows in view")
        #expect(waitingRow > firstPageRow)
        #expect(visible.contains(waitingFrame))
        #expect(after.0 == !unreadAbove)
        if unreadAbove {
            #expect(above)
        } else {
            #expect(after.1)
        }
    }

    /// The DMs list leaves space after the final row and puts the jump to an earlier unread at the head.
    @Test func theScrolledDMsListKeepsItsEndInsetAndPointsUpFromTheHead() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<20).map { Self.id("direct\($0)") }
        try await store.joinAll(rooms.map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        let ids = rooms.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(ids)]}"#)
        try await store.sync(rooms.enumerated().map { index, room in
            ListsMessage("$direct\(index)", in: room, from: index == 0 ? ListsStore.alice : ListsStore.me,
                         body: "A short message", at: 1_700_000_200_000 - Int64(index) * 1_000)
        })
        let window = RoomListWindow(store: store)
        let list = window.list
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && list.rows.count == rooms.count && window.scheduler.state == .paused }
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        let dividerAtRest = !list.topEdge.isHidden

        list.footerHeight = 36
        let destination = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: list.table.bounds.height))
        clip.scroll(to: destination.origin)
        scroll.reflectScrolledClipView(clip)
        window.window.layoutIfNeeded()
        let gap = clip.documentVisibleRect.maxY - list.table.rect(ofRow: list.rows.count - 1).maxY
        let above = list.mentionsCapsule.direction == .above && !list.mentionsCapsule.isHidden
        let atHead = list.mentionsCapsuleHost.frame.minY >= list.listFrame.maxY
        let topRule = !list.topEdge.isHidden
        let doubleFooterRule = !list.footEdge.isHidden
        list.mentionsCapsule.button.performClick(nil)
        window.window.layoutIfNeeded()
        let unread = try #require(list.row(of: rooms[0]))
        let reached = clip.documentVisibleRect.contains(list.table.rect(ofRow: unread))
        window.close()
        await store.release()

        #expect(abs(gap - 10) < 0.5)
        #expect(above && atHead && reached)
        #expect(!dividerAtRest && topRule && !doubleFooterRule)
    }

    @Test func aScrollInProgressCanReachItsOriginalEndWhenTheTopCapsuleAppears() async throws {
        let store = try await ListsStore.make()
        let rooms = (10..<55).map { Self.id("scroll\($0)") }
        try await store.joinAll(rooms.map { ListsRoom(room: $0, name: Self.name(of: $0), members: [ListsStore.alice]) })
        try await store.sync(rooms.enumerated().map { index, room in
            if index == 0 {
                return ListsMessage(
                    "$scroll\(index)", in: room, from: ListsStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#, at: 1_700_000_100_000)
            }
            return ListsMessage("$scroll\(index)", in: room, from: ListsStore.me, body: "hi", at: 1_700_000_100_000)
        })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        let viewport = list.listFrame
        let end = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)).origin
        #expect(list.mentionsCapsule.isHidden)

        // The initial input has an endpoint. Its next intermediate position puts the unread mention above the viewport.
        clip.scroll(to: CGPoint(x: end.x, y: end.y / 2))
        #expect(!list.mentionsCapsule.isHidden && list.mentionsCapsule.direction == .above)
        #expect(list.listFrame.maxY < viewport.maxY)
        clip.scroll(to: end)
        let bottom = list.table.rect(ofRow: list.rows.count - 1).maxY
        #expect(abs(clip.documentVisibleRect.maxY - bottom - SidebarViewportLayout.endInset) < 0.5)

        window.close()
        await store.release()
    }

    /// A section header scrolled out of view whose "first" flag changes (Favourites appears above Rooms) is asked for
    /// its new height: Rooms' header grows from 28 to 38 pt though its view was not loaded.
    @Test func scrolledOffHeaderTakesItsNewHeight() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<40).map { Self.id("room\($0)") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: list.table.bounds.height - clip.bounds.height))
        window.window.layoutIfNeeded()
        let unloaded = list.table.rowView(atRow: try checkedRow(0, of: list.table.numberOfRows, "the sidebar"), makeIfNecessary: false) == nil
        let firstHeight = list.table.rect(ofRow: 0).height

        try await store.syncRoomAccountData(rooms[39], type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        await window.run { list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        let roomsHeader = try #require(list.rows.firstIndex { $0.id == .header(.rooms) })
        let grown = list.table.rect(ofRow: roomsHeader).height
        window.close()
        await store.release()

        #expect(unloaded)
        #expect(firstHeight == 28)
        #expect(grown == 38)
    }

    /// Starring the open conversation far down the list moves its row into Favourites at the top; the header and the
    /// selected row come into view together, so the person still sees the room they are in (B-106).
    @Test func starringTheOpenRoomKeepsItsRowInView() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<40).map { Self.id("room\($0)") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let chosen = try #require(list.shownRooms.last)
        list.select(chosen)
        let before = try checkedRow(try #require(list.row(of: chosen)), of: list.table.numberOfRows, "the chosen room")
        list.table.scrollRowToVisible(before)
        window.window.layoutIfNeeded()
        let visibleBefore = list.table.rows(in: list.table.visibleRect).contains(before)

        try await store.syncRoomAccountData(chosen, type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        await window.run { list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        window.window.layoutIfNeeded()
        let visible = list.table.rows(in: list.table.visibleRect)
        let after = list.row(of: chosen)
        let header = list.rows.firstIndex { $0.id == .header(.favourites) }
        let selected = list.table.selectedRow
        window.close()
        await store.release()

        #expect(visibleBefore && before > 20)
        #expect(after.map { visible.contains($0) } == true && selected == after)
        #expect(header.map { visible.contains($0) } == true)
    }

    /// A header that becomes the first when the scope changes takes its new height at once, with no animation, as
    /// Slack swaps its lists: Home lists Favourites above Rooms (38 pt with the gap above); in the space Rooms is first
    /// and its row view is 28 pt the moment the rows change, the first room's row starting where it ends.
    @Test func headerThatBecomesFirstTakesItsHeightAtOnceWhenTheScopeChanges() async throws {
        let store = try await ListsStore.make()
        let club = Self.id("club"), own = Self.id("own"), favourite = Self.id("favourite")
        try await store.joinAll([
            ListsRoom(room: own, name: "Own"), ListsRoom(room: favourite, name: "Favourite"), ListsRoom(room: club, name: "Club", kind: .space, children: [own]),
        ])
        try await store.syncRoomAccountData(favourite, type: "m.tag", content: #"{"tags":{"m.favourite":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.rows.first?.id == .header(.favourites) && window.scheduler.state == .paused }
        let homeRooms = try #require(list.rows.firstIndex { $0.id == .header(.rooms) })
        let before = list.table.rect(ofRow: homeRooms).height

        window.model.setFilter(.space(club))
        var after: (header: NSRect?, expected: NSRect, room: NSRect?)?
        await window.frames.run {
            guard list.rows.first?.id == .header(.rooms), list.rows.count >= 2, list.table.numberOfRows >= 2 else {
                return false
            }
            window.window.layoutIfNeeded()
            let (header, room) = (0, 1)
            after = (
                list.table.rowView(atRow: header, makeIfNecessary: false)?.frame, list.table.rect(ofRow: header),
                list.table.rowView(atRow: room, makeIfNecessary: false)?.frame)
            return true
        }
        window.close()
        await store.release()

        let changed = try #require(after)
        #expect(before == 38)
        #expect(changed.expected.height == 28)
        #expect(changed.header == changed.expected)
        #expect(changed.room?.minY == changed.expected.maxY)
    }

    /// The list's header ends in Slack's find field (C32), as the reference Slack lays it out with no plan banner: the
    /// 28 pt box 8 pt in from both sides of the pane, 8 pt below the header in Home; Home's list starts 10 pt under the
    /// box (Slack's 4 pt gap and its list's 6 pt lead), the DMs view's 5 pt under it; light and dark alike. The field
    /// reads "Find a conversation…" in Home and "Find a DM…" in the DMs view, and the header draws no rule.
    @Test func listHeaderEndsInSlacksFindField() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.id("alpha"), name: "Alpha")
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        let scroll = try #require(list.table.enclosingScrollView)
        let field = list.findField

        var home: [(DesignAppearance, box: NSRect, header: NSRect, list: NSRect, words: String?, variant: SidebarFindField.Variant)] = []
        for (name, design) in [(NSAppearance.Name.aqua, DesignAppearance.light), (.darkAqua, .dark)] {
            window.window.appearance = NSAppearance(named: name)
            window.window.layoutIfNeeded()
            home.append((design, SidebarFindFieldMetrics.box(in: field.frame), list.header.frame, scroll.frame, field.placeholderString, field.variant))
        }
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        window.window.layoutIfNeeded()
        let dms = (box: SidebarFindFieldMetrics.box(in: field.frame), header: list.header.frame, list: scroll.frame, words: field.placeholderString,
                   variant: field.variant)
        window.close()
        await store.release()

        for drawn in home {
            #expect(drawn.box == NSRect(x: drawn.header.minX + 8, y: drawn.header.minY - 36, width: drawn.header.width - 16, height: 28), "\(drawn.0)")
            #expect(drawn.list.maxY == drawn.box.minY - 10, "\(drawn.0)")
            #expect(drawn.words == "Find a conversation…" && drawn.variant == .conversations, "\(drawn.0)")
        }
        #expect(dms.box.maxY == dms.header.minY && dms.list.maxY == dms.box.minY - 5)
        #expect(dms.words == "Find a DM…" && dms.variant == .directMessages)
    }

    /// The list header's scope name opens the scope's menu: the account menu in the whole account, as Slack's workspace
    /// name opens its workspace menu; the space's own menu in a space; nothing in the DMs view.
    @Test func scopeNameOpensTheScopesMenu() async throws {
        let store = try await ListsStore.make()
        let club = Self.id("club"), own = Self.id("own")
        try await store.joinAll([ListsRoom(room: own, name: "Own"), ListsRoom(room: club, name: "Club", kind: .space, children: [own])])
        let window = RoomListWindow(store: store)
        let list = window.list
        let account = NSMenu(title: "account")
        var asked: [RoomId] = []
        list.accountMenu = { account }
        list.spaceMenu = { space in
            asked.append(space)
            return NSMenu(title: "space \(space.rawValue)")
        }
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }

        let home = list.header.scopeButton.scopeMenu()
        window.model.setFilter(.space(club))
        await window.run { list.scope != .account && window.scheduler.state == .paused }
        let space = list.header.scopeButton.scopeMenu()
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        let dms = list.header.scopeButton.scopeMenu()
        window.close()
        await store.release()

        #expect(home === account)
        #expect(space?.title == "space \(club.rawValue)" && asked == [club])
        #expect(dms == nil)
    }

    /// `color` as `0xRRGGBB` in `appearance`.
    static func hex(_ color: NSColor?, in appearance: NSAppearance) -> UInt32? {
        var value: UInt32?
        appearance.performAsCurrentDrawingAppearance {
            guard let rgb = color?.usingColorSpace(.sRGB) else {
                return
            }
            value = SRGBValue(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent).hex
        }
        return value
    }
}

extension ListsStore {
    /// Stores the global account-data event `type` with `content` (a JSON object) in a live sync commit through the
    /// sync pipeline's own writer (`GlobalAccountData`).
    @concurrent
    func syncGlobalAccountData(type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Applies the `rooms.leave` delta of `room` whose state holds the account's `leave` sent by `sender` over its
    /// join: a removal, which DC holds in the list (DC 10.5).
    @concurrent
    func remove(_ room: RoomId, by sender: UserId) async throws {
        let json = #"""
            {"event_id":"$removed","type":"m.room.member","state_key":"@me:example.org","sender":"\#(sender.rawValue)","origin_server_ts":1700000002000,"content":{"membership":"leave"},"unsigned":{"prev_content":{"membership":"join"}}}
            """#
        let delta = RoomDelta(
            room: room, section: .leave, state: .after(StateBlock(events: [try Self.event(json, in: room)]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [], accountData: [],
            hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}
